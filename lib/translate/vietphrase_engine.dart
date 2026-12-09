import '../core/models.dart';
import 'cjk_utils.dart';
import 'dict_manager.dart';
import 'glossary.dart';

/// Bộ máy Convert Offline (VietPhrase + Hán-Việt + Glossary + đảo ngữ `的` cơ bản).
/// Chạy đồng bộ cực nhanh (~10–20ms/chương), giữ nguyên số lượng đoạn 1-1.
class VietPhraseEngine {
  final DictManager dict;

  VietPhraseEngine(this.dict);

  static const _fallbackMaxNameLen = 24;

  /// Dịch một chuỗi tiếng Trung sang văn bản Convert tiếng Việt.
  String convertText(
    String input, {
    Map<String, String> storyNames = const {},
    Map<String, String> globalNames = const {},
    bool invertDe = true,
    bool capitalize = true,
    bool normalizeHeading = false,
  }) {
    if (input.isEmpty) return input;
    var text = input;
    if (normalizeHeading) {
      text = CjkUtils.normalizeChapterHeading(text);
    }
    // Nếu không còn ký tự Hán nào sau chuẩn hoá heading thì chỉ dọn dấu câu.
    if (CjkUtils.stats(text).cjk == 0) {
      return capitalize
          ? CjkUtils.normalizePunctuation(
              text,
              capitalizeAfterColon: normalizeHeading,
            )
          : text.trim();
    }

    final maxStoryLen = _maxRuneLen(storyNames);
    final maxGlobalLen = _maxRuneLen(globalNames);
    final runes = text.runes.toList(growable: false);
    final tokens = <String>[];

    var i = 0;
    while (i < runes.length) {
      final r = runes[i];
      if (!CjkUtils.isCjkRune(r)) {
        final start = i;
        while (i < runes.length && !CjkUtils.isCjkRune(runes[i])) {
          i++;
        }
        tokens.add(String.fromCharCodes(runes, start, i));
        continue;
      }

      // 1. Khớp cụm dài nhất theo thứ tự ưu tiên:
      //    Names truyện -> Names chung -> VietPhrase đầy đủ -> Tiên hiệp core -> Phiên âm 1 chữ.
      final firstUnit = String.fromCharCode(r).codeUnitAt(0);
      final vpMax = dict.vietPhrase.maxRuneLenForFirstUnit(firstUnit);
      final coreMax = dict.core.maxRuneLenForFirstUnit(firstUnit);
      final maxLen = [
        maxStoryLen,
        maxGlobalLen,
        vpMax,
        coreMax,
        1,
      ].reduce((a, b) => a > b ? a : b).clamp(1, runes.length - i);

      String? matchedVal;
      var matchedLen = 1;
      for (var len = maxLen; len >= 2; len--) {
        final sub = String.fromCharCodes(runes, i, i + len);
        final hit =
            (len <= maxStoryLen ? storyNames[sub] : null) ??
            (len <= maxGlobalLen ? globalNames[sub] : null) ??
            (len <= vpMax ? dict.vietPhrase.lookup(sub) : null) ??
            (len <= coreMax ? dict.core.lookup(sub) : null);
        if (hit != null) {
          matchedVal = hit;
          matchedLen = len;
          break;
        }
      }

      if (matchedVal == null) {
        final single = String.fromCharCode(r);
        matchedVal =
            storyNames[single] ??
            globalNames[single] ??
            dict.vietPhrase.lookup(single) ??
            dict.core.lookup(single) ??
            dict.phienAm[single] ??
            single;
        matchedLen = 1;
      }

      if (invertDe && matchedLen == 1 && runes[i] == 0x7684 /* 的 */ ) {
        tokens.add(_deMarker);
      } else {
        tokens.add(matchedVal);
      }
      i += matchedLen;
    }

    var joined = _joinTokens(tokens, invertDe: invertDe);
    if (capitalize) {
      joined = CjkUtils.normalizePunctuation(
        joined,
        capitalizeAfterColon: normalizeHeading,
      );
    }
    return joined;
  }

  static const _deMarker = '\u0000DE\u0000';

