import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'cjk_utils.dart';
import 'glossary.dart';
import 'vietphrase_engine.dart';

enum AiProvider { gemini, deepseek, openaiCompatible }

enum TranslateStyle { xianxia, wuxia, modern, custom }

class TranslationException implements Exception {
  final String message;
  const TranslationException(this.message);

  @override
  String toString() => message;
}

class AiConfig {
  final AiProvider provider;
  final String apiKey;
  final String baseUrl;
  final String model;
  final TranslateStyle style;
  final String customPrompt;

  const AiConfig({
    required this.provider,
    required this.apiKey,
    this.baseUrl = '',
    required this.model,
    this.style = TranslateStyle.xianxia,
    this.customPrompt = '',
  });

  bool get hasKey => apiKey.trim().isNotEmpty;

  static String defaultBaseUrl(AiProvider p) => switch (p) {
    AiProvider.gemini => 'https://generativelanguage.googleapis.com/v1beta',
    AiProvider.deepseek => 'https://api.deepseek.com/v1',
    AiProvider.openaiCompatible => 'https://openrouter.ai/api/v1',
  };

  static String defaultModel(AiProvider p) => switch (p) {
    AiProvider.gemini => 'gemini-2.5-flash',
    AiProvider.deepseek => 'deepseek-chat',
    AiProvider.openaiCompatible => 'deepseek/deepseek-chat',
  };

  static List<String> suggestedModels(AiProvider p) => switch (p) {
    AiProvider.gemini => const [
      'gemini-2.5-flash',
      'gemini-2.5-flash-lite',
      'gemini-2.5-pro',
    ],
    AiProvider.deepseek => const ['deepseek-chat', 'deepseek-reasoner'],
    AiProvider.openaiCompatible => const [
      'deepseek/deepseek-chat',
      'google/gemini-2.5-flash',
      'gpt-4o-mini',
    ],
  };

  static String providerLabel(AiProvider p) => switch (p) {
    AiProvider.gemini => 'Gemini',
    AiProvider.deepseek => 'DeepSeek',
    AiProvider.openaiCompatible => 'OpenAI-compatible',
  };

  static String styleLabel(TranslateStyle s) => switch (s) {
    TranslateStyle.xianxia => 'Tiên hiệp / Huyền huyễn',
    TranslateStyle.wuxia => 'Kiếm hiệp / Cổ trang',
    TranslateStyle.modern => 'Đô thị / Hiện đại',
    TranslateStyle.custom => 'Tuỳ chỉnh',
  };

  String resolvedPrompt({PronounProfile? pronounProfile}) {
    final role = switch (style) {
      TranslateStyle.xianxia =>
        'Bạn là dịch giả tiểu thuyết tiên hiệp, tu chân, huyền huyễn Trung–Việt chuyên nghiệp. '
            'Hãy dịch mượt mà, giàu khí chất cổ phong, giữ thuật ngữ Hán-Việt chuẩn xác '
            '(cảnh giới, công pháp, linh khí, đan dược, pháp bảo, tông môn) và xưng hô phù hợp '
            'như: tại hạ, các hạ, đạo hữu, tiền bối, vãn bối, sư huynh/tỷ/đệ/muội, bổn tọa, lão phu.',
      TranslateStyle.wuxia =>
        'Bạn là dịch giả tiểu thuyết kiếm hiệp, võ lâm, lịch sử cổ trang Trung–Việt. '
            'Hãy dịch văn phong hào sảng, súc tích, chuẩn thuật ngữ giang hồ (nội công, chiêu thức, '
            'chưởng pháp, kiếm khí, tiêu cục, khách điếm) và xưng hô cổ trang tự nhiên.',
      TranslateStyle.modern =>
        'Bạn là dịch giả tiểu thuyết đô thị, hiện đại Trung–Việt. '
            'Hãy dịch tự nhiên, gần gũi văn phong tiếng Việt hiện đại, mượt mà khi đọc và nghe audio.',
      TranslateStyle.custom =>
        customPrompt.trim().isNotEmpty
            ? customPrompt.trim()
            : 'Bạn là dịch giả tiểu thuyết mạng Trung–Việt chuyên nghiệp. '
                  'Hãy dịch mượt mà, tự nhiên, đúng ngữ cảnh.',
    };

    final pronounHint = switch (pronounProfile) {
      PronounProfile.classic => '\n- Ưu tiên xưng hô cổ trang nhất quán theo bối cảnh (ta / ngươi / hắn / nàng / y / đạo hữu / tiền bối).',
      PronounProfile.modern => '\n- Ưu tiên xưng hô hiện đại tự nhiên theo ngữ cảnh (tôi / bạn / cậu / anh / cô / họ).',
      PronounProfile.off || null => '',
    };

    return '$role\n\n$_qualityRule$pronounHint\n\n$_formatRule';
  }

