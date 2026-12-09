import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'compact_phrase_dict.dart';

class DictStatus {
  final int phienAmCount;
  final int coreCount;
  final int vietPhraseCount;
  final int vietPhraseBytes;

  const DictStatus({
    required this.phienAmCount,
    required this.coreCount,
    required this.vietPhraseCount,
    required this.vietPhraseBytes,
  });

  bool get hasFullVietPhrase => vietPhraseCount > 0;
}

/// Quản lý các lớp từ điển offline cho công cụ Convert (Hán-Việt, Tiên hiệp cốt lõi,
/// và bộ VietPhrase cộng đồng tải về hoặc nhập từ máy).
class DictManager {
  static const vietPhraseUrls = [
    'https://raw.githubusercontent.com/duongden/script-vietphrase-translator/main/Vietphrase.txt',
    'https://raw.githubusercontent.com/rfcclub/VietphraseHTML/master/VietphraseMixHTML/data/VietPhrase.txt',
  ];

  final String? baseDirOverride;
  final http.Client? client;

  Map<String, String> _phienAm = const {};
  CompactPhraseDict _core = CompactPhraseDict.empty;
  CompactPhraseDict _vietPhrase = CompactPhraseDict.empty;
  int _vietPhraseBytes = 0;
  bool _loaded = false;
  Future<void>? _loadingFuture;

  DictManager({
    this.baseDirOverride,
    this.client,
    Map<String, String>? phienAmOverride,
    CompactPhraseDict? coreOverride,
    CompactPhraseDict? vietPhraseOverride,
  }) {
    if (phienAmOverride != null ||
        coreOverride != null ||
        vietPhraseOverride != null) {
      _phienAm = phienAmOverride ?? const {};
      _core = coreOverride ?? CompactPhraseDict.empty;
      _vietPhrase = vietPhraseOverride ?? CompactPhraseDict.empty;
      _loaded = true;
    }
  }

  Map<String, String> get phienAm => _phienAm;
  CompactPhraseDict get core => _core;
  CompactPhraseDict get vietPhrase => _vietPhrase;

  DictStatus get status => DictStatus(
    phienAmCount: _phienAm.length,
    coreCount: _core.entryCount,
    vietPhraseCount: _vietPhrase.entryCount,
    vietPhraseBytes: _vietPhraseBytes,
  );

