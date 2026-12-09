import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/core/errors.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/core/providers.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/fetcher/chapter_prefetcher.dart';
import 'package:story_reader/fetcher/story_downloader.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/home/mini_player.dart';
import 'package:story_reader/library/library_screen.dart';
import 'package:story_reader/reader/reader_screen.dart';
import 'package:story_reader/reader/toc_screen.dart';
import 'package:story_reader/search/search_screen.dart';
import 'package:story_reader/sources/registry.dart';
import 'package:story_reader/tts/tts_player.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

class _NoopWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

class _NoopAudioPlayer extends AudioPlayerPlatform {
  _NoopAudioPlayer(super.id);
  final events = StreamController<PlaybackEventMessage>.broadcast(sync: true);

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: const Duration(seconds: 1),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
    return LoadResponse(duration: const Duration(seconds: 1));
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();

  @override
  Future<SeekResponse> seek(SeekRequest request) async => SeekResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async =>
      DisposeResponse();
}

class _NoopJustAudio extends JustAudioPlatform {
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      _NoopAudioPlayer(request.id);

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async => DisposePlayerResponse();
}

class _MemDb extends AppDb {
  final settings = <String, String>{};
  final library = <Map<String, dynamic>>[];
  final tocs = <String, List<ChapterRef>>{};
  final cache = <String, ChapterContent>{};
  final opened = <String>{};
  final pinned = <String>{};
  final positions = <String, double>{};

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<List<Map<String, dynamic>>> getLibrary() async => List.of(library);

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
    library.removeWhere(
      (r) => sameChapterUrl(r['story_url'] as String?, storyUrl),
    );
    library.insert(0, {
      'story_url': storyUrl,
      'title': title,
      'cover_url': coverUrl,
      'last_chapter_url': lastChapterUrl,
      'latest_chapter_url': null,
      'latest_chapter_title': null,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  @override
  Future<void> setLatestChapter(
    String storyUrl,
    String url,
    String title,
  ) async {
    for (var i = 0; i < library.length; i++) {
      if (sameChapterUrl(library[i]['story_url'] as String?, storyUrl)) {
        library[i] = {
          ...library[i],
          'latest_chapter_url': url,
          'latest_chapter_title': title,
        };
      }
    }
  }

  @override
  Future<void> removeFromLibrary(String storyUrl) async {
    library.removeWhere(
      (r) => sameChapterUrl(r['story_url'] as String?, storyUrl),
    );
  }

  @override
  Future<List<ChapterRef>> getToc(String storyUrl) async =>
      tocs[storyUrl] ?? const [];

  @override
  Future<Map<String, int>> tocCountByStory() async => {
    for (final e in tocs.entries) normalizeChapterUrl(e.key): e.value.length,
  };

  @override
  Future<bool> saveTocUnlessShorter(String storyUrl, NovelInfo info) async {
    if (!info.tocComplete || info.chapters.isEmpty) return false;
    tocs[storyUrl] = info.chapters;
    return true;
  }

  @override
  Future<ChapterContent?> getCachedChapter(String url) async => cache[url];

  @override
  Future<Set<String>> getCachedChapterUrls() async => cache.keys.toSet();

  @override
  Future<Set<String>> openedChapterUrls() async => Set.of(opened);

  @override
  Future<void> pinChapter(String url) async {
    pinned.add(url);
  }

  @override
  Future<ChapterContent> fillNav(ChapterContent c) async => c;

  @override
  Future<void> cacheChapter(
    ChapterContent c, {
    bool touchFetchedAt = true,
  }) async {
    cache[c.url] = c;
  }

  @override
  Future<ChapterContent> fixWords(ChapterContent c, {String? storyUrl}) async =>
      c;

  @override
  Future<void> touchLibrary(String storyUrl, String chapterUrl) async {}

  @override
  Future<double?> getPosition(String url) async => positions[url];

  @override
  Future<void> savePosition(String url, double offset) async {
    positions[url] = offset;
  }

  @override
  Future<int?> chapterFetchedAt(String url) async => null;

  @override
  Future<int> webCacheCount() async => 0;

  @override
  Future<int> pinnedWebCount() async => 0;
}

class _StubFetcher extends WebFetcher {
  @override
  Future<List<SearchResult>> searchStories(
    String query,
    SourceAdapter a,
  ) async {
    return [
      SearchResult(title: 'Kiếm Lai', url: 'https://${a.domain}/kiem-lai'),
    ];
  }

  @override
  Future<NovelInfo> fetchStory(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    return NovelInfo(
      title: 'Kiếm Lai',
      chapters: [
        ChapterRef(title: 'Chương 1', url: '$url/chuong-1'),
        ChapterRef(title: 'Chương 2', url: '$url/chuong-2'),
      ],
    );
  }

  @override
  Future<ChapterContent> fetchChapter(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    return ChapterContent(
      url: url,
      title: 'Chương 1: Mở đầu',
      paragraphs: const ['Đoạn văn đầu tiên.', 'Đoạn văn thứ hai.'],
    );
  }
}

class _FakeTts extends ChangeNotifier implements TtsPlayer {
  @override
  ChapterContent? chapter;
  @override
  bool playing = false;
  @override
  bool loading = false;
  @override
  bool synthesizing = false;
  @override
  String? lastError;
  @override
  String? storyTitle;
  @override
  String? get readingStoryUrl => null;
  @override
  DateTime? sleepAt;
  @override
  bool sleepAfterChapter = false;
  @override
  bool get hasSleepTimer => sleepAt != null || sleepAfterChapter;
  @override
  double rate = 1.0;
  @override
  double pitch = 1.0;
  @override
  bool keepScreenOn = false;
  @override
  List<Map<String, String>> voices = [];
  @override
  Map<String, String>? currentVoice;
  @override
  List<SpeakChunk> chunks = [];
  @override
  int get currentParaIndex => 0;
  @override
  SpeakChunk? get currentChunk => null;
  @override
  List<Map<String, String>> get viVoices => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoopPrefetcher implements ChapterPrefetcher {
  @override
  Future<void> prefetch(String? startUrl) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Onboarding & SourceRegistry.syncOnStartup', () {
    test('lần đầu mở app tự cài nguồn thường, bỏ qua nguồn 18+', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        late final List<int> body;
        if (req.uri.path == '/index.json') {
          body = utf8.encode(
            jsonEncode({
              'sources': [
                {
                  'id': 'normal',
                  'name': 'Nguồn Thường',
                  'domain': 'normal.test',
                  'version': 1,
                  'minAppVersion': '0.0.0',
                  'url': 'http://127.0.0.1:${server.port}/normal.json',
                  'adult': false,
                },
                {
                  'id': 'adult18',
                  'name': 'Nguồn 18+',
                  'domain': 'adult.test',
                  'version': 1,
                  'minAppVersion': '0.0.0',
                  'url': 'http://127.0.0.1:${server.port}/adult.json',
                  'adult': true,
                },
              ],
            }),
          );
        } else {
          final domain = req.uri.path.contains('adult')
              ? 'adult.test'
              : 'normal.test';
          body = utf8.encode(
            jsonEncode({
              'domain': domain,
              'version': 1,
              'selectors': {'content': '#c'},
            }),
          );
        }
        req.response.headers.contentType = ContentType.json;
        req.response.contentLength = body.length;
        req.response.add(body);
        await req.response.close();
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/package_info'),
            (call) async => {
              'appName': 'Story Reader',
              'packageName': 'dev.storyreader.story_reader',
              'version': '1.0.74',
              'buildNumber': '75',
            },
          );

      final db = AppDb(fileName: 'ux_seed_startup_test.db');
      await db.setSetting('installedAdapters', '');
      await db.setSetting(SourceRegistry.defaultSeededKey, '');
      await db.setSetting(
        'registryUrl',
        'http://127.0.0.1:${server.port}/index.json',
      );
      final repo = AdapterRepository([]);
      final reg = SourceRegistry(db, repo);

      final first = await reg.syncOnStartup();
      expect(first.installed, 1);
      expect(repo.forUrl('https://normal.test/x'), isNotNull);
      expect(repo.forUrl('https://adult.test/x'), isNull);
      expect(await db.getSetting(SourceRegistry.defaultSeededKey), '1');

      // Người dùng chủ động xoá hết nguồn sau đó: lần mở sau không tự cài đè lại.
      await reg.uninstall('normal.test');
      expect(repo.all, isEmpty);
      final second = await reg.syncOnStartup();
      expect(second.installed, 0);
      expect(repo.all, isEmpty);
    });
  });

  group('friendlyError', () {
    test(
      'không chỉ dẫn bấm Mở WebView / Thử lại khi ở ngữ cảnh không có nút',
      () {
        expect(
          friendlyError(ChallengeException()),
          isNot(contains('Bấm "Mở WebView"')),
        );
        expect(
          friendlyError(ChallengeException(), interactive: true),
          contains('Bấm "Mở WebView"'),
        );
        expect(
          friendlyError(EmptyExtractException(), interactive: true),
          contains('đổi giao diện'),
        );
      },
    );

    test('dịch FormatException của jsonDecode và FileSystemException sang tiếng Việt', () {
      expect(
        friendlyError(
          const FormatException('Unexpected character (at character 1)'),
        ),
        'Định dạng dữ liệu hoặc file không hợp lệ.',
      );
      expect(
        friendlyError(const FileSystemException('Cannot open file', '/tmp/a')),
        contains('Không đọc hoặc ghi được file'),
      );
    });
  });

  group('Tìm kiếm & Lưu thư viện đồng nhất', () {
    testWidgets(
      'mở truyện từ Tìm kiếm tự động lưu vào Thư viện và có nút Mục lục',
      (tester) async {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('story_reader/volume_keys'),
          (call) async => null,
        );
        final db = _MemDb();
        final repo = AdapterRepository([
          SourceAdapter.fromJson({
            'domain': 'a.test',
            'searchUrl': 'https://a.test/s?q={query}',
            'selectors': {'content': '#c'},
          }),
        ]);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDbProvider.overrideWithValue(db),
              adapterRepoProvider.overrideWithValue(repo),
              webFetcherProvider.overrideWithValue(_StubFetcher()),
              ttsPlayerProvider.overrideWithValue(_FakeTts()),
              chapterPrefetcherProvider.overrideWithValue(_NoopPrefetcher()),
            ],
            child: MaterialApp(
              navigatorObservers: [routeObserver],
              home: const SearchScreen(),
            ),
          ),
        );
        await tester.enterText(find.byType(TextField), 'kiem lai');
        await tester.tap(find.text('Tìm'));
        await tester.pumpAndSettle();

        expect(find.byTooltip('Chọn chương (Mục lục)'), findsOneWidget);
        await tester.tap(find.text('Kiếm Lai'));
        await tester.pumpAndSettle();

        // Đã vào màn đọc và truyện đã tự nằm trong Thư viện.
        expect(await db.isInLibrary('https://a.test/kiem-lai'), isTrue);
        expect(find.textContaining('Kiếm Lai · Chương 1/2'), findsOneWidget);
        expect(find.byTooltip('Cỡ chữ & giao diện'), findsOneWidget);
      },
    );
  });

  group('Thư viện: an toàn nút Xoá & cảnh báo sách local', () {
    testWidgets(
      'thẻ Thư viện không còn nút Xoá lộ thiên, xoá sách local có cảnh báo mất file',
      (tester) async {
        final db = _MemDb()
          ..library.add({
            'story_url': 'book:local1',
            'title': 'Sách Quý',
            'cover_url': null,
            'last_chapter_url': 'book:local1:0',
            'latest_chapter_url': null,
            'latest_chapter_title': null,
            'updated_at': 1,
          });
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDbProvider.overrideWithValue(db),
              adapterRepoProvider.overrideWithValue(AdapterRepository([])),
              ttsPlayerProvider.overrideWithValue(_FakeTts()),
            ],
            child: const MaterialApp(home: LibraryScreen(active: true)),
          ),
        );
        await tester.pumpAndSettle();

        // Mặt tiền thẻ có Nghe tiếp và Tuỳ chọn, không còn icon delete lộ thiên.
        expect(find.byIcon(Icons.delete_outline), findsNothing);
        expect(find.byTooltip('Nghe tiếp'), findsOneWidget);

        await tester.tap(find.byTooltip('Tuỳ chọn'));
        await tester.pumpAndSettle();
        expect(find.text('Mục lục'), findsOneWidget);
        await tester.tap(find.text('Xóa khỏi thư viện'));
        await tester.pumpAndSettle();

        expect(find.text('Xoá sách đã nhập?'), findsOneWidget);
        expect(
          find.textContaining('toàn bộ nội dung sách đã nhập'),
          findsOneWidget,
        );
      },
    );
  });

  group('Màn đọc: phím âm lượng tắt mặc định & phản hồi TTS synthesizing', () {
    testWidgets('mặc định phím âm lượng KHÔNG chiếm quyền lật trang', (
      tester,
    ) async {
      final enabledCalls = <bool>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('story_reader/volume_keys'),
        (call) async {
          if (call.method == 'setEnabled') {
            enabledCalls.add(call.arguments as bool);
          }
          return null;
        },
      );
      final db = _MemDb();
      const url = 'https://a.test/truyen/chuong-1';
      db.cache[url] = ChapterContent(
        url: url,
        title: 'Chương 1',
        paragraphs: List.generate(30, (i) => 'Đoạn văn số $i. ' * 6),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            adapterRepoProvider.overrideWithValue(AdapterRepository([])),
            ttsPlayerProvider.overrideWithValue(_FakeTts()),
            chapterPrefetcherProvider.overrideWithValue(_NoopPrefetcher()),
          ],
          child: MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ReaderScreen(url: url),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(enabledCalls.where((v) => v == true), isEmpty);
    });

    test('TtsPlayer bật cờ synthesizing trong lúc chờ tạo file WAV', () async {
      JustAudioPlatform.instance = _NoopJustAudio();
      WakelockPlusPlatformInterface.instance = _NoopWakelock();
      final synthGate = Completer<int>();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (
        call,
      ) async {
        if (call.method == 'synthesizeToFile') {
          final res = await synthGate.future;
          if (res == 1) {
            Future<void>.microtask(() {
              for (final m in ['synth.onStart', 'synth.onComplete']) {
                messenger.handlePlatformMessage(
                  'flutter_tts',
                  const StandardMethodCodec().encodeMethodCall(
                    MethodCall(m, true),
                  ),
                  (_) {},
                );
              }
            });
          }
          return res;
        }
        return 1;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => Directory.systemTemp.path,
      );

      final db = _MemDb();
      final fetcher = WebFetcher();
      final repo = AdapterRepository([]);
      final player = TtsPlayer(
        db: db,
        fetcher: fetcher,
        adapters: repo,
        prefetcher: ChapterPrefetcher(db: db, fetcher: fetcher, adapters: repo),
      );
      addTearDown(player.dispose);

      await player.start(
        ChapterContent(
          url: 'https://a.test/c/1',
          title: 'Chương 1',
          paragraphs: const ['Xin chào.'],
        ),
      );
      expect(player.playing, isTrue);
      expect(player.synthesizing, isTrue);

      synthGate.complete(1);
      for (var i = 0; i < 40 && player.synthesizing; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(player.synthesizing, isFalse);
    });

    testWidgets('MiniPlayer báo Đang tạo giọng đọc khi synthesizing', (
      tester,
    ) async {
      final tts = _FakeTts()
        ..chapter = ChapterContent(
          url: 'https://a.test/c/1',
          title: 'Chương 9',
          paragraphs: const ['Alo.'],
        )
        ..storyTitle = 'Truyện Hay'
        ..playing = true
        ..synthesizing = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [ttsPlayerProvider.overrideWithValue(tts)],
          child: const MaterialApp(home: Scaffold(body: MiniPlayer())),
        ),
      );
      expect(find.textContaining('Đang tạo giọng đọc…'), findsOneWidget);
    });
  });

  group('Mục lục & Tải chương nền', () {
    test(
      'StoryDownloader.start hỗ trợ tải gói N chương từ chương hiện tại',
      () async {
        StoryDownloader.dismiss();
        final db = _MemDb();
        const story = 'https://a.test/truyen';
        db.tocs[story] = [
          for (var i = 1; i <= 10; i++)
            ChapterRef(title: 'Chương $i', url: '$story/chuong-$i'),
        ];
        final repo = AdapterRepository([
          SourceAdapter.fromJson({
            'domain': 'a.test',
            'selectors': {'content': '#c'},
          }),
        ]);
        final ok = await StoryDownloader.start(
          db: db,
          fetcher: _StubFetcher(),
          adapters: repo,
          storyUrl: story,
          fromChapterUrl: '$story/chuong-4',
          maxCount: 3,
          gap: Duration.zero,
        );
        expect(ok, isTrue);
        expect(
          db.cache.keys,
          containsAll([
            '$story/chuong-4',
            '$story/chuong-5',
            '$story/chuong-6',
          ]),
        );
        expect(db.cache.keys, isNot(contains('$story/chuong-7')));
        expect(StoryDownloader.state.value?.message, 'Đã tải 3 chương');
        StoryDownloader.dismiss();
      },
    );

    testWidgets(
      'Mục lục hiện đồng thời cả dấu Đã đọc và Đã tải sẵn, lấy tên truyện từ Thư viện',
      (tester) async {
        const story = 'https://a.test/truyen';
        const ch1 = '$story/chuong-1';
        final db = _MemDb()
          ..library.add({
            'story_url': story,
            'title': 'Phàm Nhân Tu Tiên',
            'last_chapter_url': '$story/chuong-2',
            'updated_at': 1,
          })
          ..tocs[story] = [
            ChapterRef(title: 'Chương 1', url: ch1),
            ChapterRef(title: 'Chương 2', url: '$story/chuong-2'),
          ]
          ..cache[ch1] = ChapterContent(
            url: ch1,
            title: 'Chương 1',
            paragraphs: const ['Nội dung'],
          )
          ..opened.add(ch1);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDbProvider.overrideWithValue(db),
              adapterRepoProvider.overrideWithValue(AdapterRepository([])),
              webFetcherProvider.overrideWithValue(_StubFetcher()),
            ],
            child: const MaterialApp(
              home: TocScreen(
                storyUrl: story,
                currentChapterUrl: '$story/chuong-2',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Phàm Nhân Tu Tiên'), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
        expect(find.byIcon(Icons.offline_pin), findsOneWidget);
      },
    );
  });
}
