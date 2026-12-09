import '../core/models.dart';

/// Một cặp từ điển tên riêng / thuật ngữ (Hán → Việt).
/// [storyUrl] null hoặc rỗng = áp dụng cho mọi truyện; có giá trị = chỉ truyện đó.
class GlossaryEntry {
  final int? id;
  final String source;
  final String target;
  final String? storyUrl;

  const GlossaryEntry({
    this.id,
    required this.source,
    required this.target,
    this.storyUrl,
  });

  bool get isGlobal => storyUrl == null || storyUrl!.isEmpty;

  bool sameScope(String? other) {
    if (isGlobal) return other == null || other.isEmpty;
    if (other == null || other.isEmpty) return false;
    return sameChapterUrl(storyUrl, other);
  }

  GlossaryEntry copyWith({
    int? id,
    String? source,
    String? target,
    String? storyUrl,
  }) => GlossaryEntry(
    id: id ?? this.id,
    source: source ?? this.source,
    target: target ?? this.target,
    storyUrl: storyUrl ?? this.storyUrl,
  );

  @override
  bool operator ==(Object other) =>
      other is GlossaryEntry &&
      source == other.source &&
      target == other.target &&
      sameScope(other.storyUrl);

  @override
  int get hashCode => Object.hash(
    source,
    target,
    isGlobal ? '' : normalizeChapterUrl(storyUrl!),
  );
}

/// Phân tích file `Names.txt` / từ điển `Hán=Việt`.
/// Hỗ trợ nhiều nghĩa ngăn cách bởi `/` (lấy nghĩa đầu tiên), bỏ dòng trống và comment.
List<GlossaryEntry> parseNamesTxt(String raw, {String? storyUrl}) {
  final scope = (storyUrl == null || storyUrl.trim().isEmpty)
      ? null
      : storyUrl.trim();
  final clean = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
  final seen = <String, GlossaryEntry>{};
  for (final rawLine in clean.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final src = line.substring(0, eq).trim();
    var dst = line.substring(eq + 1).trim();
    if (src.isEmpty || dst.isEmpty) continue;
    final slash = dst.indexOf('/');
    if (slash > 0) dst = dst.substring(0, slash).trim();
    if (dst.isEmpty) continue;
    seen[src] = GlossaryEntry(source: src, target: dst, storyUrl: scope);
  }
  return seen.values.toList();
}

/// Xuất danh sách glossary sang định dạng chuẩn `Hán=Việt`.
String exportNamesTxt(Iterable<GlossaryEntry> entries) {
  final buf = StringBuffer();
  for (final e in entries) {
    final s = e.source.trim();
    final t = e.target.trim();
    if (s.isEmpty || t.isEmpty) continue;
    buf.writeln('$s=$t');
  }
  return buf.toString();
}
