import 'cjk_utils.dart';

/// Một luật đảo ngữ pháp kiểu QuickTranslator (`prefix{0}suffix=vietPrefix{0}vietSuffix`).
class LuatNhanRule {
  final String prefix;
  final String suffix;
  final String vietPrefix;
  final String vietSuffix;
  final List<int> prefixRunes;
  final List<int> suffixRunes;

  LuatNhanRule({
    required this.prefix,
    required this.suffix,
    required this.vietPrefix,
    required this.vietSuffix,
  }) : prefixRunes = prefix.runes.toList(growable: false),
       suffixRunes = suffix.runes.toList(growable: false);

  String render(String arg) => '$vietPrefix$arg$vietSuffix'.trim();
}

/// Bộ khớp Luật Nhân (LuatNhan.txt) đánh chỉ mục theo ký tự đầu để chạy O(1),
/// không dùng RegExp nặng nề, chịu tải mượt trên 7.000+ mẫu câu.
class LuatNhanEngine {
  static final empty = LuatNhanEngine._(const {}, const {}, 0);

  final Map<int, List<LuatNhanRule>> _byPrefixFirstRune;
  final Map<int, List<LuatNhanRule>> _bySuffixFirstRune;
  final int ruleCount;

  LuatNhanEngine._(
    this._byPrefixFirstRune,
    this._bySuffixFirstRune,
    this.ruleCount,
  );

  List<LuatNhanRule> get allRules => [
    for (final list in _byPrefixFirstRune.values) ...list,
    for (final list in _bySuffixFirstRune.values) ...list,
  ];

  factory LuatNhanEngine.fromRules(List<LuatNhanRule> rules) {
    final prefixMap = <int, List<LuatNhanRule>>{};
    final suffixMap = <int, List<LuatNhanRule>>{};
    for (final rule in rules) {
      if (rule.prefixRunes.isNotEmpty) {
        prefixMap.putIfAbsent(rule.prefixRunes.first, () => []).add(rule);
      } else if (rule.suffixRunes.isNotEmpty) {
        suffixMap.putIfAbsent(rule.suffixRunes.first, () => []).add(rule);
      }
    }
    for (final list in prefixMap.values) {
      list.sort(
        (a, b) => (b.prefixRunes.length + b.suffixRunes.length).compareTo(
          a.prefixRunes.length + a.suffixRunes.length,
        ),
      );
    }
    for (final list in suffixMap.values) {
      list.sort((a, b) => b.suffixRunes.length.compareTo(a.suffixRunes.length));
    }
    return LuatNhanEngine._(prefixMap, suffixMap, rules.length);
  }

  factory LuatNhanEngine.parse(String raw) {
    final clean = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    final prefixMap = <int, List<LuatNhanRule>>{};
    final suffixMap = <int, List<LuatNhanRule>>{};
    var count = 0;
    final seen = <String>{};

    for (final line in clean.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#') || t.startsWith('//')) continue;
      final eq = t.indexOf('=');
      if (eq <= 0) continue;
      final lhs = t.substring(0, eq).trim();
      var rhs = t.substring(eq + 1).trim();
      if (lhs.isEmpty || rhs.isEmpty) continue;

      final slash = rhs.indexOf('/');
      if (slash > 0) rhs = rhs.substring(0, slash).trim();

      final lhsPh = lhs.indexOf('{0}');
      final rhsPh = rhs.indexOf('{0}');
      if (lhsPh < 0 || rhsPh < 0) continue;

      final prefix = lhs.substring(0, lhsPh);
      final suffix = lhs.substring(lhsPh + 3);
      if (prefix.isEmpty && suffix.isEmpty) continue;
      if (!seen.add(lhs)) continue;

      final rule = LuatNhanRule(
        prefix: prefix,
        suffix: suffix,
        vietPrefix: rhs.substring(0, rhsPh),
        vietSuffix: rhs.substring(rhsPh + 3),
      );
      if (rule.prefixRunes.isNotEmpty) {
        prefixMap.putIfAbsent(rule.prefixRunes.first, () => []).add(rule);
      } else if (rule.suffixRunes.isNotEmpty) {
        suffixMap.putIfAbsent(rule.suffixRunes.first, () => []).add(rule);
      }
      count++;
    }

    for (final list in prefixMap.values) {
      list.sort(
        (a, b) => (b.prefixRunes.length + b.suffixRunes.length).compareTo(
          a.prefixRunes.length + a.suffixRunes.length,
        ),
      );
    }
    for (final list in suffixMap.values) {
      list.sort((a, b) => b.suffixRunes.length.compareTo(a.suffixRunes.length));
    }
    return LuatNhanEngine._(prefixMap, suffixMap, count);
  }

