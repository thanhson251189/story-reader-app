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
import 'package:story_reader/reader/reader_paragraph_list.dart';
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
  bool sleepAfterChapter = false;
  @override
  bool get hasSleepTimer => sleepAt != null || sleepAfterChapter;
  @override
  double rate = 1.0;
  @override
  List<SpeakChunk> chunks = const [];
  int paraIndex = -1;
  int chunkIndex = 0;

  @override
  int get currentParaIndex => paraIndex;

  @override
  SpeakChunk? get currentChunk =>
      (chunkIndex >= 0 && chunkIndex < chunks.length)
      ? chunks[chunkIndex]
      : null;

  void emit() => notifyListeners();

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
    'Ẩn/hiện chrome hoặc chuyển câu TTS không rebuild các đoạn văn không liên quan',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('story_reader/volume_keys'),
        (call) async => null,
      );

      final db = _MemDb();
      const url = 'https://x.test/c/1';
      final paragraphs = List.generate(30, (i) => 'Đoạn văn số $i. Câu hai.');
      db.cache[url] = ChapterContent(
        url: url,
        title: 'Chương 1',
        paragraphs: paragraphs,
      );
      final player = _FakeTtsPlayer();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDbProvider.overrideWithValue(db),
            ttsPlayerProvider.overrideWithValue(player),
            chapterPrefetcherProvider.overrideWithValue(_NoopPrefetcher()),
            adapterRepoProvider.overrideWithValue(AdapterRepository([])),
          ],
          child: const MaterialApp(home: ReaderScreen(url: url)),
        ),
      );
      await tester.pumpAndSettle();

      // Đếm số lượng Element của ReaderParagraphTile đang được mount (chỉ viewport + cacheExtent).
      final mountedTiles = find.byType(ReaderParagraphTile).evaluate().length;
      expect(mountedTiles, lessThan(paragraphs.length));

      // Theo dõi số lần build thực tế khi highlight đổi từ đoạn 0 -> đoạn 1.
      final builds = <int, int>{};
      final origOnBuild = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final w = element.widget;
        if (w is ReaderParagraphTile) {
          builds[w.index] = (builds[w.index] ?? 0) + 1;
        }
      };

      try {
        // 1. Tap ẩn chrome -> 0 đoạn văn bị rebuild.
        await tester.tapAt(const Offset(200, 300));
        await tester.pumpAndSettle();
        expect(builds, isEmpty);

        // 2. TTS đọc đoạn 0 -> chỉ đoạn 0 rebuild.
        player.chapter = db.cache[url];
        player.playing = true;
        player.chunks = [SpeakChunk(0, 'Đoạn văn số 0.')];
        player.paraIndex = 0;
        player.chunkIndex = 0;
        player.emit();
        await tester.pump();
        expect(builds.keys.toSet(), {0});

        // 3. TTS chuyển sang đoạn 1 -> chỉ đoạn 0 (bỏ highlight) và đoạn 1 (nhận highlight) rebuild.
        builds.clear();
        player.chunks = [SpeakChunk(1, 'Đoạn văn số 1.')];
        player.paraIndex = 1;
        player.emit();
        await tester.pump();
        expect(builds.keys.toSet(), {0, 1});
      } finally {
        debugOnRebuildDirtyWidget = origOnBuild;
      }
    },
  );
}
