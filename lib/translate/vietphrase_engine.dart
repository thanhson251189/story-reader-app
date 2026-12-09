import '../core/models.dart';
import 'cjk_utils.dart';
import 'compact_phrase_dict.dart';
import 'dict_manager.dart';
import 'glossary.dart';

/// Hồ sơ xưng hô và từ vựng Convert Offline theo thể loại truyện.
enum PronounProfile { classic, modern, off }

/// Bộ máy Convert Offline chuẩn QuickTranslator:
/// Names -> Luật Nhân -> Ngữ pháp cấu trúc -> Đại từ (Pronouns) -> VietPhrase -> Core -> Hán-Việt
/// + lọc hư từ thừa (`了`, `着`, `地`, `得`) + đảo ngữ `的` thông minh.
class VietPhraseEngine {
  final DictManager dict;

  VietPhraseEngine(this.dict);

  static const _fallbackMaxNameLen = 24;
  static const _maxGrammarDepth = 2;

  static final CompactPhraseDict _modernPronouns = CompactPhraseDict.fromMap(
    const {
      '我': 'tôi',
      '你': 'bạn',
      '他': 'anh ấy',
      '她': 'cô ấy',
      '它': 'nó',
      '您': 'ngài',
      '咱': 'mình',
      '咱们': 'chúng mình',
      '我们': 'chúng tôi',
      '你们': 'các bạn',
      '他们': 'họ',
      '她们': 'họ',
      '它们': 'chúng',
      '人家': 'người ta',
      '自己': 'bản thân',
      '老师': 'thầy',
      '同学': 'bạn học',
      '同学们': 'các bạn học',
      '爸': 'bố',
      '爸爸': 'bố',
      '老爸': 'bố',
      '妈': 'mẹ',
      '妈妈': 'mẹ',
      '老妈': 'mẹ',
      '老婆': 'vợ',
      '老公': 'chồng',
      '哥': 'anh',
      '哥哥': 'anh trai',
      '姐': 'chị',
      '姐姐': 'chị gái',
      '弟': 'em trai',
      '弟弟': 'em trai',
      '妹': 'em gái',
      '妹妹': 'em gái',
      '兄弟': 'anh em',
      '朋友': 'bạn bè',
      '先生': 'anh',
      '女士': 'chị',
      '小姐': 'cô',
      '老板': 'sếp',
    },
  );

  // Chỉ ưu tiên từ vựng hiện đại (>= 2 chữ) khi bật hồ sơ Đô thị / Hiện đại.
  static final CompactPhraseDict _modernVocab = CompactPhraseDict.fromMap(
    const {
      '手机': 'điện thoại',
      '信息': 'tin nhắn',
      '消息': 'tin nhắn',
      '兼职': 'việc làm thêm',
      '手术费': 'tiền phẫu thuật',
      '面试': 'phỏng vấn',
      '微信': 'WeChat',
      '电脑': 'máy tính',
      '公司': 'công ty',
      '医院': 'bệnh viện',
      '屏幕': 'màn hình',
      '成绩': 'thành tích',
      '收起': 'cất',
      '收回': 'cất lại',
      '紧张': 'lo lắng',
      '事情': 'chuyện',
      '新闻': 'tin tức',
      '上班': 'đi làm',
      '下班': 'tan làm',
      '加班': 'tăng ca',
      '工资': 'tiền lương',
      '房租': 'tiền thuê nhà',
      '外卖': 'đồ ăn giao tận nơi',
      '快递': 'chuyển phát nhanh',
      '视频': 'video',
      '电话': 'điện thoại',
      '短信': 'tin nhắn',
      '网络': 'mạng',
      '软件': 'phần mềm',
      '学校': 'trường học',
      '大学': 'đại học',
      '高考': 'thi đại học',
    },
  );

  static const _deLeftModifiers = <String>{
    'rất',
    'cực',
    'cực kỳ',
    'vô cùng',
    'không',
    'chưa',
    'nhất',
    'càng',
    'đã',
    'đang',
    'từng',
    'vừa',
    'mới',
    'quá',
    'hơi',
    'khá',
    'thật',
  };

