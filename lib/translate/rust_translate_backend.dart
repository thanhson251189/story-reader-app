import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../src/rust/api/translate.dart' as rust_api;
import '../src/rust/frb_generated.dart';
import 'dict_manager.dart';
import 'glossary.dart';
import 'translate_backend.dart';
import 'vietphrase_engine.dart';

/// Backend dịch thuật & BPE chạy trên lõi Rust (`story_core`) qua `flutter_rust_bridge`.
/// - Từ điển được giải nén và nạp trực tiếp bên Rust qua `initDicts` (không giữ bản sao
///   trên Dart Heap khi chạy bình thường), chỉ dùng `initDictsRawBytes` khi test truyền override.
/// - BPE tokenizer nạp 1 lần vào `BPE_CACHE` của Rust và encode/decode hoàn toàn trong Rust.
/// - Tự động fallback an toàn về `DartTranslateBackend` nếu môi trường không nạp được native lib.
class RustTranslateBackend implements TranslateCoreBackend {
  final DartTranslateBackend _fallback;
  bool _initAttempted = false;
  bool _available = false;
  Future<void>? _initFuture;
  bool _dictsSynced = false;
  int _syncedRevision = -1;
  bool _syncedOverrides = false;

  RustTranslateBackend({DartTranslateBackend? fallback})
    : _fallback = fallback ?? const DartTranslateBackend();

  Future<bool> ensureAvailable() async {
    if (_available) return true;
    if (_initAttempted) return false;
    // Trên desktop host khi chạy `flutter test` thông thường không nạp DLL Rust;
    // trả về false đồng bộ để tránh delay microtask không cần thiết trước khi fallback.
    if (!Platform.isAndroid) {
      _initAttempted = true;
      _available = false;
      return false;
    }
    _initFuture ??= _tryInit();
    await _initFuture;
    return _available;
  }

  Future<void> _tryInit() async {
    try {
      await RustLib.init();
      _available = true;
    } catch (e) {
      debugPrint('Rust story_core chưa nạp được, fallback về Dart Isolate: $e');
      _available = false;
    } finally {
      _initAttempted = true;
    }
  }

  Future<void> _syncDictsIfNeeded(DictManager dict) async {
    if (_dictsSynced &&
        _syncedRevision == dict.revision &&
        _syncedOverrides == dict.hasOverrides) {
      return;
    }

    if (dict.hasOverrides) {
      await rust_api.initDictsRawBytes(
        phienAm: dict.phienAm,
        coreBytes: dict.core.rawBytes,
        pronounsBytes: dict.pronouns.rawBytes,
        vietPhraseBytes: dict.vietPhrase.rawBytes,
        communityNamesBytes: dict.communityNames.rawBytes,
        luatNhanRules: [
          for (final r in dict.luatNhan.allRules)
            (r.prefix, r.suffix, r.vietPrefix, r.vietSuffix),
        ],
      );
    } else {
      // Nạp thẳng asset .gz và đường dẫn file đã biên dịch sang Rust:
      // tránh gọi dict.ensureLoaded() để không tạo bản sao từ điển trên Dart Heap.
      final paths = await dict.dictPaths();
      final phienAmGz = (await rootBundle.load(
        'assets/dict/chinese_phien_am.txt.gz',
      )).buffer.asUint8List();
      final xianxiaCore = (await rootBundle.load(
        'assets/dict/xianxia_core.txt',
      )).buffer.asUint8List();
      final pronounsGz = (await rootBundle.load('assets/dict/pronouns.txt.gz'))
          .buffer
          .asUint8List();
      final luatNhanGz = (await rootBundle.load('assets/dict/luat_nhan.txt.gz'))
          .buffer
          .asUint8List();

      await rust_api.initDicts(
        phienAmGz: phienAmGz,
        xianxiaCore: xianxiaCore,
        pronounsGz: pronounsGz,
        luatNhanGz: luatNhanGz,
        vietPhraseSortedPath: paths.vietPhrasePath,
        communityNamesSortedPath: paths.communityNamesPath,
        customPronounsSortedPath: paths.pronounsPath,
        customPhienAmPath: paths.customPhienAmPath,
        customLuatNhanPath: paths.customLuatNhanPath,
      );
    }

    _dictsSynced = true;
    _syncedRevision = dict.revision;
    _syncedOverrides = dict.hasOverrides;
  }

