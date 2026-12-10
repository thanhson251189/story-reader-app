import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'compact_phrase_dict.dart';
import 'luat_nhan.dart';

class DictStatus {
  final int phienAmCount;
  final int coreCount;
  final int pronounsCount;
  final int luatNhanCount;
  final int vietPhraseCount;
  final int communityNamesCount;
  final int vietPhraseBytes;

  const DictStatus({
    required this.phienAmCount,
    required this.coreCount,
    required this.pronounsCount,
    required this.luatNhanCount,
    required this.vietPhraseCount,
    required this.communityNamesCount,
    required this.vietPhraseBytes,
  });

  bool get hasFullVietPhrase => vietPhraseCount > 0;
  bool get hasFullPack => vietPhraseCount > 0 || communityNamesCount > 0;
}

/// Quản lý các lớp từ điển offline chuẩn QuickTranslator:
/// Hán-Việt, Đại từ (Pronouns), Luật Nhân, Tiên hiệp core, VietPhrase và Names cộng đồng.
class DictManager {
  static const vietPhraseUrls = [
    'https://raw.githubusercontent.com/truyencuatui/VietPhrase/master/VietPhrase.txt',
    'https://raw.githubusercontent.com/rfcclub/VietphraseHTML/master/VietphraseMixHTML/data/VietPhrase.txt',
    'https://raw.githubusercontent.com/duongden/script-vietphrase-translator/main/Vietphrase.txt',
  ];
  static const luatNhanUrls = [
    'https://raw.githubusercontent.com/truyencuatui/VietPhrase/master/LuatNhan.txt',
    'https://raw.githubusercontent.com/rfcclub/VietphraseHTML/master/VietphraseMixHTML/data/LuatNhan.txt',
  ];
  static const communityNamesUrls = [
    'https://raw.githubusercontent.com/duongden/script-vietphrase-translator/main/Names.txt',
    'https://raw.githubusercontent.com/rfcclub/VietphraseHTML/master/VietphraseMixHTML/data/Names.txt',
  ];

  final String? baseDirOverride;
  final http.Client? client;

  Map<String, String> _phienAm = const {};
  CompactPhraseDict _core = CompactPhraseDict.empty;
  CompactPhraseDict _pronouns = CompactPhraseDict.empty;
  CompactPhraseDict _vietPhrase = CompactPhraseDict.empty;
  CompactPhraseDict _communityNames = CompactPhraseDict.empty;
  LuatNhanEngine _luatNhan = LuatNhanEngine.empty;
  int _vietPhraseBytes = 0;
  bool _loaded = false;
  bool _hasOverrides = false;
  int _revision = 0;
  Future<void>? _loadingFuture;

  DictManager({
    this.baseDirOverride,
    this.client,
    Map<String, String>? phienAmOverride,
    CompactPhraseDict? coreOverride,
    CompactPhraseDict? pronounsOverride,
    CompactPhraseDict? vietPhraseOverride,
    CompactPhraseDict? communityNamesOverride,
    LuatNhanEngine? luatNhanOverride,
  }) {
    if (phienAmOverride != null ||
        coreOverride != null ||
        pronounsOverride != null ||
        vietPhraseOverride != null ||
        communityNamesOverride != null ||
        luatNhanOverride != null) {
      _phienAm = phienAmOverride ?? const {};
      _core = coreOverride ?? CompactPhraseDict.empty;
      _pronouns = pronounsOverride ?? CompactPhraseDict.empty;
      _vietPhrase = vietPhraseOverride ?? CompactPhraseDict.empty;
      _communityNames = communityNamesOverride ?? CompactPhraseDict.empty;
      _luatNhan = luatNhanOverride ?? LuatNhanEngine.empty;
      _loaded = true;
      _hasOverrides = true;
    }
  }

  bool get hasOverrides => _hasOverrides;
  int get revision => _revision;

