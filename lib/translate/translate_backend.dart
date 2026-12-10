import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../core/models.dart';
import 'bpe_tokenizer.dart';
import 'compact_phrase_dict.dart';
import 'dict_manager.dart';
import 'glossary.dart';
import 'luat_nhan.dart';
import 'vietphrase_engine.dart';

/// Tùy chọn dịch offline VietPhrase dùng chung cho Dart Isolate và Rust FFI.
class TranslateChapterOptions {
  final bool invertDe;
  final bool useLuatNhan;
  final bool filterParticles;
  final PronounProfile pronounProfile;

  const TranslateChapterOptions({
    this.invertDe = true,
    this.useLuatNhan = true,
    this.filterParticles = true,
    this.pronounProfile = PronounProfile.classic,
  });
}

/// Handle trỏ tới BPE tokenizer đã nạp (ở Rust `BPE_CACHE` hoặc ở Dart `BpeTokenizer`).
/// Khi chạy trên Rust, [dartTokenizer] là `null` để tránh nạp & giữ 2 bản sao trong RAM.
class BpeHandle {
  final String id;
  final BpeTokenizer? dartTokenizer;

  const BpeHandle({required this.id, this.dartTokenizer});

  bool get isNative => dartTokenizer == null;
}

/// Snapshot từ điển có thể truyền qua Isolate với chi phí serialize tối thiểu
/// (`Uint8List` raw bytes của `CompactPhraseDict` thay vì copy từng String).
class DictPayload {
  final Map<String, String> phienAm;
  final Uint8List coreBytes;
  final Uint8List pronounsBytes;
  final Uint8List vietPhraseBytes;
  final Uint8List communityNamesBytes;
  final List<
    ({
      String patternPrefix,
      String patternSuffix,
      String vietPrefix,
      String vietSuffix,
    })
  >
  luatNhanRules;

  const DictPayload({
    required this.phienAm,
    required this.coreBytes,
    required this.pronounsBytes,
    required this.vietPhraseBytes,
    required this.communityNamesBytes,
    required this.luatNhanRules,
  });

  factory DictPayload.fromDictManager(DictManager dict) {
    return DictPayload(
      phienAm: dict.phienAm,
      coreBytes: dict.core.rawBytes,
      pronounsBytes: dict.pronouns.rawBytes,
      vietPhraseBytes: dict.vietPhrase.rawBytes,
      communityNamesBytes: dict.communityNames.rawBytes,
      luatNhanRules: [
        for (final r in dict.luatNhan.allRules)
          (
            patternPrefix: r.prefix,
            patternSuffix: r.suffix,
            vietPrefix: r.vietPrefix,
            vietSuffix: r.vietSuffix,
          ),
      ],
    );
  }

  DictManager toDictManager() {
    return DictManager(
      phienAmOverride: phienAm,
      coreOverride: CompactPhraseDict.fromSortedBytes(coreBytes),
      pronounsOverride: CompactPhraseDict.fromSortedBytes(pronounsBytes),
      vietPhraseOverride: CompactPhraseDict.fromSortedBytes(vietPhraseBytes),
      communityNamesOverride: CompactPhraseDict.fromSortedBytes(
        communityNamesBytes,
      ),
      luatNhanOverride: LuatNhanEngine.fromRules([
        for (final r in luatNhanRules)
          LuatNhanRule(
            prefix: r.patternPrefix,
            suffix: r.patternSuffix,
            vietPrefix: r.vietPrefix,
            vietSuffix: r.vietSuffix,
          ),
      ]),
    );
  }
}

/// Giao diện backend cho lõi dịch thuật & BPE tokenizer.
/// Tách rõ hợp đồng để dễ dàng hoán đổi giữa `DartTranslateBackend` (Isolate)
/// và `RustTranslateBackend` (flutter_rust_bridge).
abstract class TranslateCoreBackend {
  Future<ChapterContent> translateChapter(
    ChapterContent raw, {
    required DictManager dict,
    List<GlossaryEntry> glossary = const [],
    TranslateChapterOptions options = const TranslateChapterOptions(),
  });

