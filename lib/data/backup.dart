import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/models.dart';
import '../sources/registry.dart';
import 'app_db.dart';

/// Sao lưu / phục hồi dữ liệu người dùng ra một file JSON: thư viện, mục
/// lục, vị trí đọc, cài đặt và nội dung sách đã nhập trong máy. Cache chương
/// web không sao lưu vì tải lại được; sách đã nhập thì phải có trong file —
/// mất file gốc là không đọc lại được.
class DataBackup {
  final AppDb db;
  DataBackup(this.db);

  // v2 (app 1.0.73): bảng có cột norm_*. Bản cũ từ chối file v2 thay vì
  // chèn cột lạ vào bảng cũ; bản mới vẫn đọc được file v1 và tự tính norm.
  static const backupVersion = 2;

  static bool isSensitiveSetting(String key) =>
      key.startsWith('translateApiKey');

  Future<Map<String, dynamic>> export() async {
    final d = await db.database;
    final settings = await d.query('settings');
    return {
      'app': 'story-reader',
      'backupVersion': backupVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'settings': [
        for (final s in settings)
          if (s['key'] is String && !isSensitiveSetting(s['key'] as String)) s,
      ],
      'library': await d.query('library'),
      'toc': await d.query('toc'),
      'positions': await d.query('positions'),
      'bookmarks': await d.query('bookmarks'),
      'glossary': await d.query('glossary'),
      'bookCache': await d.query('chapter_cache', where: "url LIKE 'book:%'"),
    };
  }

