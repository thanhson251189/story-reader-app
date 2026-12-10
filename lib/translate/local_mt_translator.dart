import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/models.dart';
import 'cjk_utils.dart';
import 'glossary.dart';
import 'local_mt_models.dart';
import 't2s.dart';
import 'translate_backend.dart';
import 'vietphrase_engine.dart';

/// Lớp trừu tượng giao tiếp bộ suy luận ONNX (có thể mock trong unit test).
abstract class LocalMtBackend {
  Future<bool> loadModel(Map<String, Object?> args);
  Future<List<List<int>>> translateBatch(
    List<List<int>> sequences,
    int maxNewTokens, {
    int beamWidth = 3,
  });
  Future<void> unloadModel();
}

class MethodChannelLocalMtBackend implements LocalMtBackend {
  static const _channel = MethodChannel('story_reader/onnx_mt');

  @override
  Future<bool> loadModel(Map<String, Object?> args) async {
    final ok = await _channel.invokeMethod<bool>('loadModel', args);
    return ok == true;
  }

  @override
  Future<List<List<int>>> translateBatch(
    List<List<int>> sequences,
    int maxNewTokens, {
    int beamWidth = 3,
  }) async {
    final raw = await _channel.invokeMethod<List<dynamic>>('translateBatch', {
      'sequences': sequences,
      'maxNewTokens': maxNewTokens,
      'beamWidth': beamWidth,
    });
    if (raw == null) return const [];
    return [
      for (final item in raw)
        [for (final id in (item as List<dynamic>)) (id as num).toInt()],
    ];
  }

  @override
  Future<void> unloadModel() async {
    await _channel.invokeMethod<bool>('unloadModel');
  }
}

class _LoadedTokenizerSet {
  final BpeHandle src;
  final BpeHandle tgt;
  final List<int>? keepIds;

  const _LoadedTokenizerSet({
    required this.src,
    required this.tgt,
    this.keepIds,
  });
}

/// Bộ dịch AI Offline bằng mô hình ONNX (MoxhiMT-30 / HachimiMT-60-QT).
class LocalMtTranslator {
  final LocalMtManager manager;
  final LocalMtBackend backend;
  final TranslateCoreBackend coreBackend;

  final Map<String, _LoadedTokenizerSet> _tokCache = {};
  static const _maxChunkCjk = 140;
  static const _batchChunkSize = 8;

  LocalMtTranslator({
    required this.manager,
    LocalMtBackend? backend,
    TranslateCoreBackend? coreBackend,
  }) : backend = backend ?? MethodChannelLocalMtBackend(),
       coreBackend = coreBackend ?? const DartTranslateBackend();

