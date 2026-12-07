import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/core/providers.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/data/backup.dart';
import 'package:story_reader/fetcher/story_downloader.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/library/library_checker.dart';
import 'package:story_reader/local/local_book.dart';
import 'package:story_reader/reader/toc_screen.dart';
import 'package:story_reader/search/search_screen.dart';
import 'package:story_reader/sources/registry.dart';
import 'package:story_reader/update/app_updater.dart';

class _RetryTocFetcher extends WebFetcher {
  bool fail = true;

  @override
  Future<NovelInfo> fetchStory(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    if (fail) throw const SocketException('Mất mạng');
    return NovelInfo(
      title: 'Truyện thử',
      chapters: [
        ChapterRef(title: 'Chương 1', url: '$url/c1'),
        ChapterRef(title: 'Chương 2', url: '$url/c2'),
      ],
    );
  }
}

class _SearchMockFetcher extends WebFetcher {
  @override
  Future<List<SearchResult>> searchStories(
    String query,
    SourceAdapter a,
  ) async {
    return [
      SearchResult(title: 'Kiếm Đế', url: 'https://x.test/truyen/kiem-de'),
    ];
  }
}

class _FailOnceStoryFetcher extends WebFetcher {
  @override
  Future<NovelInfo> fetchStory(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    throw const SocketException('Mất mạng');
  }
}

class _SlowChapterFetcher extends WebFetcher {
  final completer = Completer<void>();

  @override
  Future<ChapterContent> fetchChapter(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    await completer.future;
    return ChapterContent(url: url, title: 't', paragraphs: const ['nội dung']);
  }
}

class _MemDb extends AppDb {
  final settings = <String, String>{};
  final library = <Map<String, dynamic>>[];
  final tocs = <String, List<ChapterRef>>{};

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<List<Map<String, dynamic>>> getLibrary() async => library;

  @override
  Future<bool> isInLibrary(String storyUrl) async =>
      library.any((r) => sameChapterUrl(r['story_url'] as String?, storyUrl));

  @override
  Future<void> upsertLibrary({
    required String storyUrl,
    required String title,
    String? coverUrl,
    String? lastChapterUrl,
  }) async {
    final i = library.indexWhere(
      (r) => sameChapterUrl(r['story_url'] as String?, storyUrl),
    );
    final oldLast = i >= 0 ? library[i]['last_chapter_url'] as String? : null;
    final row = {
      'story_url': storyUrl,
      'title': title,
      'cover_url': coverUrl,
      'last_chapter_url': lastChapterUrl ?? oldLast,
    };
    if (i >= 0) {
      library[i] = row;
    } else {
      library.add(row);
    }
  }

  @override
  Future<List<ChapterRef>> getToc(String storyUrl) async =>
      tocs[storyUrl] ?? const [];

  @override
  Future<void> saveStoryInfo(
    String storyUrl,
    NovelInfo info, {
    String? lastChapterUrl,
  }) async {
    tocs[storyUrl] = info.chapters;
  }

  @override
  Future<Set<String>> getCachedChapterUrls() async => const {};

  @override
  Future<Set<String>> openedChapterUrls() async => const {};
}

class _ApkMockClient extends http.BaseClient {
  final List<int> bytes;
  _ApkMockClient(this.bytes);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.value(bytes),
        200,
        contentLength: bytes.length,
      );
}