  Future<
    ({
      String vietPhrasePath,
      String communityNamesPath,
      String pronounsPath,
      String customPhienAmPath,
      String customLuatNhanPath,
    })
  >
  dictPaths() async {
    return (
      vietPhrasePath: await _vietPhraseSortedPath(),
      communityNamesPath: await _communityNamesSortedPath(),
      pronounsPath: await _pronounsSortedPath(),
      customPhienAmPath: await _customPhienAmPath(),
      customLuatNhanPath: await _customLuatNhanPath(),
    );
  }

  Map<String, String> get phienAm => _phienAm;
  CompactPhraseDict get core => _core;
  CompactPhraseDict get pronouns => _pronouns;
  CompactPhraseDict get vietPhrase => _vietPhrase;
  CompactPhraseDict get communityNames => _communityNames;
  LuatNhanEngine get luatNhan => _luatNhan;

  DictStatus get status => DictStatus(
    phienAmCount: _phienAm.length,
    coreCount: _core.entryCount,
    pronounsCount: _pronouns.entryCount,
    luatNhanCount: _luatNhan.ruleCount,
    vietPhraseCount: _vietPhrase.entryCount,
    communityNamesCount: _communityNames.entryCount,
    vietPhraseBytes: _vietPhraseBytes,
  );

  Future<String> _dictDir() async {
    if (baseDirOverride != null) return baseDirOverride!;
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'dict');
  }

  Future<String> _vietPhraseSortedPath() async =>
      p.join(await _dictDir(), 'vietphrase.sorted');

  Future<String> _communityNamesSortedPath() async =>
      p.join(await _dictDir(), 'community_names.sorted');

  Future<String> _pronounsSortedPath() async =>
      p.join(await _dictDir(), 'pronouns.sorted');

  Future<String> _customPhienAmPath() async =>
      p.join(await _dictDir(), 'phien_am_custom.txt');

  Future<String> _customLuatNhanPath() async =>
      p.join(await _dictDir(), 'luat_nhan_custom.txt');

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadingFuture ??= _loadAll().whenComplete(() {
      _loadingFuture = null;
    });
  }

  Future<void> _loadAll() async {
    await _loadPhienAm();
    await _loadCore();
    await _loadPronouns();
    await _loadLuatNhan();
    await _reloadVietPhrase();
    await _reloadCommunityNames();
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
      _core = CompactPhraseDict.fromText(raw);
    } catch (e) {
      debugPrint('Không nạp được assets/dict/xianxia_core.txt: $e');
      _core = CompactPhraseDict.empty;
    }
  }

  Future<void> _loadPronouns() async {
    try {
      final customPath = await _pronounsSortedPath();
      if (await File(customPath).exists()) {
        _pronouns = await CompactPhraseDict.loadFromSortedFile(customPath);
        if (_pronouns.entryCount > 0) return;
      }
    } catch (_) {}

    try {
      final data = await rootBundle.load('assets/dict/pronouns.txt.gz');
      final decoded = gzip.decode(data.buffer.asUint8List());
      _pronouns = CompactPhraseDict.fromText(
        utf8.decode(decoded, allowMalformed: true),
      );
    } catch (e) {
      debugPrint('Không nạp được assets/dict/pronouns.txt.gz: $e');
      _pronouns = CompactPhraseDict.empty;
    }
  }

  Future<void> _loadLuatNhan() async {
    try {
      final custom = File(await _customLuatNhanPath());
      if (await custom.exists()) {
        _luatNhan = LuatNhanEngine.parse(await custom.readAsString());
        if (_luatNhan.ruleCount > 0) return;
      }
    } catch (_) {}

    try {
      final data = await rootBundle.load('assets/dict/luat_nhan.txt.gz');
      final decoded = gzip.decode(data.buffer.asUint8List());
      _luatNhan = LuatNhanEngine.parse(
        utf8.decode(decoded, allowMalformed: true),
      );
    } catch (e) {
      debugPrint('Không nạp được assets/dict/luat_nhan.txt.gz: $e');
      _luatNhan = LuatNhanEngine.empty;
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

  Future<void> _reloadCommunityNames() async {
    try {
      final path = await _communityNamesSortedPath();
      if (!await File(path).exists()) {
        _communityNames = CompactPhraseDict.empty;
        return;
      }
      _communityNames = await CompactPhraseDict.loadFromSortedFile(path);
    } catch (e) {
      debugPrint('Lỗi nạp Names cộng đồng: $e');
      _communityNames = CompactPhraseDict.empty;
    }
  }

  /// Tải trọn bộ QuickTranslator cộng đồng: VietPhrase (~24MB) + Luật Nhân (7k) + Names (~5MB).
  Future<({int vietPhrase, int luatNhan, int names})>
  downloadQuickTranslatorPack({
    void Function(double? progress, String status)? onProgress,
  }) async {
    final dir = Directory(await _dictDir());
    await dir.create(recursive: true);
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final vpTmp = File(p.join(dir.path, 'vp_dl.tmp'));
      await _downloadFirstValid(
        httpClient,
        vietPhraseUrls,
        vpTmp,
        minBytes: 100000,
        label: 'VietPhrase',
        onProgress: (pVal, msg) =>
            onProgress?.call(pVal == null ? null : pVal * 0.65, msg),
      );
      onProgress?.call(0.68, 'Đang biên dịch VietPhrase...');
      final vpCount = await CompactPhraseDict.compileToSortedFile(
        vpTmp.path,
        await _vietPhraseSortedPath(),
      );
      await _reloadVietPhrase();
      _revision++;
      await _safeDelete(vpTmp);

      var lnCount = _luatNhan.ruleCount;
      final lnTmp = File(p.join(dir.path, 'ln_dl.tmp'));
      try {
        await _downloadFirstValid(
          httpClient,
          luatNhanUrls,
          lnTmp,
          minBytes: 2000,
          label: 'Luật Nhân',
          onProgress: (pVal, msg) =>
              onProgress?.call(pVal == null ? null : 0.70 + pVal * 0.1, msg),
        );
        lnCount = await importLuatNhanFile(lnTmp.path);
      } catch (e) {
        debugPrint('Tải Luật Nhân mở rộng bỏ qua: $e');
      } finally {
        await _safeDelete(lnTmp);
      }

      var namesCount = _communityNames.entryCount;
      final namesTmp = File(p.join(dir.path, 'names_dl.tmp'));
      try {
        await _downloadFirstValid(
          httpClient,
          communityNamesUrls,
          namesTmp,
          minBytes: 10000,
          label: 'Names cộng đồng',
          onProgress: (pVal, msg) =>
              onProgress?.call(pVal == null ? null : 0.80 + pVal * 0.15, msg),
        );
        onProgress?.call(0.96, 'Đang biên dịch Names...');
        namesCount = await importCommunityNamesFile(namesTmp.path);
      } catch (e) {
        debugPrint('Tải Names cộng đồng bỏ qua: $e');
      } finally {
        await _safeDelete(namesTmp);
      }

      onProgress?.call(
        1.0,
        'Xong: VietPhrase $vpCount · Luật Nhân $lnCount · Names $namesCount',
      );
      return (vietPhrase: vpCount, luatNhan: lnCount, names: namesCount);
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  Future<int> downloadCommunityVietPhrase({
    void Function(double? progress, String status)? onProgress,
  }) async {
    final res = await downloadQuickTranslatorPack(onProgress: onProgress);
    return res.vietPhrase;
  }

  Future<void> _downloadFirstValid(
    http.Client httpClient,
    List<String> urls,
    File dest, {
    required int minBytes,
    required String label,
    void Function(double? progress, String status)? onProgress,
  }) async {
    Object? lastErr;
    for (final url in urls) {
      try {
        onProgress?.call(0, 'Đang kết nối tải $label...');
        final res = await httpClient
            .send(http.Request('GET', Uri.parse(url)))
            .timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
        final total = res.contentLength ?? 0;
        var received = 0;
        final sink = dest.openWrite();
        try {
          await for (final chunk in res.stream) {
            sink.add(chunk);
            received += chunk.length;
            final mb = (received / (1024 * 1024)).toStringAsFixed(1);
            onProgress?.call(
              total > 0 ? (received / total).clamp(0.0, 1.0) : null,
              'Đang tải $label ($mb MB)...',
            );
          }
        } finally {
          await sink.close();
        }
        if (await dest.length() >= minBytes) return;
      } catch (e) {
        lastErr = e;
      }
    }
    throw Exception('Không tải được $label: $lastErr');
  }

  Future<void> _safeDelete(File f) async {
    if (await f.exists()) {
      await f.delete().catchError((_) => f);
    }
  }

  Future<int> importVietPhraseFile(String inputPath) async {
    final count = await CompactPhraseDict.compileToSortedFile(
      inputPath,
      await _vietPhraseSortedPath(),
    );
    await _reloadVietPhrase();
    _revision++;
    return count;
  }

  Future<int> importCommunityNamesFile(String inputPath) async {
    final count = await CompactPhraseDict.compileToSortedFile(
      inputPath,
      await _communityNamesSortedPath(),
    );
    await _reloadCommunityNames();
    _revision++;
    return count;
  }

  Future<int> importPronounsFile(String inputPath) async {
    final count = await CompactPhraseDict.compileToSortedFile(
      inputPath,
      await _pronounsSortedPath(),
    );
    await _loadPronouns();
    _revision++;
    return count;
  }

  Future<int> importPhienAmFile(String inputPath) async {
    final bytes = await File(inputPath).readAsBytes();
    final raw = CompactPhraseDict.decodeTextBytes(bytes);
    final parsed = _parseKeyValMap(raw);
    if (parsed.isEmpty) throw const FormatException('File phiên âm trống');
    final dst = File(await _customPhienAmPath());
    await dst.parent.create(recursive: true);
    await dst.writeAsString(raw);
    _phienAm = parsed;
    _revision++;
    return parsed.length;
  }

  Future<int> importLuatNhanFile(String inputPath) async {
    final bytes = await File(inputPath).readAsBytes();
    final raw = CompactPhraseDict.decodeTextBytes(bytes);
    final engine = LuatNhanEngine.parse(raw);
    if (engine.ruleCount == 0) {
      throw const FormatException('Không đọc được mẫu Luật Nhân nào');
    }
    final dst = File(await _customLuatNhanPath());
    await dst.parent.create(recursive: true);
    await dst.writeAsString(raw);
    _luatNhan = engine;
    _revision++;
    return engine.ruleCount;
  }

  Future<int> downloadedBytes() async {
    try {
      final paths = [
        await _vietPhraseSortedPath(),
        await _communityNamesSortedPath(),
        await _pronounsSortedPath(),
        await _customPhienAmPath(),
        await _customLuatNhanPath(),
      ];
      var total = 0;
      for (final path in paths) {
        final f = File(path);
        if (await f.exists()) total += await f.length();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<void> removeDownloadedVietPhrase() async {
    await _safeDelete(File(await _vietPhraseSortedPath()));
    await _safeDelete(File(await _communityNamesSortedPath()));
    await _safeDelete(File(await _customLuatNhanPath()));
    await _safeDelete(File(await _pronounsSortedPath()));
    _vietPhrase = CompactPhraseDict.empty;
    _communityNames = CompactPhraseDict.empty;
    _vietPhraseBytes = 0;
    await _loadLuatNhan();
    await _loadPronouns();
    _revision++;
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
      final slash = v.indexOf(RegExp(r'[/¦]'));
      if (slash > 0) v = v.substring(0, slash).trim();
      if (v.isNotEmpty) out[k] = v;
    }
    return out;
  }
}
