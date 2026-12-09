import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import '../adapters/adapter_repository.dart';
import '../core/models.dart';
import '../data/app_db.dart';
import 'builtin_chinese_sources.dart';

class SourceEntry {
  final String id;
  final String name;
  final String domain;
  final int version;
  final String minAppVersion;
  final String url;
  final bool adult;

  SourceEntry({
    required this.id,
    required this.name,
    required this.domain,
    required this.version,
    required this.minAppVersion,
    required this.url,
    this.adult = false,
  });

  factory SourceEntry.fromJson(Map<String, dynamic> j) => SourceEntry(
    id: j['id'] as String,
    name: j['name'] as String? ?? j['id'] as String,
    domain: j['domain'] as String,
    version: (j['version'] as num?)?.toInt() ?? 1,
    minAppVersion: j['minAppVersion'] as String? ?? '0.0.0',
    url: j['url'] as String,
    adult: j['adult'] as bool? ?? false,
  );
}

class SourceRegistry {
  final AppDb db;
  final AdapterRepository adapters;

  SourceRegistry(this.db, this.adapters);

  // Adapter cài từ bản cũ chưa có searchUrl: app seed sẵn cấu hình tìm kiếm
  // cho nguồn chính thức để bản cập nhật app là tìm được ngay, không bắt
  // người dùng cài lại nguồn. Adapter remote định nghĩa searchUrl sẽ thắng.
  static const _builtinSearch = <String, Map<String, dynamic>>{
    'truyendich.us': {
      'searchUrl': 'https://truyendich.us/tim-kiem?q={query}',
      'selectors': {
        'searchList': "a[href^='/doc-truyen/']",
        'searchTitle': 'h3',
      },
    },
    'vi.wikisource.org': {
      'searchUrl': 'https://vi.wikisource.org/w/index.php?title=Special:Search&search={query}&fulltext=1',
      'selectors': {
        'searchList': 'ul.mw-search-results li.mw-search-result',
        'searchTitle': '.mw-search-result-heading a',
      },
    },
  };

  static SourceAdapter withBuiltinSearch(SourceAdapter a) {
    if (a.searchUrl != null) return a;
    final b = _builtinSearch[a.domain];
    if (b == null) return a;
    return a.withSearch(
      b['searchUrl'] as String,
      Map<String, String>.from(b['selectors'] as Map),
    );
  }

  static const defaultIndexUrl =
      'https://raw.githubusercontent.com/thanhson251189/story-reader-sources/main/sources/index.json';

  /// Domain nguồn 18+ đã biết (lưu từ index lúc tải/cài nguồn) — cần cho bộ
  /// lọc ẩn nội dung khi app mở offline, lúc đó không có index để đọc.
  static const adultDomainsKey = 'adultDomains';
  static const hideAdultKey = 'hideAdult';
  static const defaultSeededKey = 'defaultSourcesSeeded';
  static const builtinCnSeededKey = 'builtinCnSourcesSeeded';

  /// Danh sách nguồn do bên phát hành app cung cấp. Bản cài mới luôn trỏ về
  /// index mặc định để màn Nguồn truyện có thứ để cài; máy đã lưu registryUrl
  /// riêng (bản cũ) vẫn dùng link đó.
  Future<String> indexUrl() async =>
      await db.getSetting('registryUrl') ?? defaultIndexUrl;

  Future<void> setIndexUrl(String url) => db.setSetting('registryUrl', url);

