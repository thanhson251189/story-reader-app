import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// Từ điển cụm từ `Hán -> Việt` tối ưu RAM cho file lớn (VietPhrase.txt ~25–30MB).
/// Lưu nguyên mảng byte UTF-8 đã sắp xếp theo thứ tự từ điển byte của key,
/// tìm kiếm nhị phân trực tiếp trên lát cắt byte mà không giải mã thành Map.
class CompactPhraseDict {
  final Uint8List _bytes;
  final Int32List _lineStarts;
  final Uint8List _maxLenByFirstUnit;

  CompactPhraseDict._(this._bytes, this._lineStarts, this._maxLenByFirstUnit);

  static final empty = CompactPhraseDict._(
    Uint8List(0),
    Int32List(0),
    Uint8List(65536),
  );

  Uint8List get rawBytes => _bytes;
  int get entryCount => _lineStarts.length;

  /// Độ dài tối đa (tính bằng số code point) của cụm bắt đầu bằng [firstCodeUnit].
  int maxRuneLenForFirstUnit(int firstCodeUnit) {
    if (firstCodeUnit < 0 || firstCodeUnit >= _maxLenByFirstUnit.length) {
      return 0;
    }
    return _maxLenByFirstUnit[firstCodeUnit];
  }

  /// Xây từ điển nhỏ trực tiếp trong RAM (cho test, từ điển core hoặc Pronouns).
  factory CompactPhraseDict.fromMap(Map<String, String> entries) {
    if (entries.isEmpty) return empty;
    final encoded = <(Uint8List key, Uint8List val)>[];
    for (final e in entries.entries) {
      final k = e.key.trim();
      final v = _normalizeValue(e.value);
      if (k.isEmpty || v.isEmpty) continue;
      encoded.add((
        Uint8List.fromList(utf8.encode(k)),
        Uint8List.fromList(utf8.encode(v)),
      ));
    }
    if (encoded.isEmpty) return empty;
    encoded.sort(
      (a, b) => _compareBytes(a.$1, 0, a.$1.length, b.$1, 0, b.$1.length),
    );
    final builder = BytesBuilder(copy: false);
    for (final item in encoded) {
      builder.add(item.$1);
      builder.addByte(0x09);
      builder.add(item.$2);
      builder.addByte(0x0A);
    }
    return _buildFromSortedBytes(builder.takeBytes());
  }

  /// Xây từ điển trực tiếp từ chuỗi văn bản `key=val1/val2` (dành cho file nhỏ).
  factory CompactPhraseDict.fromText(String raw) {
    final map = _parseLines(raw);
    return CompactPhraseDict.fromMap(map);
  }

  static final RegExp _sepRe = RegExp(r'[/¦]');

  static String _normalizeValue(String rawVal) {
    final trimmed = rawVal.trim();
    if (trimmed.isEmpty) return '';
    // Dấu `/` hoặc `¦` đứng đầu đánh dấu "bỏ qua mặc định, giữ nghĩa phụ phía sau".
    final leadingOmit = trimmed.startsWith('/') || trimmed.startsWith('¦');
    final seen = <String>{};
    final parts = <String>[];
    for (final part in trimmed.split(_sepRe)) {
      final t = part.trim();
      if (t.isNotEmpty && seen.add(t)) parts.add(t);
    }
    if (parts.isEmpty) return '';
    return leadingOmit ? '/${parts.join('/')}' : parts.join('/');
  }

