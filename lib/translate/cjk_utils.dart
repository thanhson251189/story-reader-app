import '../core/models.dart';

/// Tiện ích nhận diện chữ Hán, chuẩn hoá số chương và dấu câu Trung → Việt.
class CjkUtils {
  static bool isCjkRune(int r) =>
      (r >= 0x4E00 && r <= 0x9FFF) ||
      (r >= 0x3400 && r <= 0x4DBF) ||
      (r >= 0xF900 && r <= 0xFAFF) ||
      (r >= 0x20000 && r <= 0x2A6DF);

  /// Đếm số ký tự Hán và số ký tự không phải khoảng trắng trong [text].
  static ({int cjk, int nonSpace}) stats(String text) {
    var cjk = 0;
    var nonSpace = 0;
    for (final r in text.runes) {
      if (r <= 0x20 || r == 0x3000 || r == 0x00A0) continue;
      nonSpace++;
      if (isCjkRune(r)) cjk++;
    }
    return (cjk: cjk, nonSpace: nonSpace);
  }

  static bool isChineseText(
    String text, {
    int minChars = 20,
    double minRatio = 0.15,
  }) {
    final s = stats(text);
    if (s.cjk < minChars || s.nonSpace == 0) return false;
    return s.cjk / s.nonSpace >= minRatio;
  }

  /// Dùng cho tiêu đề truyện/chương hoặc đoạn bôi đen ngắn.
  static bool isChineseShort(String text) {
    final s = stats(text);
    if (s.cjk < 2 || s.nonSpace == 0) return false;
    return s.cjk / s.nonSpace >= 0.2;
  }

  /// Kiểm tra chương có phải tiếng Trung hay không (tiêu đề + 5 đoạn đầu).
  static bool isChineseChapter(ChapterContent c) {
    if (isChineseShort(c.title)) return true;
    final buf = StringBuffer();
    for (final p in c.paragraphs.take(5)) {
      buf.write(p);
      if (buf.length >= 400) break;
    }
    return isChineseText(buf.toString());
  }

  static const _digits = <String, int>{
    '零': 0,
    '〇': 0,
    '一': 1,
    '壹': 1,
    '二': 2,
    '贰': 2,
    '两': 2,
    '兩': 2,
    '三': 3,
    '叁': 3,
    '四': 4,
    '肆': 4,
    '五': 5,
    '伍': 5,
    '六': 6,
    '陆': 6,
    '七': 7,
    '柒': 7,
    '八': 8,
    '捌': 8,
    '九': 9,
    '玖': 9,
  };

  static const _units = <String, int>{
    '十': 10,
    '拾': 10,
    '百': 100,
    '佰': 100,
    '千': 1000,
    '仟': 1000,
  };

