import '../core/models.dart';
import 'cjk_utils.dart';
import 'dict_manager.dart';
import 'glossary.dart';

/// Bộ máy Convert Offline chuẩn QuickTranslator:
/// Names -> Luật Nhân -> Đại từ (Pronouns) -> VietPhrase -> Core -> Hán-Việt
/// + lọc hư từ thừa (`了`, `着`, `地`, `得`) + đảo ngữ `的` cơ bản.
class VietPhraseEngine {
  final DictManager dict;

  VietPhraseEngine(this.dict);

  static const _fallbackMaxNameLen = 24;

  // Các trợ từ cấu trúc/thì thường gây đọc ngang hoặc dư âm ("liễu", "trứ") khi
  // rơi xuống Phiên Âm đơn lẻ (tương đương IgnoredChinesePhrases trong QT).
  static const _ignoredParticleRunes = <int>{
    0x4E86, // 了
    0x7740, // 着
    0x5730, // 地 (trợ từ trạng ngữ khi không ghép thành cụm)
    0x5F97, // 得 (trợ từ bổ ngữ khi đứng đơn)
  };

  /// Dịch một chuỗi tiếng Trung sang văn bản Convert tiếng Việt.
  String convertText(
    String input, {
    Map<String, String> storyNames = const {},
    Map<String, String> globalNames = const {},
    bool invertDe = true,
    bool useLuatNhan = true,
    bool filterParticles = true,
    bool capitalize = true,
    bool normalizeHeading = false,
  }) {
    if (input.isEmpty) return input;
    var text = input;
    if (normalizeHeading) {
      text = CjkUtils.normalizeChapterHeading(text);
    }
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

    ({String val, int len})? matchUserName(int pos) {
      final avail = runes.length - pos;
      final maxLen = (maxStoryLen > maxGlobalLen ? maxStoryLen : maxGlobalLen)
          .clamp(0, avail);
      for (var len = maxLen; len >= 1; len--) {
        final sub = String.fromCharCodes(runes, pos, pos + len);
        final hit =
            (len <= maxStoryLen ? storyNames[sub] : null) ??
            (len <= maxGlobalLen ? globalNames[sub] : null);
        if (hit != null) return (val: hit, len: len);
      }
      return null;
    }

    ({String val, int len})? matchCommunityEntity(int pos) {
      final avail = runes.length - pos;
      final firstUnit = String.fromCharCode(runes[pos]).codeUnitAt(0);
      final cnMax = dict.communityNames.maxRuneLenForFirstUnit(firstUnit);
      final pnMax = dict.pronouns.maxRuneLenForFirstUnit(firstUnit);
      final maxLen = (cnMax > pnMax ? cnMax : pnMax).clamp(0, avail);
      for (var len = maxLen; len >= 1; len--) {
        final sub = String.fromCharCodes(runes, pos, pos + len);
        final hit =
            (len <= cnMax ? dict.communityNames.lookup(sub) : null) ??
            (len <= pnMax ? dict.pronouns.lookup(sub) : null);
        if (hit != null) return (val: hit, len: len);
      }
      return null;
    }

    ({String val, int len})? matchAnyEntity(int pos) {
      final u = matchUserName(pos);
      final c = matchCommunityEntity(pos);
      if (u != null && (c == null || u.len >= c.len)) return u;
      return c ?? u;
    }

    ({String val, int len})? matchPhrase(int pos) {
      final avail = runes.length - pos;
      final firstUnit = String.fromCharCode(runes[pos]).codeUnitAt(0);
      final vpMax = dict.vietPhrase.maxRuneLenForFirstUnit(firstUnit);
      final coreMax = dict.core.maxRuneLenForFirstUnit(firstUnit);
      final maxLen = (vpMax > coreMax ? vpMax : coreMax).clamp(0, avail);
      for (var len = maxLen; len >= 2; len--) {
        final sub = String.fromCharCodes(runes, pos, pos + len);
        final hit =
            (len <= vpMax ? dict.vietPhrase.lookup(sub) : null) ??
            (len <= coreMax ? dict.core.lookup(sub) : null);
        if (hit != null) return (val: hit, len: len);
      }
      return null;
    }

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

      // 1. Luật Nhân có neo đầu (prefix{0}suffix).
      if (useLuatNhan && dict.luatNhan.ruleCount > 0) {
        final lnHit = dict.luatNhan.matchAnchoredAt(
          runes,
          i,
          (start) => matchAnyEntity(start)?.len ?? 0,
        );
        if (lnHit != null) {
          final argRaw = String.fromCharCodes(
            runes,
            lnHit.argStart,
            lnHit.argEnd,
          );
          final argOut = convertText(
            argRaw,
            storyNames: storyNames,
            globalNames: globalNames,
            invertDe: invertDe,
            useLuatNhan: false,
            filterParticles: filterParticles,
            capitalize: false,
          );
          tokens.add(lnHit.rule.render(argOut));
          i += lnHit.totalConsumed;
          continue;
        }
      }

      // 2. Tên riêng do người dùng dạy (ưu tiên tuyệt đối).
      final userHit = matchUserName(i);
      if (userHit != null) {
        if (useLuatNhan && dict.luatNhan.ruleCount > 0) {
          final sufHit = dict.luatNhan.matchSuffixAfterEntity(
            runes,
            i + userHit.len,
          );
          if (sufHit != null) {
            tokens.add(sufHit.rule.render(userHit.val));
            i += userHit.len + sufHit.totalConsumed;
            continue;
          }
        }
        tokens.add(userHit.val);
        i += userHit.len;
        continue;
      }

      // 3. So chiều dài giữa (Names cộng đồng / Đại từ) và (VietPhrase / Core).
      final entHit = matchCommunityEntity(i);
      final phraseHit = matchPhrase(i);
      if (entHit != null &&
          (phraseHit == null || entHit.len >= phraseHit.len)) {
        if (useLuatNhan && dict.luatNhan.ruleCount > 0) {
          final sufHit = dict.luatNhan.matchSuffixAfterEntity(
            runes,
            i + entHit.len,
          );
          if (sufHit != null) {
            tokens.add(sufHit.rule.render(entHit.val));
            i += entHit.len + sufHit.totalConsumed;
            continue;
          }
        }
        tokens.add(entHit.val);
        i += entHit.len;
        continue;
      }

      if (phraseHit != null) {
        tokens.add(phraseHit.val);
        i += phraseHit.len;
        continue;
      }

      // 4. Rơi về cụm 1 chữ (VietPhrase 1 chữ / Core 1 chữ / Phiên âm + lọc hư từ).
      if (filterParticles && _ignoredParticleRunes.contains(r)) {
        i += 1;
        continue;
      }

      final single = String.fromCharCode(r);
      final singleVal =
          dict.vietPhrase.lookup(single) ?? dict.core.lookup(single);
      if (singleVal != null) {
        if (invertDe && r == 0x7684 /* 的 */ ) {
          tokens.add(_deMarker);
        } else if (singleVal.isNotEmpty) {
          tokens.add(singleVal);
        }
        i += 1;
        continue;
      }

      final hanViet = dict.phienAm[single] ?? single;
      if (invertDe && r == 0x7684 /* 的 */ ) {
        tokens.add(_deMarker);
      } else {
        tokens.add(hanViet);
      }
      i += 1;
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
          // Chữ `的` cuối vế câu không có danh từ theo sau là trợ từ ngữ khí, bỏ đi.
          work[i] = right == null ? '' : 'của';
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
    bool useLuatNhan = true,
    bool filterParticles = true,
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
        useLuatNhan: useLuatNhan,
        filterParticles: filterParticles,
        normalizeHeading: true,
      ),
      paragraphs: [
        for (final p in raw.paragraphs)
          convertText(
            p,
            storyNames: storyNames,
            globalNames: globalNames,
            invertDe: invertDe,
            useLuatNhan: useLuatNhan,
            filterParticles: filterParticles,
          ),
      ],
      nextUrl: raw.nextUrl,
      prevUrl: raw.prevUrl,
    );
  }

  /// Liệt kê các nghĩa thay thế từ nhiều lớp từ điển (Names, Pronouns, VietPhrase,
  /// Core, Phiên Âm) cho một cụm chữ Hán người dùng bôi đen.
  List<String> alternativeMeanings(
    String chinese, {
    Map<String, String> storyNames = const {},
    Map<String, String> globalNames = const {},
  }) {
    final key = chinese.trim();
    if (key.isEmpty) return const [];
    final out = <String>[];
    final seen = <String>{};
    void addAll(Iterable<String> items) {
      for (final s in items) {
        final t = s.trim();
        if (t.isNotEmpty && seen.add(t)) out.add(t);
      }
    }

    if (storyNames[key] != null) addAll([storyNames[key]!]);
    if (globalNames[key] != null) addAll([globalNames[key]!]);
    addAll(dict.communityNames.lookupAll(key));
    addAll(dict.pronouns.lookupAll(key));
    addAll(dict.vietPhrase.lookupAll(key));
    addAll(dict.core.lookupAll(key));
    if (key.runes.length == 1 && dict.phienAm[key] != null) {
      addAll([dict.phienAm[key]!]);
    } else if (CjkUtils.stats(key).cjk > 0) {
      final hv = [
        for (final r in key.runes)
          if (CjkUtils.isCjkRune(r)) dict.phienAm[String.fromCharCode(r)] ?? '',
      ].where((s) => s.isNotEmpty).join(' ');
      if (hv.isNotEmpty) addAll([hv]);
    }
    return out;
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