  static const _qualityRule =
      'TIÊU CHUẨN CHẤT LƯỢNG DỊCH:\n'
      '- Dịch thoát ý, mượt mà như văn bản tiếng Việt xuất bản; sắp xếp lại trật tự từ theo ngữ pháp tiếng Việt, tránh dịch từng chữ cứng nhắc kiểu Convert.\n'
      '- Dịch đầy đủ trọn vẹn ý nghĩa, không lược bỏ câu chữ, không tóm tắt và không tự bịa thêm.\n'
      '- Tuyệt đối không để sót ký tự tiếng Trung (chữ Hán) trong bản dịch.\n'
      '- Giữ xưng hô nhất quán theo quan hệ và địa vị nhân vật xuyên suốt chương; lời thoại tự nhiên theo ngữ khí.\n'
      '- TUÂN THỦ TUYỆT ĐỐI Bảng thuật ngữ / tên riêng đã cung cấp (nếu có), không tự đổi tên nhân vật, địa danh, tông môn hay cảnh giới.\n'
      '- Chuyển thành ngữ, ẩn dụ sang cách diễn đạt tiếng Việt tương đương; tên riêng, địa danh, cảnh giới, chiêu thức chuyển Hán-Việt chuẩn và viết hoa đúng quy tắc.';

  static const _formatRule =
      'QUY TẮC ĐỊNH DẠNG BẮT BUỘC:\n'
      '- Chỉ trả về bản dịch tiếng Việt, không thêm lời bình, giải thích hay markdown.\n'
      '- Nếu có khối <<<CONTEXT_ONLY_DO_NOT_TRANSLATE>>>...<<<END_CONTEXT>>> thì chỉ dùng để tham khảo mạch truyện và xưng hô, KHÔNG dịch lại và KHÔNG đưa vào kết quả.\n'
      '- Giữ nguyên y hệt các thẻ đánh dấu đoạn <<<TITLE>>> và <<<P0>>>, <<<P1>>>... ở đầu mỗi dòng tương ứng.\n'
      '- Không gộp hay tách số thứ tự thẻ <<<Pn>>>.\n'
      '- Số chương đổi sang tiếng Việt tự nhiên (ví dụ: Chương 12: ...).';
}

/// Giao tiếp với các API LLM (Gemini, DeepSeek, OpenAI-compatible) để dịch
/// chương truyện theo lô và trích xuất bảng tên riêng (Glossary).
class AiTranslator {
  final http.Client? client;

  AiTranslator({this.client});

  static const _maxBatchChars = 4200;