  Future<List<SourceEntry>> loadIndex({bool includeBuiltin = false}) async {
    final url = await indexUrl();
    if (url.isEmpty) {
      return includeBuiltin ? BuiltinChineseSources.entries : [];
    }
    String? raw;
    try {
      final res = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) raw = res.body;
    } catch (e) {
      debugPrint('Tải index nguồn lỗi $url: $e');
    }
    if (raw != null) {
      final entries = parseIndex(raw);
      if (entries != null) {
        // Chỉ ghi đè cache khi body đọc được: proxy chặn trả HTML mà đè mất
        // cache tốt thì lần mất mạng sau không còn danh sách nguồn nào.
        await db.setSetting('registryIndexCache', raw);
        await _saveAdultDomains(entries);
        return includeBuiltin ? _mergeBuiltin(entries) : entries;
      }
      raw = null;
    }
    final cached = await db.getSetting('registryIndexCache');
    final entries = cached == null
        ? const <SourceEntry>[]
        : (parseIndex(cached) ?? const <SourceEntry>[]);
    if (entries.isNotEmpty) await _saveAdultDomains(entries);
    return includeBuiltin ? _mergeBuiltin(entries) : entries;
  }

  static List<SourceEntry> _mergeBuiltin(List<SourceEntry> remote) {
    final domains = {for (final e in remote) e.domain};
    return [
      ...remote,
      for (final b in BuiltinChineseSources.entries)
        if (!domains.contains(b.domain)) b,
    ];
  }

  Future<void> _saveAdultDomains(List<SourceEntry> entries) async {
    final domains = {
      for (final e in entries)
        if (e.adult) e.domain.toLowerCase(),
    }.toList()..sort();
    final raw = jsonEncode(domains);
    if (await db.getSetting(adultDomainsKey) == raw) return;
    await db.setSetting(adultDomainsKey, raw);
  }

  static Future<Set<String>> adultDomains(AppDb db) async {
    final raw = await db.getSetting(adultDomainsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        return {
          for (final d in jsonDecode(raw) as List)
            if (d is String && d.isNotEmpty) d.toLowerCase(),
        };
      } catch (_) {
        // File hỏng: rơi xuống đọc index cache bên dưới.
      }
    }
    // Bản cũ chưa lưu riêng: đọc cờ adult từ cache index để bộ lọc có tác
    // dụng ngay cả khi chưa tải lại index.
    final out = <String>{};
    final entries =
        parseIndex(await db.getSetting('registryIndexCache') ?? '') ??
        const <SourceEntry>[];
    for (final e in entries) {
      if (e.adult) out.add(e.domain.toLowerCase());
    }
    return out;
  }

  static Future<bool> hideAdultEnabled(AppDb db) async =>
      (await db.getSetting(hideAdultKey) ?? '0') == '1';

  /// [host] (hoặc domain adapter) có thuộc nguồn 18+ không. So cả subdomain
  /// vì adapter khai domain gốc còn link truyện có thể nằm ở www/m.
  static bool isAdultHost(String? host, Set<String> adultDomains) {
    if (host == null || host.isEmpty) return false;
    final h = host.toLowerCase();
    return adultDomains.any((d) => h == d || h.endsWith('.$d'));
  }

  static bool isAdultStory(
    String storyUrl,
    Set<String> adultDomains,
    AdapterRepository adapters,
  ) {
    final domain =
        adapters.forUrl(storyUrl)?.domain ?? Uri.tryParse(storyUrl)?.host ?? '';
    return isAdultHost(domain, adultDomains);
  }

  /// Body JSON danh sách nguồn → danh sách entry; hỏng thì trả null thay vì
  /// ném (người gọi chỉ cần thấy "không tải được danh sách" là đủ).
  /// Tên dễ đọc: bản người dùng đổi tên thắng tên trong danh sách nguồn.
  /// Không có cả hai thì nơi gọi hiện tên miền.
  static Map<String, String> namesFromCache(
    String? indexCache,
    Map<String, String> overrides,
  ) {
    final fromIndex = <String, String>{};
    if (indexCache != null && indexCache.isNotEmpty) {
      for (final e in parseIndex(indexCache) ?? const <SourceEntry>[]) {
        final n = e.name.trim();
        if (n.isNotEmpty) fromIndex[e.domain] = n;
      }
    }
    return {...fromIndex, ...overrides};
  }

  static String labelFor(String domain, Map<String, String> names) {
    final n = names[domain]?.trim();
    if (n == null || n.isEmpty) return domain;
    return n;
  }

  static String displayName(SourceEntry e, Map<String, String> names) {
    final n = names[e.domain]?.trim();
    return (n == null || n.isEmpty) ? e.name.trim() : n;
  }

  // Bỏ dấu tiếng Việt để sắp xếp theo tên: so codepoint thì "Đam Mỹ" rơi sau
  // "Z" và mọi tên có dấu xếp lộn xộn.
  static const _foldGroups = {
    'a': 'áàảãạăắằẳẵặâấầẩẫậ',
    'e': 'éèẻẽẹêếềểễệ',
    'i': 'íìỉĩị',
    'o': 'óòỏõọôốồổỗộơớờởỡợ',
    'u': 'úùủũụưứừửữự',
    'y': 'ýỳỷỹỵ',
    'd': 'đ',
  };

  static String foldName(String s) {
    var t = s.toLowerCase();
    _foldGroups.forEach((plain, chars) {
      for (final c in chars.split('')) {
        t = t.replaceAll(c, plain);
      }
    });
    return t;
  }

  /// Nguồn đã cài lên trước, mỗi nhóm xếp theo tên hiển thị (bỏ dấu).
  static List<SourceEntry> sortedForDisplay(
    Iterable<SourceEntry> entries,
    Map<String, String> names,
    AdapterRepository adapters,
  ) {
    final list = List.of(entries);
    final keys = {
      for (final e in list) e.domain: foldName(displayName(e, names)),
    };
    final installed = {
      for (final e in list) e.domain: installedIn(adapters, e.domain) != null,
    };
    list.sort((a, b) {
      final ai = installed[a.domain]!;
      final bi = installed[b.domain]!;
      if (ai != bi) return ai ? -1 : 1;
      final d = keys[a.domain]!.compareTo(keys[b.domain]!);
      return d != 0 ? d : a.domain.compareTo(b.domain);
    });
    return list;
  }

  static List<SourceEntry>? parseIndex(String raw) {
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return (j['sources'] as List? ?? [])
          .map((e) => SourceEntry.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return null;
    }
  }

  Future<String> appVersion() async =>
      (await PackageInfo.fromPlatform()).version;

  static int compareVersions(String a, String b) {
    final pa = a.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final pb = b.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final d = (i < pa.length ? pa[i] : 0) - (i < pb.length ? pb[i] : 0);
      if (d != 0) return d;
    }
    return 0;
  }

  SourceAdapter? installed(String domain) => installedIn(adapters, domain);

  static SourceAdapter? installedIn(AdapterRepository adapters, String domain) {
    for (final a in adapters.all) {
      if (a.domain == domain) return a;
    }
    return null;
  }

  static List<SourceEntry> pendingUpdates(
    List<SourceEntry> entries,
    AdapterRepository adapters,
    String appVersion,
  ) => entries.where((e) {
    final inst = installedIn(adapters, e.domain);
    return inst != null &&
        e.version > inst.version &&
        compareVersions(e.minAppVersion, appVersion) <= 0;
  }).toList();

  Future<Map<String, String>> nameOverrides() async => Map<String, String>.from(
    jsonDecode(await db.getSetting('adapterNames') ?? '{}') as Map,
  );

  Future<void> setName(String domain, String name) async {
    final names = await nameOverrides();
    names[domain] = name;
    await db.setSetting('adapterNames', jsonEncode(names));
  }

  static Map<String, dynamic> savedWithout(
    Map<String, dynamic> saved,
    String domain,
  ) => Map.fromEntries(
    saved.entries.where((e) => (e.value as Map)['domain'] != domain),
  );

  /// Đọc bản đồ adapter đã cài từ settings; dữ liệu hỏng (JSON sai) trả về
  /// rỗng thay vì ném — restoreInstalled chạy trước runApp, ném ở đây là app
  /// không bao giờ mở lại được cho tới khi người dùng xoá dữ liệu. Map trả
  /// về phải chỉnh sửa được: install() ghi thêm nguồn mới vào nó.
  static Map<String, dynamic> readSaved(String? raw) {
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  Future<void> uninstall(String domain) async {
    final saved = readSaved(await db.getSetting('installedAdapters'));
    await db.setSetting(
      'installedAdapters',
      jsonEncode(savedWithout(saved, domain)),
    );
    final names = await nameOverrides();
    if (names.remove(domain) != null) {
      await db.setSetting('adapterNames', jsonEncode(names));
    }
    // Giữ nguyên domain trong adultDomains để truyện đã lưu từ nguồn 18+ vẫn bị
    // ẩn khi bật "Ẩn nguồn 18+", kể cả sau khi gỡ adapter.
    adapters.remove(domain);
  }

  Future<void> _setAdultDomain(String domain, bool adult) async {
    final domains = await adultDomains(db);
    final changed = adult
        ? domains.add(domain.toLowerCase())
        : domains.remove(domain.toLowerCase());
    if (!changed) return;
    await db.setSetting(adultDomainsKey, jsonEncode(domains.toList()..sort()));
  }

  Future<void> install(SourceEntry e) async {
    final Map<String, dynamic> json;
    if (e.url.startsWith(BuiltinChineseSources.schemePrefix)) {
      final builtin = BuiltinChineseSources.jsonById(e.id);
      if (builtin == null) {
        throw Exception('Không tìm thấy cấu hình nguồn tích hợp ${e.id}');
      }
      json = Map<String, dynamic>.from(builtin);
    } else {
      final res = await http
          .get(Uri.parse(e.url))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      json = jsonDecode(res.body) as Map<String, dynamic>;
    }
    adapters.mergeRemote([withBuiltinSearch(SourceAdapter.fromJson(json))]);
    final saved = readSaved(await db.getSetting('installedAdapters'));
    saved[e.id] = json;
    await db.setSetting('installedAdapters', jsonEncode(saved));
    await _setAdultDomain(e.domain, e.adult);
  }

  /// Chạy ngầm lúc mở app: tải index (có cache dự phòng). Nếu bản cài mới chưa
  /// từng cài nguồn mặc định và chưa có nguồn nào thì tự cài sẵn các nguồn
  /// thường (bỏ 18+ và nguồn đòi app mới hơn) để người mới dùng được ngay;
  /// nếu đã có nguồn thì tự cập nhật các nguồn có bản mới.
  Future<({int installed, int updated})> syncOnStartup() async {
    final useBuiltin = (await indexUrl()) == defaultIndexUrl;
    final entries = await loadIndex(includeBuiltin: useBuiltin);
    if (entries.isEmpty) return (installed: 0, updated: 0);
    String version;
    try {
      version = await appVersion();
    } catch (_) {
      version = '999.0.0';
    }
    final seeded = (await db.getSetting(defaultSeededKey)) == '1';
    if (!seeded && adapters.all.isEmpty) {
      final targets = entries.where(
        (e) =>
            !e.adult &&
            installed(e.domain) == null &&
            compareVersions(e.minAppVersion, version) <= 0,
      );
      var ok = 0;
      for (final e in targets) {
        try {
          await install(e);
          ok++;
        } catch (err) {
          debugPrint('Tự cài nguồn mặc định ${e.domain} lỗi: $err');
        }
      }
      if (ok > 0) await db.setSetting(defaultSeededKey, '1');
      if (useBuiltin && ok > 0) await db.setSetting(builtinCnSeededKey, '1');
      return (installed: ok, updated: 0);
    }
    if (!seeded && adapters.all.isNotEmpty) {
      await db.setSetting(defaultSeededKey, '1');
    }
    final updates = pendingUpdates(entries, adapters, version);
    var ok = 0;
    for (final e in updates) {
      try {
        await install(e);
        ok++;
      } catch (err) {
        debugPrint('Cập nhật nguồn ${e.domain} lỗi: $err');
      }
    }
    var cnAdded = 0;
    if (useBuiltin && (await db.getSetting(builtinCnSeededKey)) != '1') {
      for (final e in BuiltinChineseSources.entries) {
        if (installed(e.domain) != null) continue;
        try {
          await install(e);
          cnAdded++;
        } catch (err) {
          debugPrint('Cài nguồn Trung ${e.domain} lỗi: $err');
        }
      }
      await db.setSetting(builtinCnSeededKey, '1');
    }
    return (installed: cnAdded, updated: ok);
  }

  /// Cài một chạm tất cả nguồn thường (không 18+, tương thích phiên bản app)
  /// chưa có trong máy — dùng cho nút cài nhanh ở màn trống hoặc màn Nguồn.
  Future<({int installed, List<String> errors})> installDefaultSources() async {
    final entries = await loadIndex(includeBuiltin: true);
    if (entries.isEmpty) {
      return (
        installed: 0,
        errors: ['Chưa tải được danh sách nguồn. Kiểm tra mạng rồi thử lại.'],
      );
    }
    String version;
    try {
      version = await appVersion();
    } catch (_) {
      version = '999.0.0';
    }
    final targets = entries
        .where(
          (e) =>
              !e.adult &&
              installed(e.domain) == null &&
              compareVersions(e.minAppVersion, version) <= 0,
        )
        .toList();
    var ok = 0;
    final errs = <String>[];
    for (final e in targets) {
      try {
        await install(e);
        ok++;
      } catch (err) {
        errs.add('${e.name}: $err');
      }
    }
    if (ok > 0) await db.setSetting(defaultSeededKey, '1');
    return (installed: ok, errors: errs);
  }

  Future<int> autoUpdateInstalled() async => (await syncOnStartup()).updated;

  static Future<void> restoreInstalled(
    AppDb db,
    AdapterRepository adapters,
  ) async {
    final saved = readSaved(await db.getSetting('installedAdapters'));
    final loaded = <SourceAdapter>[];
    for (final e in saved.values) {
      try {
        loaded.add(
          withBuiltinSearch(
            SourceAdapter.fromJson(Map<String, dynamic>.from(e as Map)),
          ),
        );
      } catch (_) {
        // Một nguồn hỏng không được chặn các nguồn lành còn lại.
      }
    }
    adapters.mergeRemote(loaded);
  }
}