/// Tạo file ZIP không nén (STORE) tối thiểu để test LocalBook.epub thật qua epubx.
Uint8List _buildStoredZip(Map<String, String> files) {
  int crc32(List<int> data) {
    var crc = 0xFFFFFFFF;
    for (final b in data) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
      }
    }
    return crc ^ 0xFFFFFFFF;
  }

  void writeU16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
  void writeU32(BytesBuilder b, int v) =>
      b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);

  final out = BytesBuilder();
  final central = BytesBuilder();
  var count = 0;
  for (final e in files.entries) {
    final nameBytes = utf8.encode(e.key);
    final data = utf8.encode(e.value);
    final crc = crc32(data);
    final offset = out.length;

    writeU32(out, 0x04034B50);
    writeU16(out, 20);
    writeU16(out, 0);
    writeU16(out, 0);
    writeU16(out, 0);
    writeU16(out, 0);
    writeU32(out, crc);
    writeU32(out, data.length);
    writeU32(out, data.length);
    writeU16(out, nameBytes.length);
    writeU16(out, 0);
    out.add(nameBytes);
    out.add(data);

    writeU32(central, 0x02014B50);
    writeU16(central, 20);
    writeU16(central, 20);
    writeU16(central, 0);
    writeU16(central, 0);
    writeU16(central, 0);
    writeU16(central, 0);
    writeU32(central, crc);
    writeU32(central, data.length);
    writeU32(central, data.length);
    writeU16(central, nameBytes.length);
    writeU16(central, 0);
    writeU16(central, 0);
    writeU16(central, 0);
    writeU16(central, 0);
    writeU32(central, 0);
    writeU32(central, offset);
    central.add(nameBytes);
    count++;
  }
  final cdOffset = out.length;
  final cdBytes = central.takeBytes();
  out.add(cdBytes);
  writeU32(out, 0x06054B50);
  writeU16(out, 0);
  writeU16(out, 0);
  writeU16(out, count);
  writeU16(out, count);
  writeU32(out, cdBytes.length);
  writeU32(out, cdOffset);
  writeU16(out, 0);
  return out.takeBytes();
}

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppDb> freshDb(String name) async {
    final path = p.join(await getDatabasesPath(), name);
    if (await databaseFactory.databaseExists(path)) {
      await databaseFactory.deleteDatabase(path);
    }
    return AppDb(fileName: name);
  }

  test(
    'Bug #1: upsertLibrary giữ last_chapter_url cũ nếu truyền null',
    () async {
      final db = await freshDb('test_bug1_upsert.db');
      const story = 'https://x.test/truyen';
      await db.upsertLibrary(
        storyUrl: story,
        title: 'Truyện',
        lastChapterUrl: '$story/chuong-50',
      );
      await db.upsertLibrary(storyUrl: story, title: 'Truyện');
      final row = (await db.getLibrary()).single;
      expect(row['last_chapter_url'], '$story/chuong-50');
      await (await db.database).close();
    },
  );

  testWidgets('Bug #1: bấm lưu lại ở Tìm kiếm không làm mất tiến độ đọc', (
    tester,
  ) async {
    final db = _MemDb();
    const story = 'https://x.test/truyen/kiem-de';
    await db.upsertLibrary(
      storyUrl: story,
      title: 'Kiếm Đế',
      lastChapterUrl: '$story/chuong-120',
    );
    final repo = AdapterRepository([
      SourceAdapter(
        domain: 'x.test',
        version: 1,
        selectors: const {},
        removeSelectors: const [],
        textCleanup: const [],
        searchUrl: 'https://x.test/tim?q={query}',
      ),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          adapterRepoProvider.overrideWithValue(repo),
          webFetcherProvider.overrideWithValue(_SearchMockFetcher()),
        ],
        child: const MaterialApp(home: SearchScreen(active: true)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'kiem');
    await tester.tap(find.text('Tìm'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Đã trong thư viện'));
    await tester.pumpAndSettle();

    expect(find.text('Đã nằm trong thư viện'), findsOneWidget);
    final row = (await db.getLibrary()).single;
    expect(row['last_chapter_url'], '$story/chuong-120');
  });

  testWidgets(
    'Bug #2: TocScreen bấm Thử lại sau lỗi mạng hiện danh sách chương',
    (tester) async {
      final db = _MemDb();
      final fetcher = _RetryTocFetcher();
      final repo = AdapterRepository([
        SourceAdapter(
          domain: 'x.test',
          version: 1,
          selectors: const {},
          removeSelectors: const [],
          textCleanup: const [],
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            adapterRepoProvider.overrideWithValue(repo),
            webFetcherProvider.overrideWithValue(fetcher),
          ],
          child: const MaterialApp(
            home: TocScreen(storyUrl: 'https://x.test/truyen'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Thử lại'), findsOneWidget);

      fetcher.fail = false;
      await tester.tap(find.text('Thử lại'));
      await tester.pumpAndSettle();

      expect(find.text('Thử lại'), findsNothing);
      expect(find.text('Chương 1'), findsOneWidget);
      expect(find.text('Chương 2'), findsOneWidget);
    },
  );

  testWidgets(
    'Bug #3: quay lại app sau khi mở trình cài APK không tự bật lại vòng lặp',
    (tester) async {
      final db = _MemDb();
      final dir = Directory.systemTemp.createTempSync('bug3_apk');
      addTearDown(() => dir.deleteSync(recursive: true));
      final apkBytes = <int>[0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4];
      AppUpdater.debugHttpClientFactory = () => _ApkMockClient(apkBytes);
      addTearDown(() => AppUpdater.debugHttpClientFactory = null);

      var installCalls = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('story_reader/updater'),
        (call) async {
          switch (call.method) {
            case 'canInstallApks':
              return true;
            case 'installApk':
              installCalls++;
              return true;
          }
          return null;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => dir.path,
      );

      final update = UpdateInfo(
        version: '9.9.9',
        changelog: 'Mới',
        url: 'https://example.com/app.apk',
        directApk: true,
        expectedSize: apkBytes.length,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () =>
                    AppUpdater.showUpdateDialog(ctx, db: db, update: update),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Tải về & cài đặt'));
      await tester.pump();
      for (var i = 0; i < 30 && installCalls == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      expect(installCalls, 1);

      await tester.runAsync(() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        installCalls,
        1,
        reason: 'không được tự mở lại installApk khi Huỷ',
      );
    },
  );

  test('Bug #4: EPUB giữ tên chương TOC không anchor và không nuốt chương trước anchor đầu', () async {
    final bytes = _buildStoredZip({
      'mimetype': 'application/epub+zip',
      'META-INF/container.xml': '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
      'OEBPS/content.opf': '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="id" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Sách Thử</dc:title>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="c1"/>
    <itemref idref="c2"/>
  </spine>
</package>''',
      'OEBPS/toc.ncx': '''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="id"/></head>
  <docTitle><text>Sách Thử</text></docTitle>
  <navMap>
    <navPoint id="n1" playOrder="1">
      <navLabel><text>Khởi đầu</text></navLabel>
      <content src="ch1.xhtml"/>
    </navPoint>
    <navPoint id="n2" playOrder="2">
      <navLabel><text>Đoạn hai có neo</text></navLabel>
      <content src="ch2.xhtml#sec2"/>
    </navPoint>
  </navMap>
</ncx>''',
      'OEBPS/ch1.xhtml':
          '<html><body><p>Nội dung chương đầu tiên.</p></body></html>',
      'OEBPS/ch2.xhtml': '<html><body><p>Đoạn mở trước neo.</p><h2 id="sec2">Tiêu đề 2</h2><p>Nội dung sau neo.</p></body></html>',
    });

    final book = await LocalBook.epub(bytes, 'fallback');
    expect(book.title, 'Sách Thử');
    expect(book.chapters.map((c) => c.title).toList(), [
      'Khởi đầu',
      'Phần 2',
      'Đoạn hai có neo',
    ]);
    expect(book.chapters[1].paragraphs, ['Đoạn mở trước neo.']);
    expect(book.chapters[2].paragraphs, ['Tiêu đề 2', 'Nội dung sau neo.']);
  });

  test(
    'Bug #5: phục hồi sao lưu ghép sửa từ, nguồn và giữ tiến độ mới hơn',
    () async {
      final oldDb = await freshDb('test_bug5_old.db');
      const story = 'https://x.test/truyen';
      await oldDb.upsertLibrary(
        storyUrl: story,
        title: 'Truyện',
        lastChapterUrl: '$story/c1',
      );
      await oldDb.setWordFixes([const WordFix('cu', 'cũ')]);
      await oldDb.setSetting(
        'installedAdapters',
        jsonEncode({
          'srcA': {'domain': 'a.test', 'version': 1},
        }),
      );
      await oldDb.setSetting('adapterNames', jsonEncode({'a.test': 'A cũ'}));
      final backupData = await DataBackup(oldDb).export();
      await (await oldDb.database).close();

      final curDb = await freshDb('test_bug5_cur.db');
      await curDb.upsertLibrary(
        storyUrl: story,
        title: 'Truyện',
        lastChapterUrl: '$story/c50',
      );
      await curDb.setWordFixes([const WordFix('moi', 'mới')]);
      await curDb.setSetting(
        'installedAdapters',
        jsonEncode({
          'srcB': {'domain': 'b.test', 'version': 1},
        }),
      );
      await curDb.setSetting('adapterNames', jsonEncode({'b.test': 'Nguồn B'}));

      await DataBackup(curDb).import(backupData);

      final fixes = await curDb.getWordFixes();
      expect(fixes.map((f) => f.from), containsAll(['moi', 'cu']));
      final adapters = SourceRegistry.readSaved(
        await curDb.getSetting('installedAdapters'),
      );
      expect(adapters.keys, containsAll(['srcA', 'srcB']));
      final names = jsonDecode(await curDb.getSetting('adapterNames') ?? '{}');
      expect(names, {'a.test': 'A cũ', 'b.test': 'Nguồn B'});
      final row = (await curDb.getLibrary()).single;
      expect(row['last_chapter_url'], '$story/c50');
      await (await curDb.database).close();
    },
  );

  test('Bug #7: removeFromLibrary xoá chương ghim và xoá lastUrl của truyện/sách đã xoá', () async {
    final db = await freshDb('test_bug7_remove.db');
    const story = 'https://x.test/truyen-xoa';
    await db.upsertLibrary(
      storyUrl: story,
      title: 'Truyện xoá',
      lastChapterUrl: '$story/c1',
    );
    await db.saveToc(story, [ChapterRef(title: 'C1', url: '$story/c1')]);
    await db.cacheChapter(
      ChapterContent(url: '$story/c1', title: 'C1', paragraphs: const ['abc']),
    );
    await db.pinChapter('$story/c1');
    await db.setSetting('lastUrl', '$story/c1');
    await db.setSetting('lastTitle', 'Truyện xoá');

    await db.removeFromLibrary(story);
    expect(await db.pinnedWebCount(), 0);
    expect(await db.getSetting('lastUrl'), '');
    expect(await db.getSetting('lastTitle'), '');
    await (await db.database).close();
  });

  test(
    'Bug #8: StoryDownloader gọi onStarted lúc bắt đầu và chặn gọi đúp',
    () async {
      StoryDownloader.dismiss();
      final db = await freshDb('test_bug8_dl.db');
      const story = 'https://x.test/truyen-dl';
      await db.saveToc(story, [ChapterRef(title: 'C1', url: '$story/c1')]);
      final repo = AdapterRepository([
        SourceAdapter(
          domain: 'x.test',
          version: 1,
          selectors: const {},
          removeSelectors: const [],
          textCleanup: const [],
        ),
      ]);
      final fetcher = _SlowChapterFetcher();

      var startedCalls = 0;
      final fut1 = StoryDownloader.start(
        db: db,
        fetcher: fetcher,
        adapters: repo,
        storyUrl: story,
        gap: Duration.zero,
        onStarted: () => startedCalls++,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(startedCalls, 1);
      expect(StoryDownloader.running, isTrue);

      final ok2 = await StoryDownloader.start(
        db: db,
        fetcher: fetcher,
        adapters: repo,
        storyUrl: story,
        gap: Duration.zero,
      );
      expect(ok2, isFalse);

      fetcher.completer.complete();
      await fut1;
      StoryDownloader.dismiss();
      await (await db.database).close();
    },
  );

  test('Bug #9: gỡ nguồn 18+ vẫn giữ domain trong danh sách 18+', () async {
    final db = await freshDb('test_bug9_adult.db');
    final repo = AdapterRepository([
      SourceAdapter(
        domain: 'adult.test',
        version: 1,
        selectors: const {},
        removeSelectors: const [],
        textCleanup: const [],
      ),
    ]);
    await db.setSetting(
      SourceRegistry.adultDomainsKey,
      jsonEncode(['adult.test']),
    );

    await SourceRegistry(db, repo).uninstall('adult.test');
    expect(repo.all, isEmpty);
    expect(await SourceRegistry.adultDomains(db), contains('adult.test'));
    await (await db.database).close();
  });

  test(
    'Bug #15: MOBI hỏng ném FormatException và stripMobiTrailing cắt byte phụ',
    () {
      // Tạo header PDB giả với offset bản ghi 1 vượt quá độ dài file.
      final bad = Uint8List(94);
      bad.setRange(60, 68, 'BOOKMOBI'.codeUnits);
      bad[76] = 0;
      bad[77] = 2; // recCount = 2
      bad[78 + 3] = 94; // start[0] = 94
      bad[78 + 8 + 2] = 0x10; // start[1] = 4096 (> 94)
      expect(() => LocalBook.mobi(bad, 'bad', 'MOBI'), throwsFormatException);

      // Bit 1 bật + trailing length 2 byte (VWI 0x82 = size 2).
      final rec = Uint8List.fromList([65, 66, 67, 0x00, 0x82]);
      expect(LocalBook.stripMobiTrailing(rec, 2), [65, 66, 67]);
    },
  );

  test(
    'Bug #16: maxTocPage bỏ qua href sai cú pháp thay vì lỗi cả mục lục',
    () {
      final doc = html_parser.parse(
        '<a href="http://[broken">Lỗi</a>'
        '<a href="https://x.test/truyen/trang-12/">12</a>',
      );
      final maxPage = WebFetcher.maxTocPage(
        doc,
        'https://x.test/truyen/trang-{page}/',
        'truyen',
        Uri.parse('https://x.test/truyen/'),
      );
      expect(maxPage, 12);
    },
  );

  test(
    'Bug #19: LibraryCheckResult.succeeded là 0 khi mọi truyện đều lỗi mạng',
    () async {
      final db = await freshDb('test_bug19_check.db');
      const story = 'https://x.test/truyen-loi';
      await db.upsertLibrary(
        storyUrl: story,
        title: 'Truyện lỗi',
        lastChapterUrl: '$story/c1',
      );
      final repo = AdapterRepository([
        SourceAdapter(
          domain: 'x.test',
          version: 1,
          selectors: const {},
          removeSelectors: const [],
          textCleanup: const [],
        ),
      ]);
      final res = await LibraryChecker.check(
        db: db,
        fetcher: _FailOnceStoryFetcher(),
        repo: repo,
        gap: Duration.zero,
        items: [
          {
            'story_url': story,
            'title': 'Truyện lỗi',
            'last_chapter_url': '$story/c1',
          },
        ],
      );
      expect(res.succeeded, 0);
      expect(res.warns, hasLength(1));
      await (await db.database).close();
    },
  );
}
