import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/core/providers.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/fetcher/chapter_prefetcher.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/reader/reader_screen.dart';
import 'package:story_reader/tts/tts_player.dart';

class _MemDb extends AppDb {
  final settings = <String, String>{};
  final cache = <String, ChapterContent>{};

  @override
  Future<String?> getSetting(String key) async => settings[key];

  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }

  @override
  Future<ChapterContent?> getCachedChapter(String url) async => cache[url];

  @override
  Future<int?> chapterFetchedAt(String url) async => null;

  @override
  Future<void> cacheChapter(
    ChapterContent c, {
    bool touchFetchedAt = true,
  }) async {
    cache[c.url] = c;
  }

  @override
  Future<ChapterContent> fillNav(ChapterContent c) async => c;

  @override
  Future<void> touchLibrary(String storyUrl, String chapterUrl) async {}

  @override
  Future<bool> isInLibrary(String storyUrl) async => true;

  @override
  Future<void> savePosition(String url, double offset) async {}

  @override
  Future<double?> getPosition(String url) async => null;

  @override
  Future<List<ChapterRef>> getToc(String storyUrl) async => const [];
}

class _FakeTtsPlayer extends ChangeNotifier implements TtsPlayer {
  @override
  ChapterContent? chapter;
  @override
  ChapterContent? rawChapter;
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
  List<SpeakChunk> chunks = const [];
  @override
  int get currentParaIndex => -1;
  @override
  SpeakChunk? get currentChunk => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopPrefetcher extends ChapterPrefetcher {
  _NoopPrefetcher()
    : super(
        db: _MemDb(),
        fetcher: WebFetcher(),
        adapters: AdapterRepository([]),
      );

  @override
  Future<void> prefetch(String? startUrl) async {}
}

void main() {
  testWidgets(
    'Ẩn/hiện thanh công cụ không làm dịch chuyển hay co giãn nội dung đọc',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('story_reader/volume_keys'),
        (call) async => null,
      );

      final db = _MemDb();
      const url = 'https://x.test/truyen/c1';
      db.cache[url] = ChapterContent(
        url: url,
        title: 'Chương 1: Khởi đầu',
        paragraphs: const [
          'Đoạn văn thứ nhất đủ dài để kiểm tra chiều rộng không thay đổi khi ẩn thanh công cụ.',
          'Đoạn văn thứ hai nằm ngay bên dưới.',
          'Đoạn văn thứ ba.',
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            ttsPlayerProvider.overrideWithValue(_FakeTtsPlayer()),
            chapterPrefetcherProvider.overrideWithValue(_NoopPrefetcher()),
            adapterRepoProvider.overrideWithValue(AdapterRepository([])),
            webFetcherProvider.overrideWithValue(WebFetcher()),
          ],
          child: MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ReaderScreen(url: url),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final paraFinder = find.textContaining('Đoạn văn thứ nhất');
      final posVisible = tester.getTopLeft(paraFinder);
      final sizeVisible = tester.getSize(paraFinder);

      // Chạm vào đoạn văn để ẩn thanh trên & thanh dưới.
      await tester.tap(find.textContaining('Đoạn văn thứ hai'));
      await tester.pumpAndSettle();

      final posHidden = tester.getTopLeft(paraFinder);
      final sizeHidden = tester.getSize(paraFinder);
      expect(posHidden.dy, equals(posVisible.dy));
      expect(posHidden.dx, equals(posVisible.dx));
      expect(sizeHidden, equals(sizeVisible));

      // Chạm lại để hiện thanh công cụ.
      await tester.tap(find.textContaining('Đoạn văn thứ hai'));
      await tester.pumpAndSettle();

      final posShownAgain = tester.getTopLeft(paraFinder);
      final sizeShownAgain = tester.getSize(paraFinder);
      expect(posShownAgain, equals(posVisible));
      expect(sizeShownAgain, equals(sizeVisible));
    },
  );
}