  Future<ChapterContent> translateChapter(
    ChapterContent raw, {
    required LocalMtPack pack,
    List<GlossaryEntry> glossary = const [],
    VietPhraseEngine? fallbackConverter,
    PronounProfile pronounProfile = PronounProfile.classic,
    int beamWidth = 3,
  }) async {
    final dirPath = await manager.packDirPath(pack);
    if (!await manager.isInstalled(pack)) {
      throw StateError('Chưa tải mô hình ${pack.shortName}.');
    }

    final tok = await _loadTokenizers(pack, dirPath);
    await backend.loadModel({
      'modelId': pack.id,
      'modelDir': dirPath,
      'layout': pack.layout,
      'encoderFile': pack.encoderFile,
      'decoderFile': pack.decoderFile,
      'decoderPastFile': pack.decoderPastFile,
      'keepIds': tok.keepIds,
      'decoderLayers': pack.decoderLayers,
      'numHeads': pack.numHeads,
      'headDim': pack.headDim,
      'startTokenId': pack.startTokenId,
      'eosTokenId': pack.eosTokenId,
    });

    final storyNames = <String, String>{};
    final globalNames = <String, String>{};
    for (final g in glossary) {
      if (g.source.isEmpty || g.target.isEmpty) continue;
      final simpKey = TradToSimp.convert(g.source);
      if (g.isGlobal) {
        globalNames[g.source] = g.target;
        if (simpKey != g.source) {
          globalNames.putIfAbsent(simpKey, () => g.target);
        }
      } else {
        storyNames[g.source] = g.target;
        if (simpKey != g.source) {
          storyNames.putIfAbsent(simpKey, () => g.target);
        }
      }
    }

    // Chuyển Phồn thể -> Giản thể trước khi đưa vào MarianMT (vocab Moxhi/Hachimi là Giản thể).
    final simpTitle = TradToSimp.convert(raw.title);
    // Tách riêng phần tiêu đề chương (`第123章 ...` -> `Chương 123: ...`).
    final normalizedHeading = CjkUtils.normalizeChapterHeading(simpTitle);
    String? headingPrefix;
    var rawTitleBody = simpTitle;
    if (normalizedHeading != simpTitle) {
      final colon = normalizedHeading.indexOf(':');
      if (colon > 0) {
        headingPrefix = normalizedHeading.substring(0, colon).trim();
        rawTitleBody = normalizedHeading.substring(colon + 1).trim();
      } else {
        headingPrefix = normalizedHeading;
        rawTitleBody = '';
      }
    }

    final allChunks = <String>[];
    final paraRanges = <({int start, int count})>[];

    int titleStart = -1;
    int titleCount = 0;
    if (rawTitleBody.isNotEmpty && CjkUtils.stats(rawTitleBody).cjk > 0) {
      titleStart = allChunks.length;
      final chunks = splitForModel(rawTitleBody);
      allChunks.addAll(chunks);
      titleCount = chunks.length;
    }

    for (final pText in raw.paragraphs) {
      if (CjkUtils.stats(pText).cjk == 0) {
        paraRanges.add((start: -1, count: 0));
        continue;
      }
      final chunks = splitForModel(TradToSimp.convert(pText));
      final start = allChunks.length;
      allChunks.addAll(chunks);
      paraRanges.add((start: start, count: chunks.length));
    }

    final safeBeam = beamWidth.clamp(1, 4);
    final translatedChunks = List<String>.filled(allChunks.length, '');
    for (var i = 0; i < allChunks.length; i += _batchChunkSize) {
      final end = (i + _batchChunkSize).clamp(0, allChunks.length);
      final batchTexts = allChunks.sublist(i, end);
      final encodedSeqs = await coreBackend.encodeBpeBatch(tok.src, batchTexts);
      var maxSrcLen = 0;
      for (final s in encodedSeqs) {
        if (s.length > maxSrcLen) maxSrcLen = s.length;
      }
      if (maxSrcLen == 0) continue;
      final maxNewTokens = (maxSrcLen * 2.5 + 32).round().clamp(64, 480);
      final outIds = await backend.translateBatch(
        encodedSeqs,
        maxNewTokens,
        beamWidth: safeBeam,
      );
      final decodedList = await coreBackend.decodeBpeBatch(tok.tgt, outIds);
      for (var j = 0; j < batchTexts.length && j < decodedList.length; j++) {
        final decoded = decodedList[j].trim();
        translatedChunks[i + j] = _postProcessChunk(
          sourceChunk: batchTexts[j],
          decoded: decoded,
          storyNames: storyNames,
          globalNames: globalNames,
          fallbackConverter: fallbackConverter,
          pronounProfile: pronounProfile,
        );
      }
    }

    var finalTitle = normalizedHeading;
    if (titleStart >= 0 && titleCount > 0) {
      final body = _joinChunks(
        translatedChunks.sublist(titleStart, titleStart + titleCount),
      );
      final cleanedBody = CjkUtils.normalizePunctuation(
        body,
        capitalizeAfterColon: true,
      );
      finalTitle = headingPrefix == null
          ? cleanedBody
          : (cleanedBody.isEmpty
                ? headingPrefix
                : '$headingPrefix: $cleanedBody');
    }

    final outParagraphs = <String>[];
    for (var i = 0; i < raw.paragraphs.length; i++) {
      final range = paraRanges[i];
      if (range.start < 0 || range.count == 0) {
        outParagraphs.add(raw.paragraphs[i]);
        continue;
      }
      final joined = _joinChunks(
        translatedChunks.sublist(range.start, range.start + range.count),
      );
      outParagraphs.add(CjkUtils.normalizePunctuation(joined));
    }

    return ChapterContent(
      url: raw.url,
      title: finalTitle,
      paragraphs: outParagraphs,
      nextUrl: raw.nextUrl,
      prevUrl: raw.prevUrl,
    );
  }

  Future<void> unload() async {
    await backend.unloadModel();
  }

  Future<_LoadedTokenizerSet> _loadTokenizers(
    LocalMtPack pack,
    String dirPath,
  ) async {
    final cached = _tokCache[pack.id];
    if (cached != null) return cached;

    late final _LoadedTokenizerSet loaded;
    if (pack.layout == 'merged') {
      final tok = await coreBackend.loadBpeFromJsonFile(
        p.join(dirPath, 'tokenizer.json'),
      );
      loaded = _LoadedTokenizerSet(src: tok, tgt: tok);
    } else {
      List<int>? keepIds;
      final trimFile = File(p.join(dirPath, 'trim_meta.json'));
      if (await trimFile.exists()) {
        final decoded = jsonDecode(await trimFile.readAsString());
        if (decoded is Map<String, dynamic> && decoded['keep_ids'] is List) {
          keepIds = [
            for (final v in (decoded['keep_ids'] as List<dynamic>))
              (v as num).toInt(),
          ];
        }
      }
      final srcTok = await coreBackend.loadBpeFromSpmFile(
        p.join(dirPath, 'source.spm'),
      );
      final tgtTok = await coreBackend.loadBpeFromSpmFile(
        p.join(dirPath, 'target.spm'),
      );
      loaded = _LoadedTokenizerSet(src: srcTok, tgt: tgtTok, keepIds: keepIds);
    }
    _tokCache[pack.id] = loaded;
    return loaded;
  }