  /// Ghép dữ liệu từ file vào dữ liệu hiện có (không xoá phần khác).
  /// Bản cài nguồn truyện đưa vào settings sẽ được nạp lại bằng
  /// SourceRegistry.restoreInstalled bởi nơi gọi hàm này.
  Future<void> import(Map<String, dynamic> data) async {
    if (data['app'] != 'story-reader') {
      throw FormatException('Đây không phải file sao lưu của Story Reader');
    }
    final v = data['backupVersion'];
    if (v is! int || v > backupVersion) {
      throw FormatException(
        'File sao lưu từ bản mới hơn, app này chưa đọc được',
      );
    }
    // Parse trước khi mở transaction để file lỗi không ghi dở dang DB.
    final chapters = <ChapterContent>[];
    for (final r in (data['bookCache'] as List? ?? [])) {
      final m = Map<String, dynamic>.from(r as Map);
      final url = m['url'] as String?;
      final content = m['content'] as String?;
      if (url == null || content == null) continue;
      chapters.add(
        ChapterContent(
          url: url,
          title: m['title'] as String? ?? '',
          paragraphs: List<String>.from(jsonDecode(content) as List),
          nextUrl: m['next_url'] as String?,
          prevUrl: m['prev_url'] as String?,
        ),
      );
    }

    final d = await db.database;
    await d.transaction((txn) async {
      await _mergeSettings(txn, data['settings'] as List? ?? []);
      await _mergeLibrary(txn, data['library'] as List? ?? []);
      await _mergeToc(txn, data['toc'] as List? ?? []);
      await _mergePositions(txn, data['positions'] as List? ?? []);

      // Đánh dấu đoạn: bỏ id, dedupe theo (story, chapter, para) đã có UNIQUE —
      // trùng với đánh dấu hiện có thì bỏ qua, không đè created_at mới hơn.
      final batchBookmarks = txn.batch();
      for (final r in (data['bookmarks'] as List? ?? [])) {
        final m = Map<String, dynamic>.from(r as Map)..remove('id');
        final story = m['story_url'];
        if (story is String) m['norm_story'] = normalizeChapterUrl(story);
        batchBookmarks.insert(
          'bookmarks',
          m,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batchBookmarks.commit(noResult: true);

      final batchGlossary = txn.batch();
      for (final r in (data['glossary'] as List? ?? [])) {
        final m = Map<String, dynamic>.from(r as Map)..remove('id');
        final source = m['source'];
        final target = m['target'];
        if (source is! String ||
            source.isEmpty ||
            target is! String ||
            target.isEmpty) {
          continue;
        }
        final story = m['story_url'];
        m['norm_story'] = (story is String && story.isNotEmpty)
            ? normalizeChapterUrl(story)
            : '';
        batchGlossary.insert(
          'glossary',
          m,
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batchGlossary.commit(noResult: true);

      await _mergeBookCache(txn, chapters);
    });
    if (chapters.isNotEmpty) await db.pruneChapterCache();
  }

  Future<void> _mergeSettings(Transaction txn, List<dynamic> rows) async {
    final existing = <String, String>{};
    for (final r in await txn.query('settings')) {
      final k = r['key'];
      final val = r['value'];
      if (k is String && val is String) existing[k] = val;
    }
    final batch = txn.batch();
    for (final r in rows) {
      final m = Map<String, dynamic>.from(r as Map);
      final key = m['key'];
      final rawVal = m['value'];
      if (key is! String || rawVal == null) continue;
      if (isSensitiveSetting(key)) continue;
      final incoming = '$rawVal';
      final merged = switch (key) {
        AppDb.wordFixesKey => _mergeWordFixes(existing[key], incoming),
        AppDb.storyStatusesKey => _mergeStoryStatuses(existing[key], incoming),
        AppDb.ttsPositionsKey => _mergeTtsPositions(existing[key], incoming),
        'installedAdapters' => _mergeAdapters(existing[key], incoming),
        'adapterNames' => _mergeNames(existing[key], incoming),
        SourceRegistry.adultDomainsKey => _mergeAdultDomains(
          existing[key],
          incoming,
        ),
        _ => incoming,
      };
      batch.insert('settings', {
        'key': key,
        'value': merged,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  String _mergeWordFixes(String? existingRaw, String incomingRaw) {
    List<WordFix> parse(String? raw) {
      if (raw == null || raw.isEmpty) return const [];
      try {
        final list = jsonDecode(raw) as List;
        return [for (final e in list) ?AppDb.parseWordFix(e)];
      } catch (_) {
        return const [];
      }
    }

    final merged = [...parse(existingRaw)];
    for (final f in parse(incomingRaw)) {
      final dup = merged.any(
        (e) => e.from == f.from && e.sameScope(f.storyUrl),
      );
      if (!dup) merged.add(f);
    }
    return jsonEncode([
      for (final f in merged)
        if (f.storyUrl == null) [f.from, f.to] else [f.from, f.to, f.storyUrl],
    ]);
  }

  String _mergeAdapters(String? existingRaw, String incomingRaw) {
    final current = SourceRegistry.readSaved(existingRaw);
    final incoming = SourceRegistry.readSaved(incomingRaw);
    final byDomain = <String, (String key, int version)>{};
    current.forEach((k, v) {
      if (v is Map && v['domain'] is String) {
        final ver = (v['version'] as num?)?.toInt() ?? 1;
        byDomain[v['domain'] as String] = (k, ver);
      }
    });
    incoming.forEach((k, v) {
      if (v is! Map || v['domain'] is! String) return;
      final domain = v['domain'] as String;
      final ver = (v['version'] as num?)?.toInt() ?? 1;
      final old = byDomain[domain];
      if (old == null || ver > old.$2) {
        if (old != null && old.$1 != k) current.remove(old.$1);
        current[k] = v;
      }
    });
    return jsonEncode(current);
  }

  String _mergeNames(String? existingRaw, String incomingRaw) {
    Map<String, String> parse(String? raw) {
      if (raw == null || raw.isEmpty) return {};
      try {
        return Map<String, String>.from(jsonDecode(raw) as Map);
      } catch (_) {
        return {};
      }
    }

    return jsonEncode({...parse(incomingRaw), ...parse(existingRaw)});
  }

  String _mergeAdultDomains(String? existingRaw, String incomingRaw) {
    Set<String> parse(String? raw) {
      if (raw == null || raw.isEmpty) return {};
      try {
        return {
          for (final d in jsonDecode(raw) as List)
            if (d is String && d.isNotEmpty) d.toLowerCase(),
        };
      } catch (_) {
        return {};
      }
    }

    final union = {...parse(existingRaw), ...parse(incomingRaw)}.toList()
      ..sort();
    return jsonEncode(union);
  }

  String _mergeStoryStatuses(String? existingRaw, String incomingRaw) {
    final merged = {
      ...AppDb.parseStoryStatuses(incomingRaw),
      ...AppDb.parseStoryStatuses(existingRaw),
    };
    return jsonEncode(merged);
  }

  String _mergeTtsPositions(String? existingRaw, String incomingRaw) {
    final merged = {
      ...AppDb.parseTtsPositions(incomingRaw),
      ...AppDb.parseTtsPositions(existingRaw),
    };
    return jsonEncode(merged);
  }

  Future<void> _mergeLibrary(Transaction txn, List<dynamic> rows) async {
    final existingByNorm = <String, Map<String, Object?>>{};
    for (final r in await txn.query('library')) {
      final story = r['story_url'] as String?;
      if (story == null) continue;
      final norm = (r['norm_story'] as String?) ?? normalizeChapterUrl(story);
      existingByNorm[norm] = r;
    }
    final batch = txn.batch();
    for (final r in rows) {
      final m = Map<String, dynamic>.from(r as Map);
      final story = m['story_url'];
      if (story is! String || story.isEmpty) continue;
      final norm = normalizeChapterUrl(story);
      m['norm_story'] = norm;
      final cur = existingByNorm[norm];
      if (cur == null) {
        batch.insert(
          'library',
          m,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        continue;
      }
      final curUpdated = (cur['updated_at'] as num?)?.toInt() ?? 0;
      final inUpdated = (m['updated_at'] as num?)?.toInt() ?? 0;
      final key = cur['story_url'] as String;
      if (curUpdated >= inUpdated) {
        // Máy hiện tại mới hơn: giữ tiến độ đọc, chỉ điền thông tin còn thiếu.
        batch.update(
          'library',
          {
            'cover_url': cur['cover_url'] ?? m['cover_url'],
            'latest_chapter_url':
                cur['latest_chapter_url'] ?? m['latest_chapter_url'],
            'latest_chapter_title':
                cur['latest_chapter_title'] ?? m['latest_chapter_title'],
          },
          where: 'story_url = ?',
          whereArgs: [key],
        );
      } else {
        m['story_url'] = key;
        m['cover_url'] = m['cover_url'] ?? cur['cover_url'];
        m['latest_chapter_url'] =
            m['latest_chapter_url'] ?? cur['latest_chapter_url'];
        m['latest_chapter_title'] =
            m['latest_chapter_title'] ?? cur['latest_chapter_title'];
        batch.insert(
          'library',
          m,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    await batch.commit(noResult: true);
  }

  Future<void> _mergeToc(Transaction txn, List<dynamic> rows) async {
    final byNorm = <String, List<Map<String, dynamic>>>{};
    for (final r in rows) {
      final m = Map<String, dynamic>.from(r as Map);
      final story = m['story_url'];
      final chapter = m['chapter_url'];
      if (story is! String || chapter is! String) continue;
      final normStory = normalizeChapterUrl(story);
      m['norm_story'] = normStory;
      m['norm_url'] = normalizeChapterUrl(chapter);
      byNorm.putIfAbsent(normStory, () => []).add(m);
    }
    if (byNorm.isEmpty) return;

    final countRows = await txn.rawQuery(
      'SELECT norm_story, MIN(story_url) AS story_url, COUNT(*) AS n '
      'FROM toc WHERE norm_story IS NOT NULL GROUP BY norm_story',
    );
    final existingCount = <String, (String storyUrl, int count)>{};
    for (final r in countRows) {
      final norm = r['norm_story'];
      final story = r['story_url'];
      final n = (r['n'] as num?)?.toInt() ?? 0;
      if (norm is String && story is String) existingCount[norm] = (story, n);
    }

    final batch = txn.batch();
    byNorm.forEach((norm, list) {
      final cur = existingCount[norm];
      if (cur != null && cur.$2 >= list.length) return;
      final key = cur?.$1 ?? (list.first['story_url'] as String);
      batch.delete('toc', where: 'norm_story = ?', whereArgs: [norm]);
      for (final m in list) {
        m['story_url'] = key;
        batch.insert('toc', m, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    await batch.commit(noResult: true);
  }

  Future<void> _mergePositions(Transaction txn, List<dynamic> rows) async {
    final existingByNorm = <String, (String url, int updatedAt)>{};
    for (final r in await txn.query(
      'positions',
      columns: ['url', 'norm_url', 'updated_at'],
    )) {
      final url = r['url'] as String?;
      if (url == null) continue;
      final norm = (r['norm_url'] as String?) ?? normalizeChapterUrl(url);
      final at = (r['updated_at'] as num?)?.toInt() ?? 0;
      final prev = existingByNorm[norm];
      if (prev == null || at > prev.$2) existingByNorm[norm] = (url, at);
    }
    final batch = txn.batch();
    for (final r in rows) {
      final m = Map<String, dynamic>.from(r as Map);
      final url = m['url'];
      if (url is! String || url.isEmpty) continue;
      final norm = normalizeChapterUrl(url);
      m['norm_url'] = norm;
      final cur = existingByNorm[norm];
      final inUpdated = (m['updated_at'] as num?)?.toInt() ?? 0;
      if (cur != null && cur.$2 >= inUpdated) continue;
      if (cur != null) m['url'] = cur.$1;
      batch.insert(
        'positions',
        m,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> _mergeBookCache(
    Transaction txn,
    List<ChapterContent> chapters,
  ) async {
    if (chapters.isEmpty) return;
    final pinnedUrls = <String>{};
    final fetchedAt = <String, int>{};
    final urls = chapters.map((c) => c.url).toList();
    for (var i = 0; i < urls.length; i += 500) {
      final end = i + 500 > urls.length ? urls.length : i + 500;
      final chunk = urls.sublist(i, end);
      final ph = List.filled(chunk.length, '?').join(',');
      final rows = await txn.query(
        'chapter_cache',
        columns: ['url', 'pinned', 'fetched_at'],
        where: 'url IN ($ph)',
        whereArgs: chunk,
      );
      for (final r in rows) {
        final u = r['url'] as String;
        if (r['pinned'] == 1) pinnedUrls.add(u);
        final at = r['fetched_at'];
        if (at is int) fetchedAt[u] = at;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = txn.batch();
    for (final c in chapters) {
      batch.insert('chapter_cache', {
        'url': c.url,
        'norm_url': normalizeChapterUrl(c.url),
        'norm_story': normalizeChapterUrl(storyUrlFromChapter(c.url)),
        'title': c.title,
        'content': jsonEncode(c.paragraphs),
        'next_url': c.nextUrl,
        'prev_url': c.prevUrl,
        'fetched_at': fetchedAt[c.url] ?? now,
        'pinned': pinnedUrls.contains(c.url) ? 1 : 0,
        'opened_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }
}