  Future<ChapterContent> translateChapter(
    ChapterContent raw, {
    required AiConfig config,
    List<GlossaryEntry> glossary = const [],
    PronounProfile? pronounProfile,
    String? prevChapterContext,
  }) async {
    if (!config.hasKey) {
      throw const TranslationException('Chưa nhập API Key cho AI dịch.');
    }

    // Chỉ kẹp các mục từ điển thực sự xuất hiện trong chương để tiết kiệm token.
    final relevant = _filterGlossary(raw, glossary);
    final glossaryNote = _buildGlossaryPrompt(relevant);
    final basePrompt = config.resolvedPrompt(pronounProfile: pronounProfile);
    final systemPrompt = glossaryNote.isEmpty
        ? basePrompt
        : '$basePrompt\n\n$glossaryNote';

    final batches = _buildBatches(raw);
    var translatedTitle = CjkUtils.normalizeChapterHeading(raw.title);
    final outParagraphs = List<String>.filled(raw.paragraphs.length, '');

    for (var b = 0; b < batches.length; b++) {
      final batch = batches[b];
      final userPrompt = StringBuffer();
      final contextBlock = b == 0
          ? _normalizeContextSnippet(prevChapterContext)
          : _buildPrevBatchContext(
              raw.paragraphs,
              outParagraphs,
              batches[b - 1].indices,
            );
      if (contextBlock.isNotEmpty) {
        userPrompt.writeln('<<<CONTEXT_ONLY_DO_NOT_TRANSLATE>>>');
        userPrompt.writeln(contextBlock);
        userPrompt.writeln('<<<END_CONTEXT>>>');
        userPrompt.writeln();
      }
      if (batch.includeTitle) {
        userPrompt.writeln('<<<TITLE>>> ${raw.title}');
      }
      for (final idx in batch.indices) {
        userPrompt.writeln('<<<P$idx>>> ${raw.paragraphs[idx]}');
      }

      final responseText = await _callModel(
        config: config,
        systemPrompt: systemPrompt,
        userPrompt: userPrompt.toString().trim(),
      );

      final parsed = _parseBatchResponse(
        responseText,
        expectTitle: batch.includeTitle,
        expectedIndices: batch.indices,
        fallbackParagraphs: raw.paragraphs,
        fallbackTitle: translatedTitle,
      );
      if (batch.includeTitle && parsed.title != null) {
        translatedTitle = parsed.title!;
      }
      parsed.paragraphs.forEach((idx, text) {
        if (idx >= 0 && idx < outParagraphs.length) {
          outParagraphs[idx] = text;
        }
      });
    }

    // Hậu kiểm: tìm các đoạn tiếng Trung bị bỏ sót, còn sót chữ Hán hoặc bị tóm tắt/rút gọn bất thường để dịch bù 1 lượt.
    final badIndices = _findBadParagraphIndices(raw.paragraphs, outParagraphs);
    if (badIndices.isNotEmpty && badIndices.length <= 25) {
      final retryPrompt = StringBuffer();
      final retryContext = _buildRetryNeighborContext(
        raw.paragraphs,
        outParagraphs,
        badIndices,
      );
      if (retryContext.isNotEmpty) {
        retryPrompt.writeln('<<<CONTEXT_ONLY_DO_NOT_TRANSLATE>>>');
        retryPrompt.writeln(retryContext);
        retryPrompt.writeln('<<<END_CONTEXT>>>');
        retryPrompt.writeln();
      }
      retryPrompt.write(
        'LƯU Ý QUAN TRỌNG: Các đoạn dưới đây trước đó bị bỏ sót, còn chữ Hán hoặc bị dịch thiếu ý. '
        'Hãy dịch đầy đủ 100% sang tiếng Việt, giữ xưng hô khớp với ngữ cảnh và giữ nguyên từng thẻ <<<Pn>>>:\n\n',
      );
      for (final idx in badIndices) {
        retryPrompt.writeln('<<<P$idx>>> ${raw.paragraphs[idx]}');
      }
      try {
        final retryText = await _callModel(
          config: config,
          systemPrompt: systemPrompt,
          userPrompt: retryPrompt.toString().trim(),
        );
        final retried = _parseBatchResponse(
          retryText,
          expectTitle: false,
          expectedIndices: badIndices,
          fallbackParagraphs: raw.paragraphs,
          fallbackTitle: translatedTitle,
        );
        retried.paragraphs.forEach((idx, text) {
          if (idx >= 0 &&
              idx < outParagraphs.length &&
              text.trim().isNotEmpty) {
            final oldOut = outParagraphs[idx].trim();
            final oldCjk = CjkUtils.stats(oldOut).cjk;
            final newCjk = CjkUtils.stats(text).cjk;
            final oldTooShort = _isSuspiciouslyShort(
              raw.paragraphs[idx],
              oldOut,
            );
            if (oldOut.isEmpty ||
                newCjk < oldCjk ||
                (newCjk == oldCjk &&
                    (oldTooShort || text.trim().length >= oldOut.length))) {
              outParagraphs[idx] = text;
            }
          }
        });
      } catch (_) {
        // Bỏ qua lỗi mạng/API ở lượt vá phụ, kiểm tra ngưỡng chất lượng bên dưới.
      }
    }

    // Kiểm tra hậu kỳ tiêu đề nếu vẫn còn sót chữ Hán.
    if (CjkUtils.stats(raw.title).cjk > 0 &&
        CjkUtils.stats(translatedTitle).cjk > 0) {
      try {
        final titleReply = await _callModel(
          config: config,
          systemPrompt: systemPrompt,
          userPrompt:
              'Hãy dịch đầy đủ tiêu đề chương sau sang tiếng Việt, không để sót chữ Hán:\n<<<TITLE>>> ${raw.title}',
          timeout: const Duration(seconds: 35),
        );
        final parsedTitle = _parseBatchResponse(
          titleReply,
          expectTitle: true,
          expectedIndices: const [],
          fallbackParagraphs: const [],
          fallbackTitle: translatedTitle,
        );
        if (parsedTitle.title != null &&
            parsedTitle.title!.trim().isNotEmpty &&
            CjkUtils.stats(parsedTitle.title!).cjk <
                CjkUtils.stats(translatedTitle).cjk) {
          translatedTitle = parsedTitle.title!.trim();
        }
      } catch (_) {}
    }

    var chineseParaCount = 0;
    for (final p in raw.paragraphs) {
      if (CjkUtils.stats(p).cjk > 0) chineseParaCount++;
    }
    final remainingBad = _findBadParagraphIndices(
      raw.paragraphs,
      outParagraphs,
    );
    if (chineseParaCount >= 4 && remainingBad.length * 2 > chineseParaCount) {
      throw const TranslationException(
        'AI trả về bản dịch thiếu nhiều đoạn, hãy thử dịch lại.',
      );
    }

    return ChapterContent(
      url: raw.url,
      title: translatedTitle,
      paragraphs: [
        for (var i = 0; i < outParagraphs.length; i++)
          outParagraphs[i].isEmpty ? raw.paragraphs[i] : outParagraphs[i],
      ],
      nextUrl: raw.nextUrl,
      prevUrl: raw.prevUrl,
    );
  }