  /// Chuyển số Ả Rập hoặc chữ số Hán (`第一百二十三`, `两千零五`, `123`) thành int.
  static int? parseChineseNumber(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final arabic = int.tryParse(s);
    if (arabic != null) return arabic;

    var total = 0;
    var section = 0;
    var current = 0;
    var seenDigit = false;
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      final d = _digits[ch];
      if (d != null) {
        current = d;
        seenDigit = true;
        continue;
      }
      final u = _units[ch];
      if (u != null) {
        if (current == 0 && !seenDigit && u == 10) current = 1;
        section += current * u;
        current = 0;
        seenDigit = false;
        continue;
      }
      if (ch == '万' || ch == '萬') {
        section = (section + current) * 10000;
        total += section;
        section = 0;
        current = 0;
        seenDigit = false;
        continue;
      }
      if (ch == '亿' || ch == '億') {
        section = (section + current) * 100000000;
        total += section;
        section = 0;
        current = 0;
        seenDigit = false;
        continue;
      }
      return null;
    }
    return total + section + current;
  }

  static final _chapterHeadingRe = RegExp(
    r'^\s*第\s*([0-9零〇一壹二贰两兩三叁四肆五伍六陆七柒八捌九玖十拾百佰千仟万萬亿億]+)\s*([章回节節卷集部篇])\s*[:：\-–—.\s]*',
  );

  /// Chuẩn hoá phần đầu tiêu đề chương tiếng Trung (`第123章 ...` → `Chương 123: ...`).
  static String normalizeChapterHeading(String title) {
    final m = _chapterHeadingRe.firstMatch(title);
    if (m == null) return title;
    final n = parseChineseNumber(m[1]!);
    if (n == null) return title;
    final label = switch (m[2]) {
      '回' => 'Hồi',
      '卷' || '部' => 'Quyển',
      '节' || '節' => 'Tiết',
      '篇' => 'Thiên',
      _ => 'Chương',
    };
    final rest = title.substring(m.end).trim();
    return rest.isEmpty ? '$label $n' : '$label $n: $rest';
  }

  static final _multiSpace = RegExp(r'[ \t]{2,}');
  static final _spaceBeforePunct = RegExp(r'\s+([,.;:!?…\)\]”])');
  static final _spaceAfterPunct = RegExp(
    r'([,.;:!?])(?=[^\s"”’\)\],.;:!?…0-9])',
  );
  static final _quoteOpenSpace = RegExp(r'([“(\[])\s+');
  static final _quoteCloseSpace = RegExp(r'\s+([”\)\]])');

  /// Chuyển dấu câu Trung Quốc sang tiếng Việt, dọn khoảng trắng và viết hoa đầu câu.
  static String normalizePunctuation(
    String input, {
    bool capitalizeAfterColon = false,
  }) {
    if (input.isEmpty) return input;
    var s = input
        .replaceAll('。', '. ')
        .replaceAll('，', ', ')
        .replaceAll('、', ', ')
        .replaceAll('！', '! ')
        .replaceAll('？', '? ')
        .replaceAll('：', ': ')
        .replaceAll('；', '; ')
        .replaceAll('……', '... ')
        .replaceAll('…', '... ')
        .replaceAll('——', ' — ')
        .replaceAll('「', '“')
        .replaceAll('」', '”')
        .replaceAll('『', '“')
        .replaceAll('』', '”')
        .replaceAll('‘', "'")
        .replaceAll('’', "'")
        .replaceAll('（', ' (')
        .replaceAll('）', ') ')
        .replaceAll('【', ' [')
        .replaceAll('】', '] ')
        .replaceAll('《', ' «')
        .replaceAll('》', '» ')
        .replaceAll('\u3000', ' ');
    s = s
        .replaceAll(_multiSpace, ' ')
        .replaceAllMapped(_spaceBeforePunct, (m) => m[1]!)
        .replaceAllMapped(_quoteOpenSpace, (m) => m[1]!)
        .replaceAllMapped(_quoteCloseSpace, (m) => m[1]!)
        .replaceAllMapped(_spaceAfterPunct, (m) => '${m[1]!} ')
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll(_multiSpace, ' ')
        .trim();
    return _capitalizeSentences(s, capitalizeAfterColon: capitalizeAfterColon);
  }

  static String _capitalizeSentences(
    String s, {
    bool capitalizeAfterColon = false,
  }) {
    if (s.isEmpty) return s;
    final out = StringBuffer();
    var capNext = true;
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      if (capNext && _isLetter(ch)) {
        out.write(ch.toUpperCase());
        capNext = false;
        continue;
      }
      out.write(ch);
      if (ch == '.' ||
          ch == '!' ||
          ch == '?' ||
          ch == '\n' ||
          (capitalizeAfterColon && ch == ':')) {
        capNext = true;
      } else if (ch != ' ' &&
          ch != '"' &&
          ch != "'" &&
          ch != '(' &&
          ch != '[') {
        capNext = false;
      }
    }
    return out.toString();
  }

  static bool _isLetter(String ch) => ch.toUpperCase() != ch.toLowerCase();
}