  static Map<String, String> _parseLines(String raw) {
    final clean = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    final dedup = <String, String>{};
    for (final line in clean.split(RegExp(r'\r?\n'))) {
      final trimmed = line.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('#') ||
          trimmed.startsWith('//')) {
        continue;
      }
      final eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      final key = trimmed.substring(0, eq).trim();
      final val = _normalizeValue(trimmed.substring(eq + 1));
      if (key.isEmpty || val.isEmpty) continue;
      dedup[key] = val;
    }
    return dedup;
  }

  /// Giải mã bytes văn bản hỗ trợ tự động UTF-16 LE/BE BOM và UTF-8 (có hoặc không BOM).
  static String decodeTextBytes(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final count = (bytes.length - 2) ~/ 2;
      final units = Uint16List(count);
      for (var i = 0; i < count; i++) {
        final off = 2 + i * 2;
        units[i] = bytes[off] | (bytes[off + 1] << 8);
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final count = (bytes.length - 2) ~/ 2;
      final units = Uint16List(count);
      for (var i = 0; i < count; i++) {
        final off = 2 + i * 2;
        units[i] = (bytes[off] << 8) | bytes[off + 1];
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(Uint8List.sublistView(bytes, 3), allowMalformed: true);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Biên dịch file `key=val1/val2` sang file nhị phân dòng `key\tval\n` đã sắp xếp.
  static Future<int> compileToSortedFile(String inputPath, String outputPath) =>
      Isolate.run(() => _compileSync(inputPath, outputPath));

  static int _compileSync(String inputPath, String outputPath) {
    final raw = decodeTextBytes(File(inputPath).readAsBytesSync());
    final dedup = _parseLines(raw);

    final items = <(Uint8List key, Uint8List val)>[
      for (final e in dedup.entries)
        (
          Uint8List.fromList(utf8.encode(e.key)),
          Uint8List.fromList(utf8.encode(e.value)),
        ),
    ];
    items.sort(
      (a, b) => _compareBytes(a.$1, 0, a.$1.length, b.$1, 0, b.$1.length),
    );

    final outFile = File(outputPath);
    outFile.parent.createSync(recursive: true);
    final builder = BytesBuilder(copy: false);
    for (final item in items) {
      builder.add(item.$1);
      builder.addByte(0x09);
      builder.add(item.$2);
      builder.addByte(0x0A);
    }
    outFile.writeAsBytesSync(builder.takeBytes(), flush: true);
    return items.length;
  }

  static Future<CompactPhraseDict> loadFromSortedFile(String path) async {
    final bytes = await File(path).readAsBytes();
    return Isolate.run(() => _buildFromSortedBytes(bytes));
  }

  static CompactPhraseDict fromSortedBytes(Uint8List bytes) =>
      _buildFromSortedBytes(bytes);

  static CompactPhraseDict _buildFromSortedBytes(Uint8List bytes) {
    if (bytes.isEmpty) return empty;
    var count = 0;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] == 0x0A) count++;
    }
    if (bytes.last != 0x0A) count++;

    final starts = Int32List(count);
    final maxLens = Uint8List(65536);
    var idx = 0;
    var lineStart = 0;
    var tabPos = -1;

    void recordLine(int start, int tab, int end) {
      if (tab <= start || tab >= end) return;
      starts[idx++] = start;
      final keyLen = tab - start;
      final keyStr = utf8.decode(
        Uint8List.sublistView(bytes, start, tab),
        allowMalformed: true,
      );
      if (keyStr.isEmpty) return;
      final firstUnit = keyStr.codeUnitAt(0);
      final runeLen = keyStr.runes.length.clamp(1, 255);
      if (runeLen > maxLens[firstUnit]) {
        maxLens[firstUnit] = runeLen;
      }
      // Lưu độ dài byte cho phần kiểm tra biên an toàn, không dùng ngoài đây.
      assert(keyLen > 0);
    }

    for (var i = 0; i < bytes.length; i++) {
      final b = bytes[i];
      if (b == 0x09 && tabPos < 0) {
        tabPos = i;
      } else if (b == 0x0A) {
        recordLine(lineStart, tabPos, i);
        lineStart = i + 1;
        tabPos = -1;
      }
    }
    if (lineStart < bytes.length) {
      recordLine(lineStart, tabPos, bytes.length);
    }

    final finalStarts = idx == starts.length ? starts : starts.sublist(0, idx);
    return CompactPhraseDict._(bytes, finalStarts, maxLens);
  }

  /// Tra nghĩa đầu tiên cho cụm [key] bằng tìm kiếm nhị phân. Trả null nếu không có.
  /// Trả `''` nếu từ có dấu `/` hoặc `¦` ở đầu (mặc định bỏ qua khi dịch).
  String? lookup(String key) {
    final raw = lookupRaw(key);
    if (raw == null) return null;
    if (raw.isEmpty) return '';
    final sepIdx = raw.indexOf(_sepRe);
    if (sepIdx < 0) return raw;
    return sepIdx == 0 ? '' : raw.substring(0, sepIdx).trim();
  }

  /// Trả về toàn bộ danh sách các nghĩa ngăn cách bởi `/` hoặc `¦` của [key].
  List<String> lookupAll(String key) {
    final raw = lookupRaw(key);
    if (raw == null || raw.isEmpty) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final part in raw.split(_sepRe)) {
      final t = part.trim();
      if (t.isNotEmpty && seen.add(t)) out.add(t);
    }
    return out;
  }

  /// Tra chuỗi nghĩa thô (`nghĩa1/nghĩa2/...`) cho [key].
  String? lookupRaw(String key) {
    if (_lineStarts.isEmpty || key.isEmpty) return null;
    final target = utf8.encode(key);
    var lo = 0;
    var hi = _lineStarts.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >>> 1;
      final start = _lineStarts[mid];
      final tab = _findTab(start);
      if (tab < 0) return null;
      final cmp = _compareBytes(_bytes, start, tab, target, 0, target.length);
      if (cmp == 0) {
        final end = _findLineEnd(tab + 1);
        return utf8.decode(Uint8List.sublistView(_bytes, tab + 1, end));
      }
      if (cmp < 0) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return null;
  }

  int _findTab(int from) {
    for (var i = from; i < _bytes.length; i++) {
      final b = _bytes[i];
      if (b == 0x09) return i;
      if (b == 0x0A) return -1;
    }
    return -1;
  }

  int _findLineEnd(int from) {
    for (var i = from; i < _bytes.length; i++) {
      if (_bytes[i] == 0x0A) return i;
    }
    return _bytes.length;
  }

  static int _compareBytes(
    List<int> a,
    int aStart,
    int aEnd,
    List<int> b,
    int bStart,
    int bEnd,
  ) {
    final aLen = aEnd - aStart;
    final bLen = bEnd - bStart;
    final minLen = aLen < bLen ? aLen : bLen;
    for (var i = 0; i < minLen; i++) {
      final diff = a[aStart + i] - b[bStart + i];
      if (diff != 0) return diff;
    }
    return aLen - bLen;
  }
}