  static bool _isSuspiciouslyShort(String rawPara, String outPara) {
    final srcCjk = CjkUtils.stats(rawPara).cjk;
    // Tiếng Việt thường dài hơn số chữ Hán (khoảng 3–5 ký tự/chữ Hán).
    // Chỉ gắn cờ khi đoạn nguồn dài (>= 35 chữ Hán) mà bản dịch bị rút gọn quá mức (< 12 ký tự).
    return srcCjk >= 35 && outPara.length < 12;
  }

  static List<int> _findBadParagraphIndices(
    List<String> rawParagraphs,
    List<String> outParagraphs,
  ) {
    final bad = <int>[];
    for (var i = 0; i < rawParagraphs.length; i++) {
      if (CjkUtils.stats(rawParagraphs[i]).cjk == 0) continue;
      final out = outParagraphs[i].trim();
      if (out.isEmpty ||
          CjkUtils.stats(out).cjk >= 2 ||
          _isSuspiciouslyShort(rawParagraphs[i], out)) {
        bad.add(i);
      }
    }
    return bad;
  }

  static String _buildRetryNeighborContext(
    List<String> rawParagraphs,
    List<String> outParagraphs,
    List<int> badIndices,
  ) {
    final badSet = badIndices.toSet();
    final picked = <int>{};
    final lines = <String>[];
    var totalLen = 0;
    for (final idx in badIndices) {
      for (final neighbor in [idx - 1, idx + 1]) {
        if (neighbor < 0 ||
            neighbor >= outParagraphs.length ||
            badSet.contains(neighbor) ||
            !picked.add(neighbor)) {
          continue;
        }
        final tr = outParagraphs[neighbor].trim();
        if (tr.isEmpty || CjkUtils.stats(tr).cjk >= 2) continue;
        final item = 'P$neighbor: $tr';
        if (totalLen + item.length > 700 && lines.isNotEmpty) {
          return lines.join('\n');
        }
        lines.add(item);
        totalLen += item.length;
        if (lines.length >= 4) return lines.join('\n');
      }
    }
    return lines.join('\n');
  }