  /// Chia đoạn văn bản dài thành từng câu/mệnh đề <= [_maxChunkCjk] ký tự Hán.
  static List<String> splitForModel(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];
    if (CjkUtils.stats(trimmed).cjk <= _maxChunkCjk && trimmed.length <= 260) {
      return [trimmed];
    }

    final sentences = _splitByStops(trimmed, const {'。', '！', '？', '；', '\n'});
    final out = <String>[];
    final buf = StringBuffer();
    var bufCjk = 0;

    void flushBuf() {
      final s = buf.toString().trim();
      if (s.isNotEmpty) out.add(s);
      buf.clear();
      bufCjk = 0;
    }

    void appendPiece(String piece) {
      final c = CjkUtils.stats(piece).cjk;
      if (bufCjk > 0 && bufCjk + c > _maxChunkCjk) {
        flushBuf();
      }
      if (c > _maxChunkCjk) {
        flushBuf();
        final subClauses = _splitByStops(piece, const {'，', '、', '：', ','});
        if (subClauses.length > 1) {
          for (final sc in subClauses) {
            final scCjk = CjkUtils.stats(sc).cjk;
            if (scCjk > _maxChunkCjk) {
              flushBuf();
              out.addAll(_hardSplitByCjk(sc, _maxChunkCjk));
            } else {
              if (bufCjk > 0 && bufCjk + scCjk > _maxChunkCjk) flushBuf();
              buf.write(sc);
              bufCjk += scCjk;
            }
          }
          flushBuf();
        } else {
          out.addAll(_hardSplitByCjk(piece, _maxChunkCjk));
        }
      } else {
        buf.write(piece);
        bufCjk += c;
      }
    }