  @override
  Future<ChapterContent> translateChapter(
    ChapterContent raw, {
    required DictManager dict,
    List<GlossaryEntry> glossary = const [],
    TranslateChapterOptions options = const TranslateChapterOptions(),
  }) async {
    if (!await ensureAvailable()) {
      return _fallback.translateChapter(
        raw,
        dict: dict,
        glossary: glossary,
        options: options,
      );
    }
    try {
      await _syncDictsIfNeeded(dict);
      final out = await rust_api.translateChapter(
        title: raw.title,
        paragraphs: raw.paragraphs,
        options: rust_api.TranslateOptsDto(
          invertDe: options.invertDe,
          useLuatNhan: options.useLuatNhan,
          filterParticles: options.filterParticles,
          pronounProfile: switch (options.pronounProfile) {
            PronounProfile.classic => 0,
            PronounProfile.modern => 1,
            PronounProfile.off => 2,
          },
        ),
        glossary: [
          for (final g in glossary)
            rust_api.GlossaryItem(
              source: g.source,
              target: g.target,
              isGlobal: g.isGlobal,
            ),
        ],
      );
      if (out.isEmpty) {
        return raw;
      }
      return ChapterContent(
        url: raw.url,
        title: out.first,
        paragraphs: out.length > 1 ? out.sublist(1) : const [],
        nextUrl: raw.nextUrl,
        prevUrl: raw.prevUrl,
      );
    } catch (e) {
      debugPrint('Lỗi Rust translateChapter, fallback về Dart: $e');
      return _fallback.translateChapter(
        raw,
        dict: dict,
        glossary: glossary,
        options: options,
      );
    }
  }

  @override
  Future<BpeHandle> loadBpeFromJsonFile(String path) async {
    if (await ensureAvailable()) {
      try {
        final jsonStr = await File(path).readAsString();
        await rust_api.bpeLoadHfJson(handleId: path, jsonStr: jsonStr);
        return BpeHandle(id: path);
      } catch (e) {
        debugPrint('Rust bpeLoadHfJson lỗi, fallback sang Dart tokenizer: $e');
      }
    }
    return _fallback.loadBpeFromJsonFile(path);
  }

  @override
  Future<BpeHandle> loadBpeFromSpmFile(String path) async {
    if (await ensureAvailable()) {
      try {
        final bytes = await File(path).readAsBytes();
        await rust_api.bpeLoadSpm(handleId: path, bytes: bytes);
        return BpeHandle(id: path);
      } catch (e) {
        debugPrint('Rust bpeLoadSpm lỗi, fallback sang Dart tokenizer: $e');
      }
    }
    return _fallback.loadBpeFromSpmFile(path);
  }

  @override
  Future<List<List<int>>> encodeBpeBatch(
    BpeHandle handle,
    List<String> texts,
  ) async {
    if (texts.isEmpty) return const [];
    if (handle.isNative && await ensureAvailable()) {
      final res = await rust_api.bpeEncodeBatch(
        handleId: handle.id,
        texts: texts,
      );
      return [for (final seq in res) seq.toList(growable: false)];
    }
    return _fallback.encodeBpeBatch(handle, texts);
  }

  @override
  Future<List<String>> decodeBpeBatch(
    BpeHandle handle,
    List<List<int>> sequences,
  ) async {
    if (sequences.isEmpty) return const [];
    if (handle.isNative && await ensureAvailable()) {
      final nativeSeqs = [for (final s in sequences) Int32List.fromList(s)];
      return rust_api.bpeDecodeBatch(
        handleId: handle.id,
        sequences: nativeSeqs,
      );
    }
    return _fallback.decodeBpeBatch(handle, sequences);
  }
}