  static String _normalizeContextSnippet(String? raw) {
    if (raw == null) return '';
    final t = raw.trim();
    if (t.isEmpty) return '';
    return t.length > 900 ? t.substring(t.length - 900) : t;
  }

  static String _buildPrevBatchContext(
    List<String> rawParagraphs,
    List<String> outParagraphs,
    List<int> prevIndices,
  ) {
    final lines = <String>[];
    var totalLen = 0;
    for (var i = prevIndices.length - 1; i >= 0 && lines.length < 4; i--) {
      final idx = prevIndices[i];
      if (idx < 0 || idx >= outParagraphs.length) continue;
      final translated = outParagraphs[idx].trim();
      final source = rawParagraphs[idx].trim();
      if (translated.isEmpty || CjkUtils.stats(translated).cjk >= 2) continue;
      final item = 'Gốc: $source\nDịch: $translated';
      if (totalLen + item.length > 900 && lines.isNotEmpty) break;
      lines.add(item);
      totalLen += item.length;
    }
    return lines.reversed.join('\n');
  }

  /// Kiểm tra kết nối & API key bằng một câu kiếm hiệp ngắn.
  Future<String> testConnection(AiConfig config) async {
    if (!config.hasKey) {
      throw const TranslationException('Chưa nhập API Key.');
    }
    return _callModel(
      config: config,
      systemPrompt: 'Dịch câu sau sang tiếng Việt theo văn phong tiên hiệp, chỉ trả về 1 câu kết quả:',
      userPrompt: '道友请留步，前方乃青云宗禁地。',
      timeout: const Duration(seconds: 25),
    );
  }

  /// Yêu cầu AI trích xuất tên nhân vật, tông môn, địa danh, thuật ngữ đặc thù
  /// từ một chương để thêm vào Glossary của truyện.
  Future<List<GlossaryEntry>> extractGlossary(
    ChapterContent raw, {
    required AiConfig config,
    String? storyUrl,
  }) async {
    if (!config.hasKey) {
      throw const TranslationException('Chưa nhập API Key cho AI dịch.');
    }
    final sample = StringBuffer()..writeln(raw.title);
    for (final p in raw.paragraphs) {
      if (sample.length + p.length > 3500) break;
      sample.writeln(p);
    }

    const sys =
        'Trích xuất tối đa 30 tên riêng quan trọng nhất (tên nhân vật, tông môn, '
        'địa danh, pháp bảo, cảnh giới/công pháp đặc thù) trong đoạn truyện tiếng Trung sau. '
        'Trả về DUY NHẤT một mảng JSON hợp lệ dạng [{"source":"chữ Hán","target":"âm Hán-Việt viết hoa đúng quy tắc"}], '
        'không giải thích, không bọc markdown nếu không cần.';

    final text = await _callModel(
      config: config,
      systemPrompt: sys,
      userPrompt: sample.toString(),
      timeout: const Duration(seconds: 45),
    );
    return parseExtractedGlossaryJson(text, storyUrl: storyUrl);
  }

