import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/core/providers.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/data/backup.dart';
import 'package:story_reader/fetcher/chapter_prefetcher.dart';
import 'package:story_reader/fetcher/story_downloader.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/library/library_checker.dart';
import 'package:story_reader/library/library_screen.dart';
import 'package:story_reader/reader/reader_screen.dart';
import 'package:story_reader/settings/settings_screen.dart';
import 'package:story_reader/settings/storage_screen.dart';
import 'package:story_reader/translate/ai_translator.dart';
import 'package:story_reader/translate/compact_phrase_dict.dart';
import 'package:story_reader/translate/dict_manager.dart';
import 'package:story_reader/translate/glossary.dart';
import 'package:story_reader/translate/local_mt_models.dart';
import 'package:story_reader/translate/reader_translate_sheet.dart';
import 'package:story_reader/translate/translation_service.dart';
import 'package:story_reader/translate/translation_settings_screen.dart';
import 'package:story_reader/tts/tts_player.dart';
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

class _NoopWakelock extends WakelockPlusPlatformInterface {
  @override
  Future<void> toggle({required bool enable}) async {}

  @override
  Future<bool> get enabled async => false;
}

class _StubAudioPlayer extends AudioPlayerPlatform {
  _StubAudioPlayer(super.id);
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

  void complete() {
    events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.completed,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: const Duration(seconds: 1),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
  }
}

class _StubJustAudio extends JustAudioPlatform {
  final players = <_StubAudioPlayer>[];

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final p = _StubAudioPlayer(request.id);
    players.add(p);
    return p;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async => DisposePlayerResponse();
}

class _MemLocalMtManager extends LocalMtManager {
  @override
  Future<bool> isInstalled(LocalMtPack pack) async => false;

  @override
  Future<int> installedBytes(LocalMtPack pack) async => 0;

  @override
  Future<LocalMtPack?> firstInstalledPack() async => null;
}

class _MemDictManager extends DictManager {
  _MemDictManager()
    : super(
        phienAmOverride: const {'韩': 'hàn', '立': 'lập', '修': 'tu', '仙': 'tiên'},
        coreOverride: CompactPhraseDict.fromMap({'修仙': 'tu tiên'}),
      );

  @override
  Future<int> downloadedBytes() async => 0;
}

class _MemDb extends AppDb {
  final settings = <String, String>{};
  final library = <Map<String, dynamic>>[];
  final tocs = <String, List<ChapterRef>>{};
  final cache = <String, ChapterContent>{};
  final pinned = <String>{};
  final positions = <String, double>{};
  final wordFixes = <WordFix>[];
  final translations =
      <
        String,
        ({String title, List<String> paragraphs, String? model, int updatedAt})
      >{};
  int clearedCount = 0;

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
  Future<List<ChapterRef>> getToc(String storyUrl) async =>
      tocs[storyUrl] ?? const [];

  @override
  Future<Map<String, int>> tocCountByStory() async => {
    for (final e in tocs.entries) normalizeChapterUrl(e.key): e.value.length,
  };

  @override
  Future<ChapterContent?> getCachedChapter(String url) async => cache[url];

  @override
  Future<void> cacheChapter(
    ChapterContent c, {
    bool touchFetchedAt = true,
  }) async {
    cache[c.url] = c;
  }

  @override
  Future<void> pinChapter(String url) async {
    pinned.add(url);
  }

  @override
  Future<ChapterContent> fillNav(ChapterContent c) async => c;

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
  Future<List<WordFix>> getWordFixes() async => wordFixes;

  @override
  Future<ChapterContent> fixWords(ChapterContent c, {String? storyUrl}) async =>
      c;

  @override
  Future<int> webCacheCount() async => cache.length;

  @override
  Future<int> pinnedWebCount() async => pinned.length;

  @override
  Future<void> clearWebCache() async {
    clearedCount++;
    cache.removeWhere((k, _) => !k.startsWith('book:') && !pinned.contains(k));
  }

  @override
  Future<int> glossaryCount() async => 0;

  @override
  Future<List<GlossaryEntry>> getGlossary({
    String? storyUrl,
    bool includeGlobal = true,
  }) async => const [];

