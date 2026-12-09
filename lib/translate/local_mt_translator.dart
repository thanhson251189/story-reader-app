import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/models.dart';
import 'bpe_tokenizer.dart';
import 'cjk_utils.dart';
import 'local_mt_models.dart';

/// Lớp trừu tượng giao tiếp bộ suy luận ONNX (có thể mock trong unit test).
abstract class LocalMtBackend {
  Future<bool> loadModel(Map<String, Object?> args);
  Future<List<List<int>>> translateBatch(
    List<List<int>> sequences,
    int maxNewTokens,
  );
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
    int maxNewTokens,
  ) async {
    final raw = await _channel.invokeMethod<List<dynamic>>('translateBatch', {
      'sequences': sequences,
      'maxNewTokens': maxNewTokens,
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
  final BpeTokenizer src;
  final BpeTokenizer tgt;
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

  final Map<String, _LoadedTokenizerSet> _tokCache = {};
  static const _maxChunkCjk = 140;
  static const _batchChunkSize = 8;

  LocalMtTranslator({required this.manager, LocalMtBackend? backend})
    : backend = backend ?? MethodChannelLocalMtBackend();

  Future<ChapterContent> translateChapter(
    ChapterContent raw, {
    required LocalMtPack pack,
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

    // Tách riêng phần tiêu đề chương (`第123章 ...` -> `Chương 123: ...`).
    final normalizedHeading = CjkUtils.normalizeChapterHeading(raw.title);
    String? headingPrefix;
    var rawTitleBody = raw.title;
    if (normalizedHeading != raw.title) {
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
      final chunks = splitForModel(pText);
      final start = allChunks.length;
      allChunks.addAll(chunks);
      paraRanges.add((start: start, count: chunks.length));
    }

    final translatedChunks = List<String>.filled(allChunks.length, '');
    for (var i = 0; i < allChunks.length; i += _batchChunkSize) {
      final end = (i + _batchChunkSize).clamp(0, allChunks.length);
      final batchTexts = allChunks.sublist(i, end);
      final encodedSeqs = [for (final t in batchTexts) tok.src.encode(t)];
      var maxSrcLen = 0;
      for (final s in encodedSeqs) {
        if (s.length > maxSrcLen) maxSrcLen = s.length;
      }
      if (maxSrcLen == 0) continue;
      final maxNewTokens = (maxSrcLen * 2 + 24).clamp(64, 384);
      final outIds = await backend.translateBatch(encodedSeqs, maxNewTokens);
      for (var j = 0; j < batchTexts.length && j < outIds.length; j++) {
        final decoded = tok.tgt.decode(outIds[j]).trim();
        translatedChunks[i + j] = decoded.isEmpty ? batchTexts[j] : decoded;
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
      final jsonStr = await File(p.join(dirPath, 'tokenizer.json'))
          .readAsString();
      final tok = BpeTokenizer.fromHuggingFaceJson(jsonStr);
      loaded = _LoadedTokenizerSet(src: tok, tgt: tok);
    } else {
      final srcBytes = await File(p.join(dirPath, 'source.spm')).readAsBytes();
      final tgtBytes = await File(p.join(dirPath, 'target.spm')).readAsBytes();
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
      loaded = _LoadedTokenizerSet(
        src: BpeTokenizer.fromSentencePieceBytes(srcBytes),
        tgt: BpeTokenizer.fromSentencePieceBytes(tgtBytes),
        keepIds: keepIds,
      );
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

  static List<String> _splitByStops(String text, Set<String> stops) {
    final out = <String>[];
    final cur = StringBuffer();
    for (final r in text.runes) {
      final ch = String.fromCharCode(r);
      cur.write(ch);
      if (stops.contains(ch)) {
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