  static List<GlossaryEntry> parseExtractedGlossaryJson(
    String raw, {
    String? storyUrl,
  }) {
    var s = raw.trim();
    final start = s.indexOf('[');
    final end = s.lastIndexOf(']');
    if (start < 0 || end <= start) {
      throw const TranslationException('AI không trả về đúng định dạng JSON.');
    }
    s = s.substring(start, end + 1);
    final decoded = jsonDecode(s);
    if (decoded is! List) return const [];
    final out = <GlossaryEntry>[];
    final seen = <String>{};
    for (final item in decoded) {
      if (item is! Map) continue;
      final src = (item['source'] ?? '').toString().trim();
      final dst = (item['target'] ?? '').toString().trim();
      if (src.isEmpty || dst.isEmpty || !seen.add(src)) continue;
      out.add(GlossaryEntry(source: src, target: dst, storyUrl: storyUrl));
    }
    return out;
  }

  static List<GlossaryEntry> _filterGlossary(
    ChapterContent raw,
    List<GlossaryEntry> glossary,
  ) {
    if (glossary.isEmpty) return const [];
    final fullText = '${raw.title}\n${raw.paragraphs.join('\n')}';
    final bySource = <String, GlossaryEntry>{};
    // Mục riêng của truyện thường đứng trước hoặc ghi đè mục chung.
    for (final g in glossary) {
      if (g.source.isEmpty || g.target.isEmpty) continue;
      if (!fullText.contains(g.source)) continue;
      final prev = bySource[g.source];
      if (prev == null || (prev.isGlobal && !g.isGlobal)) {
        bySource[g.source] = g;
      }
    }
    final sorted = bySource.values.toList()
      ..sort((a, b) {
        // Ưu tiên mục riêng của truyện trước, sau đó cụm dài hơn để tránh bị cắt nhầm.
        if (a.isGlobal != b.isGlobal) return a.isGlobal ? 1 : -1;
        return b.source.runes.length.compareTo(a.source.runes.length);
      });
    return sorted.take(120).toList();
  }

  static String _buildGlossaryPrompt(List<GlossaryEntry> entries) {
    if (entries.isEmpty) return '';
    final buf = StringBuffer(
      'BẢNG THUẬT NGỮ / TÊN RIÊNG BẮT BUỘC DÙNG ĐÚNG NHƯ SAU:\n',
    );
    for (final e in entries) {
      buf.writeln('- ${e.source} -> ${e.target}');
    }
    return buf.toString().trimRight();
  }

  static List<_Batch> _buildBatches(ChapterContent raw) {
    if (raw.paragraphs.isEmpty) {
      return [const _Batch(includeTitle: true, indices: [])];
    }
    final out = <_Batch>[];
    var cur = <int>[];
    var chars = 0;
    var first = true;
    for (var i = 0; i < raw.paragraphs.length; i++) {
      final pLen = raw.paragraphs[i].length;
      if (cur.isNotEmpty && chars + pLen > _maxBatchChars) {
        out.add(_Batch(includeTitle: first, indices: cur));
        first = false;
        cur = <int>[];
        chars = 0;
      }
      cur.add(i);
      chars += pLen;
    }
    if (cur.isNotEmpty) {
      out.add(_Batch(includeTitle: first, indices: cur));
    }
    return out;
  }

  static final _markerRe = RegExp(
    r'<<<\s*(TITLE|P\s*(\d+))\s*>>>\s*',
    caseSensitive: false,
  );
  static final _contextBlockRe = RegExp(
    r'<<<\s*CONTEXT_ONLY_DO_NOT_TRANSLATE\s*>>>[\s\S]*?<<<\s*END_CONTEXT\s*>>>',
    caseSensitive: false,
  );
  static final _codeFenceWrapRe = RegExp(
    r'^```[a-zA-Z0-9_-]*\r?\n([\s\S]*?)\r?\n```$',
  );