  @override
  Future<
    ({String title, List<String> paragraphs, String? model, int updatedAt})?
  >
  getCachedTranslation(String url, {String engine = 'ai'}) async =>
      translations['$engine:${normalizeChapterUrl(url)}'];

  @override
  Future<void> saveTranslation(
    String url, {
    required String engine,
    required String title,
    required List<String> paragraphs,
    String? model,
  }) async {
    translations['$engine:${normalizeChapterUrl(url)}'] = (
      title: title,
      paragraphs: paragraphs,
      model: model,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class _FakeTts extends ChangeNotifier implements TtsPlayer {
  String? playedUrl;
  int? playedPara;
  bool sleepAfter = false;
  double _rate = 1.0;
  double _pitch = 1.0;

  @override
  ChapterContent? chapter;
  @override
  ChapterContent? rawChapter;
  @override
  String? get readingStoryUrl => null;
  @override
  bool playing = false;
  @override
  bool loading = false;
  @override
  bool synthesizing = false;
  @override
  String? lastError;
  @override
  DateTime? sleepAt;
  @override
  bool get sleepAfterChapter => sleepAfter;
  @override
  set sleepAfterChapter(bool v) => sleepAfter = v;
  @override
  bool get hasSleepTimer => sleepAt != null || sleepAfter;
  @override
  double get rate => _rate;
  @override
  set rate(double v) => _rate = v;
  @override
  double get pitch => _pitch;
  @override
  set pitch(double v) => _pitch = v;
  @override
  bool keepScreenOn = false;
  @override
  List<Map<String, String>> voices = const [];
  @override
  Map<String, String>? currentVoice;
  @override
  List<SpeakChunk> chunks = const [];
  @override
  int get currentParaIndex => 0;
  @override
  SpeakChunk? get currentChunk => null;
  @override
  List<Map<String, String>> get viVoices => const [];

  @override
  Future<bool> playChapter(
    String url, {
    String? storyUrl,
    String? storyTitle,
    int paraIndex = 0,
  }) async {
    playedUrl = url;
    playedPara = paraIndex;
    return true;
  }

  @override
  Future<void> setRate(double v) async {
    _rate = v;
    notifyListeners();
  }

  @override
  Future<void> setPitch(double v) async {
    _pitch = v;
    notifyListeners();
  }

  @override
  void setSleepAfterChapter() {
    sleepAfter = true;
    notifyListeners();
  }

  @override
  void cancelSleepTimer() {
    sleepAt = null;
    sleepAfter = false;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoopPrefetcher implements ChapterPrefetcher {
  @override
  Future<void> prefetch(String? startUrl) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubFetcher extends WebFetcher {
  @override
  Future<ChapterContent> fetchChapter(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async => ChapterContent(
    url: url,
    title: '第1章',
    paragraphs: const ['韩立开始修仙了，这是一个漫长的修仙之路，充满了未知与危险。'],
  );
}

class _ScriptStoryFetcher extends WebFetcher {
  final List<String> checkedUrls = [];

  @override
  Future<NovelInfo> fetchStory(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    checkedUrls.add(url);
    return NovelInfo(
      title: 'T',
      chapters: [
        ChapterRef(title: 'Chương 1', url: '$url/chuong-1'),
        ChapterRef(title: 'Chương 2', url: '$url/chuong-2'),
      ],
    );
  }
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

  TranslationService memTranslator(_MemDb db, {AiTranslator? ai}) =>
      TranslationService(
        db: db,
        dict: _MemDictManager(),
        ai: ai,
        localMtManager: _MemLocalMtManager(),
      );

  testWidgets('Ý 1: Cài đặt Dịch thu gọn nút kỹ thuật vào Tuỳ chọn nâng cao', (
    tester,
  ) async {
    final db = _MemDb();
    final svc = memTranslator(db);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          translationServiceProvider.overrideWithValue(svc),
        ],
        child: const MaterialApp(home: TranslationSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cách dịch mặc định'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Tuỳ chọn nâng cao'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Tuỳ chọn nâng cao'));
    await tester.pumpAndSettle();
    expect(find.text('Tuỳ chọn nâng cao'), findsOneWidget);
    expect(find.text('Nhập VietPhrase.txt'), findsNothing);
    expect(find.text('Lọc hư từ thừa (了, 着, 地, 得)'), findsNothing);

    await tester.tap(find.text('Tuỳ chọn nâng cao'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Nhập VietPhrase.txt'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Nhập VietPhrase.txt'), findsOneWidget);
    expect(find.text('Lọc hư từ thừa (了, 着, 地, 得)'), findsOneWidget);
  });

  testWidgets('Ý 3: Bấm Huỷ trong Dịch hàng loạt dừng ngay tiến trình', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = _MemDb();
    const story = 'https://cn.test/truyen';
    db.tocs[story] = [
      for (var i = 1; i <= 5; i++)
        ChapterRef(title: '第$i章', url: '$story/$i.html'),
    ];
    for (var i = 1; i <= 5; i++) {
      db.cache['$story/$i.html'] = ChapterContent(
        url: '$story/$i.html',
        title: '第$i章',
        paragraphs: const ['韩立开始修仙了，这是一个漫长的修仙之路，充满了未知与危险。'],
      );
    }
    await db.setSetting(TranslationService.keyApiGemini, 'K');

    final gate = Completer<void>();
    var calls = 0;
    final svc = memTranslator(
      db,
      ai: AiTranslator(
        client: MockClient((_) async {
          calls++;
          if (calls == 1) await gate.future;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {'text': '<<<TITLE>>> Chương\n<<<P0>>> Đã dịch.'},
                      ],
                    },
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          translationServiceProvider.overrideWithValue(svc),
          webFetcherProvider.overrideWithValue(_StubFetcher()),
          adapterRepoProvider.overrideWithValue(AdapterRepository([])),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showReaderTranslateSheet(
                  context,
                  ref: ref,
                  storyUrl: story,
                  storyTitle: 'Truyện CN',
                  originalChinese: db.cache['$story/1.html'],
                  engineUsed: 'convert',
                  aiModel: null,
                  bilingual: false,
                  currentChapterUrl: '$story/1.html',
                ),
                child: const Text('Mở dịch'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Mở dịch'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Dịch hàng loạt truyện này'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5 chương kế tiếp'));
    await tester.pump();
    await tester.pump();
    expect(calls, 1);

    await tester.tap(find.text('Huỷ'));
    await tester.pump();
    expect(find.text('Đang dừng...'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.text('Đã dừng dịch hàng loạt'), findsOneWidget);
  });

  testWidgets(
    'Ý 4: Thẻ Đọc tiếp mở ReaderScreen giữ nguyên storyUrl và tên truyện',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('story_reader/volume_keys'),
        (call) async => null,
      );
      const story = 'https://nguon.test/bo-truyen';
      const ch = 'https://nguon.test/doc/chuong-42';
      final db = _MemDb()
        ..settings['lastUrl'] = ch
        ..settings['lastTitle'] = 'Phàm Nhân'
        ..library.add({
          'story_url': story,
          'title': 'Phàm Nhân',
          'cover_url': null,
          'last_chapter_url': ch,
          'latest_chapter_url': ch,
          'latest_chapter_title': 'Chương 42',
          'updated_at': 10,
        })
        ..tocs[story] = [
          for (var i = 1; i <= 50; i++)
            ChapterRef(
              title: 'Chương $i',
              url: 'https://nguon.test/doc/chuong-$i',
            ),
        ]
        ..cache[ch] = ChapterContent(
          url: ch,
          title: 'Chương 42: Luyện khí',
          paragraphs: const ['Nội dung chương 42.'],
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
            home: const LibraryScreen(active: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.history));
      await tester.pumpAndSettle();

      expect(find.textContaining('Phàm Nhân · Chương 42/50'), findsOneWidget);
      expect(find.text('Truyện chưa có trong Thư viện'), findsNothing);
    },
  );

  test(
    'Ý 5: StoryDownloader & prefetchAiIfNeeded báo rõ lỗi khi AI thất bại',
    () async {
      StoryDownloader.dismiss();
      final db = _MemDb();
      const story = 'https://cn.test/ai-fail';
      db.tocs[story] = [ChapterRef(title: '第1章', url: '$story/1.html')];
      db.cache['$story/1.html'] = ChapterContent(
        url: '$story/1.html',
        title: '第1章',
        paragraphs: const ['韩立开始修仙了，这是一个漫长的修仙之路，充满了未知与危险。'],
      );
      await db.setSetting(TranslationService.keyApiGemini, 'BAD_KEY');
      final svc = memTranslator(
        db,
        ai: AiTranslator(
          client: MockClient((_) async => http.Response('Unauthorized', 401)),
        ),
      );

      final err = await svc.prefetchAiIfNeeded(
        db.cache['$story/1.html']!,
        storyUrl: story,
        ignoreAheadLimit: true,
      );
      expect(err, isNotNull);

      await StoryDownloader.start(
        db: db,
        fetcher: _StubFetcher(),
        adapters: AdapterRepository([]),
        storyUrl: story,
        maxCount: 1,
        gap: Duration.zero,
        translator: svc,
        translateWithAi: true,
      );
      expect(
        StoryDownloader.state.value?.message,
        contains('chưa dịch AI được'),
      );
      StoryDownloader.dismiss();
    },
  );

  testWidgets('Ý 5: Màn đọc báo lỗi rõ khi dịch AI nền thất bại', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('story_reader/volume_keys'),
      (call) async => null,
    );
    final db = _MemDb()
      ..library.add({
        'story_url': 'https://cn.test/b',
        'title': 'Tu Tiên',
        'cover_url': null,
        'last_chapter_url': 'https://cn.test/b/1.html',
        'latest_chapter_url': null,
        'latest_chapter_title': null,
        'updated_at': 1,
      });
    const url = 'https://cn.test/b/1.html';
    db.cache[url] = ChapterContent(
      url: url,
      title: '第1章 修仙',
      paragraphs: const ['韩立开始修仙了，这是一个漫长的修仙之路，充满了未知与危险。'],
    );
    await db.setSetting(TranslationService.keyApiGemini, 'BAD_KEY');
    final svc = memTranslator(
      db,
      ai: AiTranslator(
        client: MockClient((_) async => http.Response('err', 429)),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          adapterRepoProvider.overrideWithValue(AdapterRepository([])),
          ttsPlayerProvider.overrideWithValue(_FakeTts()),
          chapterPrefetcherProvider.overrideWithValue(_NoopPrefetcher()),
          translationServiceProvider.overrideWithValue(svc),
        ],
        child: MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ReaderScreen(url: url, storyUrl: 'https://cn.test/b'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('Chưa dịch AI được'), findsOneWidget);
  });

  testWidgets('Ý 6: Màn đọc tách riêng Cài đặt đọc (Aa) và Cài đặt nghe', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('story_reader/volume_keys'),
      (call) async => null,
    );
    final db = _MemDb();
    const url = 'book:split:0';
    db.cache[url] = ChapterContent(
      url: url,
      title: 'Chương 1',
      paragraphs: const ['Nội dung chương một.'],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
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

    await tester.tap(find.byTooltip('Cỡ chữ & giao diện'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cỡ chữ:'), findsOneWidget);
    expect(find.textContaining('Giọng đọc:'), findsNothing);
    expect(find.textContaining('Dữ liệu tải sẵn:'), findsNothing);

    Navigator.of(tester.element(find.textContaining('Cỡ chữ:'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('reader-audio-settings')));
    await tester.pumpAndSettle();
    expect(find.text('Cài đặt nghe & giọng đọc'), findsOneWidget);
    expect(find.textContaining('Giọng đọc:'), findsOneWidget);
    expect(find.textContaining('Tốc độ đọc:'), findsOneWidget);
    expect(find.text('Hẹn giờ tắt'), findsOneWidget);
    expect(find.text('Hết chương'), findsOneWidget);
  });

  testWidgets(
    'Ý 7: Quản lý bộ nhớ nằm trong tab Cài đặt và xoá được chương tạm',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/package_info'),
        (call) async => {
          'appName': 'Story Reader',
          'packageName': 'dev.storyreader.story_reader',
          'version': '1.0.84',
          'buildNumber': '85',
          'buildSignature': '',
          'installerStore': null,
        },
      );
      final db = _MemDb();
      db.cache['https://a.test/1'] = ChapterContent(
        url: 'https://a.test/1',
        title: 'C1',
        paragraphs: const ['a'],
      );
      db.cache['https://a.test/2'] = ChapterContent(
        url: 'https://a.test/2',
        title: 'C2',
        paragraphs: const ['b'],
      );
      db.pinned.add('https://a.test/2');
      final svc = memTranslator(db);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            translationServiceProvider.overrideWithValue(svc),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Quản lý bộ nhớ & dữ liệu tải về'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Quản lý bộ nhớ & dữ liệu tải về'));
      await tester.pumpAndSettle();

      expect(find.byType(StorageScreen), findsOneWidget);
      expect(
        find.text('Chương web lưu tạm: 2 chương (1 đã ghim)'),
        findsOneWidget,
      );

      await tester.tap(find.text('Xoá tạm'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Xoá'));
      await tester.pumpAndSettle();

      expect(db.clearedCount, 1);
      expect(
        find.text('Chương web lưu tạm: 1 chương (1 đã ghim)'),
        findsOneWidget,
      );
    },
  );

  test('Ý 8 (DB): AppDb lưu và đọc đoạn nghe TTS theo URL chuẩn hoá', () async {
    final realDb = await freshDb('test_tts_para_persist.db');
    addTearDown(() async => (await realDb.database).close());

    await realDb.saveTtsPara('https://x.test/c/1/', 7);
    expect(await realDb.getTtsPara('https://x.test/c/1'), 7);
    await realDb.saveTtsPara('https://x.test/c/1', 0);
    expect(await realDb.getTtsPara('https://x.test/c/1'), 0);
  });

  testWidgets('Ý 8 (UI): LibraryScreen mở nghe đúng đoạn đã nghe dở', (
    tester,
  ) async {
    final memDb = _MemDb()
      ..library.add({
        'story_url': 'https://x.test/truyen',
        'title': 'Truyện Hay',
        'cover_url': null,
        'last_chapter_url': 'https://x.test/truyen/c-9',
        'latest_chapter_url': null,
        'latest_chapter_title': null,
        'updated_at': 1,
      });
    await memDb.saveTtsPara('https://x.test/truyen/c-9', 4);
    final tts = _FakeTts();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(memDb),
          adapterRepoProvider.overrideWithValue(AdapterRepository([])),
          ttsPlayerProvider.overrideWithValue(tts),
        ],
        child: const MaterialApp(home: LibraryScreen(active: true)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Nghe tiếp'));
    await tester.pumpAndSettle();

    expect(tts.playedUrl, 'https://x.test/truyen/c-9');
    expect(tts.playedPara, 4);
  });

  test(
    'Ý 9: Hẹn giờ "Hết chương này" dừng ngay sau khi đọc hết chương hiện tại',
    () async {
      final ja = _StubJustAudio();
      JustAudioPlatform.instance = ja;
      WakelockPlusPlatformInterface.instance = _NoopWakelock();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (
        call,
      ) async {
        if (call.method == 'synthesizeToFile') {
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
          return 1;
        }
        if (call.method == 'getVoices') return <Map<String, String>>[];
        if (call.method == 'getDefaultEngine') return 'com.google.android.tts';
        return 1;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => Directory.systemTemp.path,
      );

      final db = _MemDb();
      db.cache['https://x.test/c/2'] = ChapterContent(
        url: 'https://x.test/c/2',
        title: 'Chương 2',
        paragraphs: const ['Nội dung chương 2.'],
      );
      final repo = AdapterRepository([]);
      final fetcher = WebFetcher();
      final player = TtsPlayer(
        db: db,
        fetcher: fetcher,
        adapters: repo,
        prefetcher: ChapterPrefetcher(db: db, fetcher: fetcher, adapters: repo),
      );
      addTearDown(player.dispose);

      await player.start(
        ChapterContent(
          url: 'https://x.test/c/1',
          title: 'Chương 1',
          paragraphs: const ['Câu duy nhất.'],
          nextUrl: 'https://x.test/c/2',
        ),
      );
      for (var i = 0; i < 60 && ja.players.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(ja.players, isNotEmpty);
      player.setSleepAfterChapter();
      expect(player.hasSleepTimer, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      ja.players.last.complete();
      for (var i = 0; i < 80 && player.hasSleepTimer; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      for (
        var i = 0;
        i < 80 && player.chapter?.url != 'https://x.test/c/2';
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(player.hasSleepTimer, isFalse);
      expect(player.playing, isFalse);
      expect(player.chapter?.url, 'https://x.test/c/2');
    },
  );

  test('Ý 10 (DB): Trạng thái Đã đọc xong lưu qua Backup & bỏ qua khi check tự động', () async {
    final realDb = await freshDb('test_story_status.db');
    addTearDown(() async => (await realDb.database).close());
    const doneStory = 'https://x.test/truyen-xong';
    const activeStory = 'https://x.test/truyen-dang-doc';

    await realDb.upsertLibrary(
      storyUrl: doneStory,
      title: 'Truyện Đã Xong',
      lastChapterUrl: '$doneStory/chuong-1',
    );
    await realDb.upsertLibrary(
      storyUrl: activeStory,
      title: 'Truyện Đang Đọc',
      lastChapterUrl: '$activeStory/chuong-1',
    );
    await realDb.setStoryStatus(doneStory, AppDb.statusCompleted);

    final exported = await DataBackup(realDb).export();
    final dst = await freshDb('test_story_status_dst.db');
    addTearDown(() async => (await dst.database).close());
    await DataBackup(dst).import(exported);
    expect(
      (await dst.getStoryStatuses())[normalizeChapterUrl(doneStory)],
      AppDb.statusCompleted,
    );

    final fetcher = _ScriptStoryFetcher();
    final repo = AdapterRepository([
      SourceAdapter.fromJson({'domain': 'x.test', 'selectors': {}}),
    ]);
    await LibraryChecker.check(
      db: realDb,
      fetcher: fetcher,
      repo: repo,
      gap: Duration.zero,
    );
    expect(fetcher.checkedUrls, [activeStory]);

    await LibraryChecker.check(
      db: realDb,
      fetcher: fetcher,
      repo: repo,
      gap: Duration.zero,
      items: [
        {'story_url': doneStory, 'title': 'Truyện Đã Xong'},
      ],
      skipInactive: false,
    );
    expect(fetcher.checkedUrls, [activeStory, doneStory]);
  });

  testWidgets('Ý 10 (UI): Thư viện lọc đúng theo chip Đang đọc và Đã xong', (
    tester,
  ) async {
    const doneStory = 'https://x.test/truyen-xong';
    const activeStory = 'https://x.test/truyen-dang-doc';
    final db = _MemDb()
      ..library.addAll([
        {
          'story_url': doneStory,
          'title': 'Truyện Đã Xong',
          'cover_url': null,
          'last_chapter_url': '$doneStory/chuong-1',
          'latest_chapter_url': null,
          'latest_chapter_title': null,
          'updated_at': 2,
        },
        {
          'story_url': activeStory,
          'title': 'Truyện Đang Đọc',
          'cover_url': null,
          'last_chapter_url': '$activeStory/chuong-1',
          'latest_chapter_url': null,
          'latest_chapter_title': null,
          'updated_at': 1,
        },
      ]);
    await db.setStoryStatus(doneStory, AppDb.statusCompleted);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDbProvider.overrideWithValue(db),
          adapterRepoProvider.overrideWithValue(AdapterRepository([])),
        ],
        child: const MaterialApp(home: LibraryScreen(active: true)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Truyện Đã Xong'), findsOneWidget);
    expect(find.text('Truyện Đang Đọc'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Đã xong'));
    await tester.pumpAndSettle();
    expect(find.text('Truyện Đã Xong'), findsOneWidget);
    expect(find.text('Truyện Đang Đọc'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Đang đọc'));
    await tester.pumpAndSettle();
    expect(find.text('Truyện Đã Xong'), findsNothing);
    expect(find.text('Truyện Đang Đọc'), findsOneWidget);
  });
}