    for (final s in sentences) {
      appendPiece(s);
    }
    flushBuf();
    return out;
  }

  static const _closingQuotes = <String>{
    '”',
    '」',
    '』',
    '’',
    '）',
    '》',
    '】',
    '"',
  };

  static final _cjkRunRe = RegExp(
    r'[\u4E00-\u9FFF\u3400-\u4DBF\uF900-\uFAFF]+',
  );
  static final _dupCommaRe = RegExp(r',\s*,+');
  static final _dupDotRe = RegExp(r'(?<!\.)\.\.(?!\.)');
  static final _multiSpaceRe = RegExp(r' {2,}');

  static String _postProcessChunk({
    required String sourceChunk,
    required String decoded,
    required Map<String, String> storyNames,
    required Map<String, String> globalNames,
    required VietPhraseEngine? fallbackConverter,
    required PronounProfile pronounProfile,
  }) {
    var result = decoded.trim();
    final srcCjk = CjkUtils.stats(sourceChunk).cjk;

    // A. Vá nếu đầu ra rỗng, sót >= 1/2 chữ Hán, hoặc mất nội dung bất thường
    // (dịch quá ngắn so với nguồn dài) bằng Convert offline.
    if (fallbackConverter != null) {
      final remCjk = CjkUtils.stats(result).cjk;
      final tooShortDrop =
          srcCjk >= 12 && result.isNotEmpty && result.length < srcCjk;
      if (result.isEmpty ||
          tooShortDrop ||
          (srcCjk >= 4 && remCjk * 2 >= srcCjk)) {
        result = fallbackConverter.convertText(
          sourceChunk,
          storyNames: storyNames,
          globalNames: globalNames,
          pronounProfile: pronounProfile,
          capitalize: false,
        );
      } else if (remCjk > 0) {
        result = result.replaceAllMapped(
          _cjkRunRe,
          (m) => fallbackConverter.convertText(
            m[0]!,
            storyNames: storyNames,
            globalNames: globalNames,
            pronounProfile: pronounProfile,
            capitalize: false,
          ),
        );
      }
    } else if (result.isEmpty) {
      result = sourceChunk;
    }

    // B. Chuẩn hoá tên riêng / thuật ngữ trong Glossary (ưu tiên truyện > toàn cục, dài trước).
    final entries = <MapEntry<String, String>>[];
    final seen = <String>{};
    void collect(Map<String, String> map) {
      for (final e in map.entries) {
        if (e.key.isEmpty || e.value.isEmpty) continue;
        if (!sourceChunk.contains(e.key)) continue;
        if (seen.add(e.key)) entries.add(e);
      }
    }

    collect(storyNames);
    collect(globalNames);
    entries.sort((a, b) => b.key.runes.length.compareTo(a.key.runes.length));

    if (entries.isNotEmpty) {
      final placeholders = <String, String>{};
      for (var idx = 0; idx < entries.length; idx++) {
        final src = entries[idx].key;
        final dst = entries[idx].value;
        final token = '\uE000$idx\uE001';
        var changed = false;

        if (result.contains(src)) {
          result = result.replaceAll(src, token);
          changed = true;
        }
        // Thu thập các biến thể có thể xuất hiện trong đầu ra ONNX:
        // âm Hán-Việt, nghĩa VietPhrase/Core, và chính dst viết khác hoa/thường.
        final variants = <String>{dst};
        if (fallbackConverter != null && src.runes.length >= 2) {
          final hv = _hanVietLower(src, fallbackConverter);
          if (hv != null && hv.isNotEmpty) variants.add(hv);
          final vp = fallbackConverter.dict.vietPhrase.lookup(src);
          if (vp != null && vp.trim().isNotEmpty) variants.add(vp.trim());
          final core = fallbackConverter.dict.core.lookup(src);
          if (core != null && core.trim().isNotEmpty) {
            variants.add(core.trim());
          }
        }
        final sortedVariants = variants.toList()
          ..sort((a, b) => b.length.compareTo(a.length));
        for (final variant in sortedVariants) {
          if (variant.length < 2) continue;
          final re = RegExp(
            '(?<![\\p{L}\\p{N}])${RegExp.escape(variant)}(?![\\p{L}\\p{N}])',
            caseSensitive: false,
            unicode: true,
          );
          if (re.hasMatch(result)) {
            result = result.replaceAll(re, token);
            changed = true;
          }
        }
        if (changed) {
          placeholders[token] = dst;
        }
      }
      placeholders.forEach((token, dst) {
        result = result.replaceAll(token, dst);
      });
    }

    // C. Dọn dấu câu và khoảng trắng lặp bất thường.
    result = result
        .replaceAll(_dupCommaRe, ',')
        .replaceAll(_dupDotRe, '.')
        .replaceAll(_multiSpaceRe, ' ')
        .trim();
    return result;
  }

  static String? _hanVietLower(String chinese, VietPhraseEngine engine) {
    final parts = <String>[];
    for (final r in chinese.runes) {
      if (!CjkUtils.isCjkRune(r)) return null;
      final hv = engine.dict.phienAm[String.fromCharCode(r)];
      if (hv == null || hv.isEmpty) return null;
      parts.add(hv.toLowerCase());
    }
    return parts.join(' ');
  }

  static List<String> _splitByStops(String text, Set<String> stops) {
    final out = <String>[];
    final cur = StringBuffer();
    final runes = text.runes.toList(growable: false);
    var i = 0;
    while (i < runes.length) {
      final ch = String.fromCharCode(runes[i]);
      cur.write(ch);
      i++;
      if (stops.contains(ch)) {
        // Giữ dấu đóng ngoặc kép/đơn đi cùng câu kết thúc, tránh tách rời sang chunk sau.
        while (i < runes.length &&
            _closingQuotes.contains(String.fromCharCode(runes[i]))) {
          cur.write(String.fromCharCode(runes[i]));
          i++;
        }
        final s = cur.toString().trim();
        if (s.isNotEmpty) out.add(s);
        cur.clear();
      }
    }
    final rem = cur.toString().trim();
    if (rem.isNotEmpty) out.add(rem);
    return out;
  }

  static List<String> _hardSplitByCjk(String text, int maxCjk) {
    final out = <String>[];
    final cur = StringBuffer();
    var cjk = 0;
    for (final r in text.runes) {
      final ch = String.fromCharCode(r);
      cur.write(ch);
      if (CjkUtils.isCjkRune(r)) cjk++;
      if (cjk >= maxCjk) {
        final s = cur.toString().trim();
        if (s.isNotEmpty) out.add(s);
        cur.clear();
        cjk = 0;
      }
    }
    final rem = cur.toString().trim();
    if (rem.isNotEmpty) out.add(rem);
    return out;
  }

  static String _joinChunks(List<String> chunks) => [
    for (final c in chunks)
      if (c.trim().isNotEmpty) c.trim(),
  ].join(' ');
}