  /// Thử khớp mẫu có `prefix` bắt đầu ngay tại [pos] trong [runes].
  /// [matchEntityLen] trả về độ dài Name/Pronoun tại chỉ số cho trước (0 nếu không khớp).
  ({LuatNhanRule rule, int argStart, int argEnd, int totalConsumed})?
  matchAnchoredAt(
    List<int> runes,
    int pos,
    int Function(int start) matchEntityLen,
  ) {
    if (pos >= runes.length || _byPrefixFirstRune.isEmpty) return null;
    final candidates = _byPrefixFirstRune[runes[pos]];
    if (candidates == null) return null;

    for (final rule in candidates) {
      if (!_matchesAt(runes, pos, rule.prefixRunes)) continue;
      final argStart = pos + rule.prefixRunes.length;
      if (argStart >= runes.length) continue;

      if (rule.suffixRunes.isEmpty) {
        final entLen = matchEntityLen(argStart);
        if (entLen > 0) {
          return (
            rule: rule,
            argStart: argStart,
            argEnd: argStart + entLen,
            totalConsumed: rule.prefixRunes.length + entLen,
          );
        }
        continue;
      }

      // Ưu tiên khớp ngay một Name/Pronoun kề sau prefix nếu sau đó khớp suffix.
      final entLen = matchEntityLen(argStart);
      if (entLen > 0) {
        final sufPos = argStart + entLen;
        if (_matchesAt(runes, sufPos, rule.suffixRunes)) {
          return (
            rule: rule,
            argStart: argStart,
            argEnd: sufPos,
            totalConsumed: sufPos + rule.suffixRunes.length - pos,
          );
        }
      }

      // Nếu không phải Name/Pronoun đơn, tìm suffix trong cửa sổ 1..8 chữ Hán kế tiếp.
      final maxEnd = (argStart + 8).clamp(argStart, runes.length);
      for (var k = argStart + 1; k <= maxEnd; k++) {
        if (!CjkUtils.isCjkRune(runes[k - 1])) break;
        if (_matchesAt(runes, k, rule.suffixRunes)) {
          return (
            rule: rule,
            argStart: argStart,
            argEnd: k,
            totalConsumed: k + rule.suffixRunes.length - pos,
          );
        }
      }
    }
    return null;
  }

  /// Thử khớp mẫu chỉ có `suffix` ngay sau một Name/Pronoun (`[entityStart..entityEnd)`).
  ({LuatNhanRule rule, int totalConsumed})? matchSuffixAfterEntity(
    List<int> runes,
    int entityEnd,
  ) {
    if (entityEnd >= runes.length || _bySuffixFirstRune.isEmpty) return null;
    final candidates = _bySuffixFirstRune[runes[entityEnd]];
    if (candidates == null) return null;
    for (final rule in candidates) {
      if (_matchesAt(runes, entityEnd, rule.suffixRunes)) {
        return (rule: rule, totalConsumed: rule.suffixRunes.length);
      }
    }
    return null;
  }

  static bool _matchesAt(List<int> runes, int pos, List<int> pat) {
    if (pos + pat.length > runes.length) return false;
    for (var i = 0; i < pat.length; i++) {
      if (runes[pos + i] != pat[i]) return false;
    }
    return true;
  }
}