  Future<BpeHandle> loadBpeFromJsonFile(String path);
  Future<BpeHandle> loadBpeFromSpmFile(String path);
  Future<List<List<int>>> encodeBpeBatch(BpeHandle handle, List<String> texts);
  Future<List<String>> decodeBpeBatch(
    BpeHandle handle,
    List<List<int>> sequences,
  );
}

/// Implementation thuần Dart đẩy các tác vụ nặng CPU sang background `Isolate`.
class DartTranslateBackend implements TranslateCoreBackend {
  const DartTranslateBackend();

  @override
  Future<ChapterContent> translateChapter(
    ChapterContent raw, {
    required DictManager dict,
    List<GlossaryEntry> glossary = const [],
    TranslateChapterOptions options = const TranslateChapterOptions(),
  }) async {
    await dict.ensureLoaded();
    final totalChars =
        raw.title.length +
        raw.paragraphs.fold<int>(0, (sum, p) => sum + p.length);
    if (totalChars < 1200 && dict.vietPhrase.entryCount < 5000) {
      return VietPhraseEngine(dict).convertChapter(
        raw,
        glossary: glossary,
        invertDe: options.invertDe,
        useLuatNhan: options.useLuatNhan,
        filterParticles: options.filterParticles,
        pronounProfile: options.pronounProfile,
      );
    }

    final payload = DictPayload.fromDictManager(dict);
    final rawGlossary = [
      for (final g in glossary)
        (source: g.source, target: g.target, isGlobal: g.isGlobal),
    ];
    return Isolate.run(() {
      final localDict = payload.toDictManager();
      final localGlossary = [
        for (final g in rawGlossary)
          GlossaryEntry(
            id: 0,
            source: g.source,
            target: g.target,
            storyUrl: g.isGlobal ? null : '',
          ),
      ];
      return VietPhraseEngine(localDict).convertChapter(
        raw,
        glossary: localGlossary,
        invertDe: options.invertDe,
        useLuatNhan: options.useLuatNhan,
        filterParticles: options.filterParticles,
        pronounProfile: options.pronounProfile,
      );
    });
  }

  @override
  Future<BpeHandle> loadBpeFromJsonFile(String path) async {
    final jsonStr = await File(path).readAsString();
    final tok = await Isolate.run(
      () => BpeTokenizer.fromHuggingFaceJson(jsonStr),
    );
    return BpeHandle(id: path, dartTokenizer: tok);
  }

  @override
  Future<BpeHandle> loadBpeFromSpmFile(String path) async {
    final bytes = await File(path).readAsBytes();
    final tok = await Isolate.run(
      () => BpeTokenizer.fromSentencePieceBytes(bytes),
    );
    return BpeHandle(id: path, dartTokenizer: tok);
  }

  @override
  Future<List<List<int>>> encodeBpeBatch(BpeHandle handle, List<String> texts) {
    final tokenizer = handle.dartTokenizer;
    if (tokenizer == null) {
      throw StateError('DartTranslateBackend cần dartTokenizer trên BpeHandle');
    }
    if (texts.isEmpty) return Future.value(const []);
    final totalLen = texts.fold<int>(0, (s, t) => s + t.length);
    if (totalLen < 300) {
      return Future.value([for (final t in texts) tokenizer.encode(t)]);
    }
    return Isolate.run(() => [for (final t in texts) tokenizer.encode(t)]);
  }

  @override
  Future<List<String>> decodeBpeBatch(
    BpeHandle handle,
    List<List<int>> sequences,
  ) {
    final tokenizer = handle.dartTokenizer;
    if (tokenizer == null) {
      throw StateError('DartTranslateBackend cần dartTokenizer trên BpeHandle');
    }
    if (sequences.isEmpty) return Future.value(const []);
    return Isolate.run(() => [for (final s in sequences) tokenizer.decode(s)]);
  }
}