  Future<String> _dictDir() async {
    if (baseDirOverride != null) return baseDirOverride!;
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'dict');
  }

  Future<String> _vietPhraseSortedPath() async =>
      p.join(await _dictDir(), 'vietphrase.sorted');

  Future<String> _customPhienAmPath() async =>
      p.join(await _dictDir(), 'phien_am_custom.txt');

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadingFuture ??= _loadAll().whenComplete(() {
      _loadingFuture = null;
    });
  }

  Future<void> _loadAll() async {
    await _loadPhienAm();
    await _loadCore();
    await _reloadVietPhrase();
    _loaded = true;
  }

  Future<void> _loadPhienAm() async {
    try {
      final custom = File(await _customPhienAmPath());
      if (await custom.exists()) {
        _phienAm = _parseKeyValMap(await custom.readAsString());
        if (_phienAm.isNotEmpty) return;
      }
    } catch (_) {}

    try {
      final data = await rootBundle.load('assets/dict/chinese_phien_am.txt.gz');
      final decoded = gzip.decode(data.buffer.asUint8List());
      _phienAm = _parseKeyValMap(utf8.decode(decoded, allowMalformed: true));
    } catch (e) {
      debugPrint('Không nạp được assets/dict/chinese_phien_am.txt.gz: $e');
      _phienAm = const {};
    }
  }

  Future<void> _loadCore() async {
    try {
      final raw = await rootBundle.loadString('assets/dict/xianxia_core.txt');
      _core = CompactPhraseDict.fromMap(_parseKeyValMap(raw));
    } catch (e) {
      debugPrint('Không nạp được assets/dict/xianxia_core.txt: $e');
      _core = CompactPhraseDict.empty;
    }
  }

  Future<void> _reloadVietPhrase() async {
    try {
      final path = await _vietPhraseSortedPath();
      final f = File(path);
      if (!await f.exists()) {
        _vietPhrase = CompactPhraseDict.empty;
        _vietPhraseBytes = 0;
        return;
      }
      _vietPhraseBytes = await f.length();
      _vietPhrase = await CompactPhraseDict.loadFromSortedFile(path);
    } catch (e) {
      debugPrint('Lỗi nạp VietPhrase đã biên dịch: $e');
      _vietPhrase = CompactPhraseDict.empty;
      _vietPhraseBytes = 0;
    }
  }

  /// Tải bộ `VietPhrase.txt` cộng đồng từ GitHub, biên dịch sang dạng tối ưu RAM.
  Future<int> downloadCommunityVietPhrase({
    void Function(double? progress, String status)? onProgress,
  }) async {
    final dir = Directory(await _dictDir());
    await dir.create(recursive: true);
    final rawTmp = File(p.join(dir.path, 'vietphrase_download.tmp'));
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      Object? lastErr;
      var downloaded = false;
      for (final url in vietPhraseUrls) {
        try {
          onProgress?.call(0, 'Đang kết nối máy chủ từ điển...');
          final req = http.Request('GET', Uri.parse(url));
          final res = await httpClient
              .send(req)
              .timeout(const Duration(seconds: 30));
          if (res.statusCode != 200) {
            throw Exception('HTTP ${res.statusCode}');
          }
          final total = res.contentLength ?? 0;
          var received = 0;
          final sink = rawTmp.openWrite();
          try {
            await for (final chunk in res.stream) {
              sink.add(chunk);
              received += chunk.length;
              final mb = (received / (1024 * 1024)).toStringAsFixed(1);
              if (total > 0) {
                onProgress?.call(
                  (received / total).clamp(0.0, 0.9),
                  'Đang tải VietPhrase ($mb MB)...',
                );
              } else {
                onProgress?.call(null, 'Đang tải VietPhrase ($mb MB)...');
              }
            }
          } finally {
            await sink.close();
          }
          if (await rawTmp.length() > 100000) {
            downloaded = true;
            break;
          }
        } catch (e) {
          lastErr = e;
        }
      }
      if (!downloaded) {
        throw Exception('Không tải được bộ VietPhrase: $lastErr');
      }
      onProgress?.call(0.92, 'Đang biên dịch từ điển (vài giây)...');
      final sortedPath = await _vietPhraseSortedPath();
      final count = await CompactPhraseDict.compileToSortedFile(
        rawTmp.path,
        sortedPath,
      );
      await _reloadVietPhrase();
      onProgress?.call(1.0, 'Hoàn tất ($count cụm từ)');
      return count;
    } finally {
      if (await rawTmp.exists()) {
        await rawTmp.delete().catchError((_) => rawTmp);
      }
      if (ownsClient) httpClient.close();
    }
  }

  /// Nhập file `VietPhrase.txt` có sẵn từ máy người dùng.
  Future<int> importVietPhraseFile(String inputPath) async {
    final sortedPath = await _vietPhraseSortedPath();
    final count = await CompactPhraseDict.compileToSortedFile(
      inputPath,
      sortedPath,
    );
    await _reloadVietPhrase();
    return count;
  }

  /// Nhập file `ChinesePhienAmWords.txt` tuỳ chỉnh từ máy người dùng.
  Future<int> importPhienAmFile(String inputPath) async {
    final raw = await File(inputPath).readAsString();
    final parsed = _parseKeyValMap(raw);
    if (parsed.isEmpty) throw const FormatException('File phiên âm trống');
    final dst = File(await _customPhienAmPath());
    await dst.parent.create(recursive: true);
    await dst.writeAsString(raw);
    _phienAm = parsed;
    return parsed.length;
  }

  Future<void> removeDownloadedVietPhrase() async {
    final f = File(await _vietPhraseSortedPath());
    if (await f.exists()) await f.delete();
    _vietPhrase = CompactPhraseDict.empty;
    _vietPhraseBytes = 0;
  }

  static Map<String, String> _parseKeyValMap(String raw) {
    final clean = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    final out = <String, String>{};
    for (final line in clean.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#') || t.startsWith('//')) continue;
      final eq = t.indexOf('=');
      if (eq <= 0) continue;
      final k = t.substring(0, eq).trim();
      var v = t.substring(eq + 1).trim();
      if (k.isEmpty || v.isEmpty) continue;
      final slash = v.indexOf('/');
      if (slash > 0) v = v.substring(0, slash).trim();
      if (v.isNotEmpty) out[k] = v;
    }
    return out;
  }
}