  static const _baComplements = <String>[
    '起来',
    '下来',
    '出来',
    '进去',
    '回去',
    '过去',
    '上',
    '下',
    '开',
    '掉',
    '完',
    '住',
    '走',
    '好',
    '坏',
    '碎',
    '断',
    '死',
    '光',
  ];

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
    PronounProfile pronounProfile = PronounProfile.classic,
    bool capitalize = true,
    bool normalizeHeading = false,
  }) => _convertText(
    input,
    storyNames: storyNames,
    globalNames: globalNames,
    invertDe: invertDe,
    useLuatNhan: useLuatNhan,
    filterParticles: filterParticles,
    pronounProfile: pronounProfile,
    capitalize: capitalize,
    normalizeHeading: normalizeHeading,
    grammarDepth: 0,
  );

  String _convertText(
    String input, {
    required Map<String, String> storyNames,
    required Map<String, String> globalNames,
    required bool invertDe,
    required bool useLuatNhan,
    required bool filterParticles,
    required PronounProfile pronounProfile,
    required bool capitalize,
    required bool normalizeHeading,
    required int grammarDepth,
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
      switch (pronounProfile) {
        case PronounProfile.off:
          final maxLen = cnMax.clamp(0, avail);
          for (var len = maxLen; len >= 1; len--) {
            final sub = String.fromCharCodes(runes, pos, pos + len);
            final hit = dict.communityNames.lookup(sub);
            if (hit != null) return (val: hit, len: len);
          }
          return null;
        case PronounProfile.classic:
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
        case PronounProfile.modern:
          final mpMax = _modernPronouns.maxRuneLenForFirstUnit(firstUnit);
          final pnMax = dict.pronouns.maxRuneLenForFirstUnit(firstUnit);
          var maxLen = cnMax > pnMax ? cnMax : pnMax;
          if (mpMax > maxLen) maxLen = mpMax;
          maxLen = maxLen.clamp(0, avail);
          for (var len = maxLen; len >= 1; len--) {
            final sub = String.fromCharCodes(runes, pos, pos + len);
            final hit =
                (len <= mpMax ? _modernPronouns.lookup(sub) : null) ??
                (len <= cnMax ? dict.communityNames.lookup(sub) : null) ??
                (len <= pnMax ? dict.pronouns.lookup(sub) : null);
            if (hit != null) return (val: hit, len: len);
          }
          return null;
      }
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
      final mvMax = pronounProfile == PronounProfile.modern
          ? _modernVocab.maxRuneLenForFirstUnit(firstUnit)
          : 0;
      var maxLen = vpMax > coreMax ? vpMax : coreMax;
      if (mvMax > maxLen) maxLen = mvMax;
      maxLen = maxLen.clamp(0, avail);
      for (var len = maxLen; len >= 2; len--) {
        final sub = String.fromCharCodes(runes, pos, pos + len);
        final hit =
            (len <= mvMax ? _modernVocab.lookup(sub) : null) ??
            (len <= vpMax ? dict.vietPhrase.lookup(sub) : null) ??
            (len <= coreMax ? dict.core.lookup(sub) : null);
        if (hit != null) return (val: hit, len: len);
      }
      return null;
    }

    String subConvert(int start, int end) => _convertText(
      String.fromCharCodes(runes, start, end),
      storyNames: storyNames,
      globalNames: globalNames,
      invertDe: invertDe,
      useLuatNhan: useLuatNhan,
      filterParticles: filterParticles,
      pronounProfile: pronounProfile,
      capitalize: false,
      normalizeHeading: false,
      grammarDepth: grammarDepth + 1,
    );

    ({String val, int len})? matchPairConjunction(int pos) {
      const pairs = <({String k1, String k2, String p1, String p2})>[
        (k1: '一边', k2: '一边', p1: 'vừa ', p2: ' vừa '),
        (k1: '一面', k2: '一面', p1: 'vừa ', p2: ' vừa '),
        (k1: '不仅', k2: '而且', p1: 'không chỉ ', p2: ', mà còn '),
        (k1: '不但', k2: '而且', p1: 'không chỉ ', p2: ', mà còn '),
        (k1: '虽然', k2: '但是', p1: 'tuy ', p2: ', nhưng '),
        (k1: '因为', k2: '所以', p1: 'vì ', p2: ', cho nên '),
      ];
      for (final pair in pairs) {
        final k1Runes = pair.k1.runes.toList(growable: false);
        if (!_matchesRunes(runes, pos, k1Runes)) continue;
        final xStart = pos + k1Runes.length;
        final k2Runes = pair.k2.runes.toList(growable: false);
        final scanMax = (xStart + 14).clamp(xStart, runes.length);
        for (var j = xStart + 1; j <= scanMax - k2Runes.length; j++) {
          final prev = runes[j - 1];
          if (_isSentenceStopRune(prev)) break;
          if (!_matchesRunes(runes, j, k2Runes)) continue;
          var xEnd = j;
          if (xEnd > xStart &&
              (runes[xEnd - 1] == 0xFF0C || runes[xEnd - 1] == 0x002C)) {
            xEnd--;
          }
          final xLen = xEnd - xStart;
          if (xLen < 1 || xLen > 12) continue;
          final yStart = j + k2Runes.length;
          var yEnd = yStart;
          final yLimit = (yStart + 12).clamp(yStart, runes.length);
          while (yEnd < yLimit && !_isClauseStopRune(runes[yEnd])) {
            yEnd++;
          }
          if (yEnd <= yStart) continue;
          if (yEnd < runes.length &&
              !_isClauseStopRune(runes[yEnd]) &&
              CjkUtils.isCjkRune(runes[yEnd])) {
            continue;
          }
          final xOut = subConvert(xStart, xEnd);
          final yOut = subConvert(yStart, yEnd);
          return (val: '${pair.p1}$xOut${pair.p2}$yOut', len: yEnd - pos);
        }
      }
      return null;
    }

    int matchBaObjUnitLen(int pos) {
      if (pos >= runes.length || !CjkUtils.isCjkRune(runes[pos])) return 0;
      final u = matchUserName(pos)?.len ?? 0;
      final c = matchCommunityEntity(pos)?.len ?? 0;
      final p = matchPhrase(pos)?.len ?? 0;
      var best = u > c ? u : c;
      if (p > best) best = p;
      return best > 0 ? best : 1;
    }

    ({String val, int len})? matchBaSentence(int pos) {
      if (runes[pos] != 0x628A /* 把 */ ) return null;
      // Không phá cụm ghép bắt đầu bằng `把` như `把握`, `把手`, `把关`.
      if (matchPhrase(pos) != null) return null;
      final oStart = pos + 1;
      if (oStart >= runes.length || !CjkUtils.isCjkRune(runes[oStart])) {
        return null;
      }
      final u1 = matchBaObjUnitLen(oStart);
      var oEnd = oStart + u1;
      if (oEnd + 1 < runes.length &&
          runes[oEnd] == 0x7684 /* 的 */ &&
          CjkUtils.isCjkRune(runes[oEnd + 1])) {
        final u2 = matchBaObjUnitLen(oEnd + 1);
        if (u1 + 1 + u2 <= 8) {
          oEnd = oEnd + 1 + u2;
        }
      }
      if (oEnd - oStart > 8 || oEnd >= runes.length) return null;

      final vStart = oEnd;
      if (!CjkUtils.isCjkRune(runes[vStart])) return null;
      final phraseV = matchPhrase(vStart);
      final entV = matchAnyEntity(vStart);
      final validPhraseV =
          phraseV != null && (entV == null || phraseV.len > entV.len);

      int? compTotalLen;
      String? matchedComp;
      if (vStart + 1 < runes.length) {
        for (final comp in _baComplements) {
          final compRunes = comp.runes.toList(growable: false);
          if (_matchesRunes(runes, vStart + 1, compRunes)) {
            compTotalLen = 1 + compRunes.length;
            matchedComp = comp;
            break;
          }
        }
      }

      if (compTotalLen != null &&
          (!validPhraseV || compTotalLen > phraseV.len)) {
        final verbOut = subConvert(vStart, vStart + 1);
        final compRaw = matchedComp!;
        final compOut =
            dict.vietPhrase.lookup(compRaw) ??
            dict.core.lookup(compRaw) ??
            subConvert(vStart + 1, vStart + compTotalLen);
        var vEnd = vStart + compTotalLen;
        if (filterParticles &&
            vEnd < runes.length &&
            runes[vEnd] == 0x4E86 /* 了 */ ) {
          vEnd++;
        }
        final oOut = subConvert(oStart, oEnd);
        final vOut = compOut.isEmpty ? verbOut : '$verbOut $compOut';
        return (val: '$vOut $oOut', len: vEnd - pos);
      }

      if (validPhraseV) {
        var vEnd = vStart + phraseV.len;
        if (filterParticles &&
            vEnd < runes.length &&
            runes[vEnd] == 0x4E86 /* 了 */ ) {
          vEnd++;
        }
        final oOut = subConvert(oStart, oEnd);
        final vOut = subConvert(vStart, vStart + phraseV.len);
        return (val: '$vOut $oOut', len: vEnd - pos);
      }
      return null;
    }

    ({String val, int len})? matchBiComparison(int pos) {
      if (runes[pos] != 0x6BD4 /* 比 */ ) return null;
      // Không phá cụm ghép như `比赛`, `比较`, `比如`, `比例`.
      if (matchPhrase(pos) != null) return null;
      final xStart = pos + 1;
      if (xStart >= runes.length || !CjkUtils.isCjkRune(runes[xStart])) {
        return null;
      }
      final entX = matchAnyEntity(xStart);
      final phrX = matchPhrase(xStart);
      int xLen = 0;
      if (entX != null && (phrX == null || entX.len >= phrX.len)) {
        xLen = entX.len;
      } else if (phrX != null) {
        xLen = phrX.len;
      }
      if (xLen < 1 || xLen > 5) return null;

      var cur = xStart + xLen;
      if (cur >= runes.length || !CjkUtils.isCjkRune(runes[cur])) return null;

      var degPrefix = '';
      const degRules = <({String cn, String vi})>[
        (cn: '更加', vi: 'càng '),
        (cn: '还要', vi: 'còn '),
        (cn: '更', vi: 'càng '),
        (cn: '还', vi: 'còn '),
      ];
      for (final d in degRules) {
        final dRunes = d.cn.runes.toList(growable: false);
        if (_matchesRunes(runes, cur, dRunes)) {
          degPrefix = d.vi;
          cur += dRunes.length;
          break;
        }
      }
      if (cur >= runes.length || !CjkUtils.isCjkRune(runes[cur])) return null;

      var adjEnd = cur;
      final adjPhrase = matchPhrase(cur);
      if (adjPhrase != null && adjPhrase.len >= 2 && adjPhrase.len <= 4) {
        adjEnd = cur + adjPhrase.len;
      } else {
        final afterSingle = cur + 1;
        final isMuchNext =
            _matchesRunes(runes, afterSingle, const [
              0x5F97,
              0x591A,
            ] /* 得多 */) ||
            _matchesRunes(runes, afterSingle, const [0x591A, 0x4E86] /* 多了 */);
        final isBoundaryNext =
            afterSingle >= runes.length ||
            _isClauseStopRune(runes[afterSingle]);
        if (!isMuchNext && !isBoundaryNext) return null;
        adjEnd = afterSingle;
      }

      var totalEnd = adjEnd;
      var muchSuffix = '';
      if (_matchesRunes(runes, adjEnd, const [0x5F97, 0x591A] /* 得多 */) ||
          _matchesRunes(runes, adjEnd, const [0x591A, 0x4E86] /* 多了 */)) {
        totalEnd = adjEnd + 2;
        muchSuffix = ' nhiều';
      }

      final xOut = subConvert(xStart, xStart + xLen);
      final adjOut = subConvert(cur, adjEnd);
      return (
        val: '$degPrefix$adjOut hơn $xOut$muchSuffix',
        len: totalEnd - pos,
      );
    }

    ({String val, int len})? matchGrammar(int pos) {
      if (!useLuatNhan || grammarDepth >= _maxGrammarDepth) return null;
      return matchPairConjunction(pos) ??
          matchBaSentence(pos) ??
          matchBiComparison(pos);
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
          final argOut = _convertText(
            argRaw,
            storyNames: storyNames,
            globalNames: globalNames,
            invertDe: invertDe,
            useLuatNhan: false,
            filterParticles: filterParticles,
            pronounProfile: pronounProfile,
            capitalize: false,
            normalizeHeading: false,
            grammarDepth: grammarDepth + 1,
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

      // 2b. Ngữ pháp cấu trúc (cặp liên từ, câu chữ 把, câu so sánh 比).
      final grammarHit = matchGrammar(i);
      if (grammarHit != null) {
        tokens.add(grammarHit.val);
        i += grammarHit.len;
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
          final aLower = a.trimLeft().toLowerCase();
          final isModifierAdj = _deLeftModifiers.any(
            (m) => aLower == m || aLower.startsWith('$m '),
          );
          final replacement = isModifierAdj ? '$b $a' : '$b của $a';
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
    var start = end;
    var prev = end - 1;
    while (prev >= 0 && work[prev].trim().isEmpty) {
      prev--;
    }
    if (prev >= 0 &&
        !_hasBoundary(work[prev]) &&
        _deLeftModifiers.contains(work[prev].trim().toLowerCase())) {
      start = prev;
    }
    return (start, end);
  }

  static bool _matchesRunes(List<int> runes, int pos, List<int> pat) {
    if (pos + pat.length > runes.length) return false;
    for (var i = 0; i < pat.length; i++) {
      if (runes[pos + i] != pat[i]) return false;
    }
    return true;
  }

  static bool _isSentenceStopRune(int r) =>
      r == 0x3002 || // 。
      r == 0xFF01 || // ！
      r == 0xFF1F || // ？
      r == 0xFF1B || // ；
      r == 0x0A ||
      r == 0x0D ||
      r == 0x2E ||
      r == 0x21 ||
      r == 0x3F ||
      r == 0x3B;

  static bool _isClauseStopRune(int r) =>
      _isSentenceStopRune(r) ||
      r == 0xFF0C || // ，
      r == 0x3001 || // 、
      r == 0xFF1A || // ：
      r == 0x2C ||
      r == 0x3A ||
      r == 0x201D || // ”
      r == 0x2019 || // ’
      r == 0xFF09 || // ）
      r == 0x3011 || // 】
      r == 0x300B || // 》
      r == 0x300D || // 」
      r == 0x300F || // 』
      r == 0x22 ||
      r == 0x29 ||
      r == 0x5D;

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
    PronounProfile pronounProfile = PronounProfile.classic,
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
        pronounProfile: pronounProfile,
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
            pronounProfile: pronounProfile,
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