  /// Ghép token thành câu, xử lý đảo ngữ đơn giản `A 的 B` → `B của A` khi A, B
  /// là cụm ngắn không chứa dấu câu.
  static String _joinTokens(List<String> tokens, {required bool invertDe}) {
    final work = List<String>.of(tokens);
    if (invertDe) {
      for (var i = 0; i < work.length; i++) {
        if (work[i] != _deMarker) continue;
        final left = _findPhraseRangeLeft(work, i);
        final right = _findPhraseRangeRight(work, i);
        if (left != null && right != null) {
          final a = _renderRange(work, left.$1, left.$2);
          final b = _renderRange(work, right.$1, right.$2);
          final replacement = '$b của $a';
          work.replaceRange(left.$1, right.$2 + 1, [replacement]);
          i = left.$1;
        } else {
          work[i] = 'của';
        }
      }
    }

    final out = StringBuffer();
    for (final tok in work) {
      final t = tok == _deMarker ? 'của' : tok;
      if (t.isEmpty) continue;
      if (out.isEmpty) {
        out.write(t);
        continue;
      }
      final prev = out.toString();
      final lastCh = prev.codeUnitAt(prev.length - 1);
      final firstCh = t.codeUnitAt(0);
      final needSpace = !_isPunctOrSpace(lastCh) && !_isPunctOrSpace(firstCh);
      if (needSpace) out.write(' ');
      out.write(t);
    }
    return out.toString();
  }

  static (int, int)? _findPhraseRangeLeft(List<String> work, int deIdx) {
    if (deIdx <= 0) return null;
    var end = deIdx - 1;
    while (end >= 0 && work[end].trim().isEmpty) {
      end--;
    }
    if (end < 0 || _hasBoundary(work[end])) return null;
    return (end, end);
  }

  static (int, int)? _findPhraseRangeRight(List<String> work, int deIdx) {
    if (deIdx + 1 >= work.length) return null;
    var start = deIdx + 1;
    while (start < work.length && work[start].trim().isEmpty) {
      start++;
    }
    if (start >= work.length || _hasBoundary(work[start])) return null;
    return (start, start);
  }

  static bool _hasBoundary(String tok) {
    if (tok == _deMarker) return true;
    return RegExp(r'[。，、！？：；、“”‘’（）【】《》.,!?;:\n\r"]').hasMatch(tok);
  }

  static String _renderRange(List<String> work, int start, int end) {
    final parts = <String>[];
    for (var i = start; i <= end; i++) {
      final t = work[i].trim();
      if (t.isNotEmpty) parts.add(t);
    }
    return parts.join(' ');
  }

  static bool _isPunctOrSpace(int cu) =>
      cu == 0x20 ||
      cu == 0x0A ||
      cu == 0x0D ||
      cu == 0x2C ||
      cu == 0x2E ||
      cu == 0x21 ||
      cu == 0x3F ||
      cu == 0x3A ||
      cu == 0x3B;

  static int _maxRuneLen(Map<String, String> names) {
    var max = 0;
    for (final k in names.keys) {
      final l = k.runes.length;
      if (l > max) max = l;
    }
    return max.clamp(0, _fallbackMaxNameLen);
  }

  /// Convert cả chương giữ nguyên 1-1 số lượng đoạn và link điều hướng.
  ChapterContent convertChapter(
    ChapterContent raw, {
    List<GlossaryEntry> glossary = const [],
    bool invertDe = true,
  }) {
    final storyNames = <String, String>{};
    final globalNames = <String, String>{};
    for (final g in glossary) {
      if (g.isGlobal) {
        globalNames[g.source] = g.target;
      } else {
        storyNames[g.source] = g.target;
      }
    }

    return ChapterContent(
      url: raw.url,
      title: convertText(
        raw.title,
        storyNames: storyNames,
        globalNames: globalNames,
        invertDe: invertDe,
        normalizeHeading: true,
      ),
      paragraphs: [
        for (final p in raw.paragraphs)
          convertText(
            p,
            storyNames: storyNames,
            globalNames: globalNames,
            invertDe: invertDe,
          ),
      ],
      nextUrl: raw.nextUrl,
      prevUrl: raw.prevUrl,
    );
  }

  /// Giải nghĩa Hán-Việt từng chữ (dùng cho popup tra nhanh khi bôi đen chữ Trung).
  String hanVietBreakdown(String chineseText) {
    final parts = <String>[];
    for (final r in chineseText.runes) {
      if (!CjkUtils.isCjkRune(r)) continue;
      final ch = String.fromCharCode(r);
      final hv = dict.phienAm[ch] ?? '?';
      parts.add('$ch ($hv)');
    }
    return parts.join(' · ');
  }
}