  static String _stripWrapperNoise(String response) {
    var cleaned = response
        .replaceAll(_contextBlockRe, '')
        .replaceAll(
          RegExp(
            r'<<<\s*(CONTEXT_ONLY_DO_NOT_TRANSLATE|END_CONTEXT)\s*>>>',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    final fence = _codeFenceWrapRe.firstMatch(cleaned);
    if (fence != null) {
      cleaned = fence.group(1)!.trim();
    }
    return cleaned;
  }

  static ({String? title, Map<int, String> paragraphs}) _parseBatchResponse(
    String response, {
    required bool expectTitle,
    required List<int> expectedIndices,
    required List<String> fallbackParagraphs,
    required String fallbackTitle,
  }) {
    final cleanResponse = _stripWrapperNoise(response);
    final matches = _markerRe.allMatches(cleanResponse).toList();
    if (matches.isEmpty) {
      // Fallback khi AI bỏ qua marker: tách theo dòng không rỗng.
      final lines = cleanResponse
          .split(RegExp(r'\r?\n+'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      String? title;
      var start = 0;
      if (expectTitle && lines.isNotEmpty) {
        title = lines.first;
        start = 1;
      }
      final map = <int, String>{};
      final bodyLines = lines.sublist(start);
      for (var k = 0; k < expectedIndices.length; k++) {
        final idx = expectedIndices[k];
        if (k < bodyLines.length) {
          map[idx] = bodyLines[k];
        } else {
          map[idx] = fallbackParagraphs[idx];
        }
      }
      if (bodyLines.length > expectedIndices.length &&
          expectedIndices.isNotEmpty) {
        final lastIdx = expectedIndices.last;
        map[lastIdx] =
            '${map[lastIdx]} ${bodyLines.sublist(expectedIndices.length).join(' ')}'
                .trim();
      }
      return (
        title: title ?? (expectTitle ? fallbackTitle : null),
        paragraphs: map,
      );
    }

    String? title;
    final map = <int, String>{};
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final end = (i + 1 < matches.length)
          ? matches[i + 1].start
          : cleanResponse.length;
      final body = cleanResponse.substring(m.end, end).trim();
      final tag = m.group(1)!.toUpperCase();
      if (tag == 'TITLE') {
        if (body.isNotEmpty) title = body;
      } else {
        final idx = int.tryParse(m.group(2) ?? '');
        if (idx != null && body.isNotEmpty) {
          map[idx] = body;
        }
      }
    }
    return (title: title, paragraphs: map);
  }

  Future<String> _callModel({
    required AiConfig config,
    required String systemPrompt,
    required String userPrompt,
    Duration timeout = const Duration(seconds: 75),
  }) async {
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      if (config.provider == AiProvider.gemini) {
        return await _callGemini(
          httpClient,
          config,
          systemPrompt,
          userPrompt,
          timeout,
        );
      }
      return await _callOpenAiCompatible(
        httpClient,
        config,
        systemPrompt,
        userPrompt,
        timeout,
      );
    } on TranslationException {
      rethrow;
    } on TimeoutException {
      throw const TranslationException(
        'AI phản hồi quá chậm (hết thời gian chờ).',
      );
    } catch (e) {
      throw TranslationException(
        'Lỗi gọi AI: ${_sanitizeError(e, config.apiKey)}',
      );
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  Future<String> _callGemini(
    http.Client httpClient,
    AiConfig config,
    String systemPrompt,
    String userPrompt,
    Duration timeout,
  ) async {
    final model = config.model.trim().isEmpty
        ? AiConfig.defaultModel(AiProvider.gemini)
        : config.model.trim();
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(model)}:generateContent',
    );
    final payload = {
      'system_instruction': {
        'parts': [
          {'text': systemPrompt},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': userPrompt},
          ],
        },
      ],
      'generationConfig': {'temperature': 0.3},
      'safetySettings': const [
        {'category': 'HARM_CATEGORY_HARASSMENT', 'threshold': 'BLOCK_NONE'},
        {'category': 'HARM_CATEGORY_HATE_SPEECH', 'threshold': 'BLOCK_NONE'},
        {
          'category': 'HARM_CATEGORY_SEXUALLY_EXPLICIT',
          'threshold': 'BLOCK_NONE',
        },
        {
          'category': 'HARM_CATEGORY_DANGEROUS_CONTENT',
          'threshold': 'BLOCK_NONE',
        },
      ],
    };
    final res = await httpClient
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': config.apiKey.trim(),
          },
          body: jsonEncode(payload),
        )
        .timeout(timeout);
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode != 200) {
      throw TranslationException(_httpErrorMessage(res.statusCode, body));
    }
    final data = jsonDecode(body) as Map<String, dynamic>;
    final candidates = data['candidates'] as List? ?? const [];
    if (candidates.isEmpty) {
      final fb = data['promptFeedback'];
      throw TranslationException(
        fb == null
            ? 'AI không trả về nội dung.'
            : 'Nội dung bị bộ lọc AI chặn.',
      );
    }
    final first = Map<String, dynamic>.from(candidates.first as Map);
    final parts = ((first['content'] as Map?)?['parts'] as List?) ?? const [];
    final text = [
      for (final p in parts.whereType<Map>())
        if (p['text'] is String) p['text'] as String,
    ].join();
    if (text.trim().isEmpty) {
      throw const TranslationException('AI trả về nội dung rỗng.');
    }
    return text.trim();
  }

  Future<String> _callOpenAiCompatible(
    http.Client httpClient,
    AiConfig config,
    String systemPrompt,
    String userPrompt,
    Duration timeout,
  ) async {
    var base = config.baseUrl.trim();
    if (base.isEmpty) base = AiConfig.defaultBaseUrl(config.provider);
    base = base.replaceFirst(RegExp(r'/+$'), '');
    final endpoint = base.endsWith('/chat/completions')
        ? base
        : '$base/chat/completions';
    final model = config.model.trim().isEmpty
        ? AiConfig.defaultModel(config.provider)
        : config.model.trim();
    final res = await httpClient
        .post(
          Uri.parse(endpoint),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${config.apiKey.trim()}',
          },
          body: jsonEncode({
            'model': model,
            'temperature': 0.3,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {'role': 'user', 'content': userPrompt},
            ],
          }),
        )
        .timeout(timeout);
    final body = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode != 200) {
      throw TranslationException(_httpErrorMessage(res.statusCode, body));
    }
    final data = jsonDecode(body) as Map<String, dynamic>;
    final choices = data['choices'] as List? ?? const [];
    if (choices.isEmpty) {
      throw const TranslationException('AI không trả về nội dung.');
    }
    final msg = Map<String, dynamic>.from(
      (choices.first as Map)['message'] as Map? ?? const {},
    );
    final text = (msg['content'] as String? ?? '').trim();
    if (text.isEmpty) {
      throw const TranslationException('AI trả về nội dung rỗng.');
    }
    return text;
  }

  static String _httpErrorMessage(int code, String body) {
    if (code == 401 || code == 403) {
      return 'API Key không hợp lệ hoặc bị từ chối (HTTP $code).';
    }
    if (code == 429) {
      return 'Quá giới hạn lượt gọi / hết hạn mức API (HTTP 429).';
    }
    String? detail;
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final err = j['error'];
        if (err is Map && err['message'] is String) {
          detail = err['message'] as String;
        } else if (j['message'] is String) {
          detail = j['message'] as String;
        }
      }
    } catch (_) {}
    if (detail != null && detail.isNotEmpty) {
      return 'Lỗi API (HTTP $code): $detail';
    }
    return 'Lỗi API (HTTP $code).';
  }

  static String _sanitizeError(Object e, String apiKey) {
    var msg = e.toString();
    final key = apiKey.trim();
    if (key.isNotEmpty) {
      msg = msg.replaceAll(key, '***');
    }
    return msg;
  }
}

class _Batch {
  final bool includeTitle;
  final List<int> indices;
  const _Batch({required this.includeTitle, required this.indices});
}
