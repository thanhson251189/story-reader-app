import 'dart:async';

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

/// Test bôi đen text ở màn đọc (SelectionArea) → menu Copy/Đổi từ/Dịch.
/// DB giả (đè các hàm cần thiết) nên toàn bộ chạy trong fake-async thuần,
/// không cần runAsync như test dùng DB thật.
class FakeAppDb extends AppDb {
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
  // Truyện đang đọc đã nằm trong thư viện: các test ở đây bàn chuyện bôi
  // đen/đánh dấu, không phải nhắc lưu thư viện.
  Future<bool> isInLibrary(String storyUrl) async => true;

  @override
  Future<void> savePosition(String url, double offset) async {}

  @override
  Future<double?> getPosition(String url) async => null;

  @override
  Future<List<ChapterRef>> getToc(String storyUrl) async => const [];

  // ---- Đánh dấu đoạn (giả, trong bộ nhớ) ----
  int _bookmarkId = 0;
  final List<Map<String, dynamic>> _bookmarkRows = [];

  @override
  Future<bool> toggleBookmark({
    required String storyUrl,
    required String chapterUrl,
    required String chapterTitle,
    required int paraIndex,
    required String snippet,
  }) async {
    bool same(Map<String, dynamic> b) =>
        b['story_url'] == storyUrl &&
        b['chapter_url'] == chapterUrl &&
        b['para_index'] == paraIndex;
    final existed = _bookmarkRows.any(same);
    _bookmarkRows.removeWhere(same);
    if (existed) return false;
    _bookmarkRows.add({
      'id': ++_bookmarkId,
      'story_url': storyUrl,
      'chapter_url': chapterUrl,
      'chapter_title': chapterTitle,
      'para_index': paraIndex,
      'snippet': snippet,
      'created_at': _bookmarkId,
    });
    return true;
  }

  @override
  Future<List<Map<String, dynamic>>> getBookmarks(String storyUrl) async {
    final rows =
        [
          for (final b in _bookmarkRows)
            if (b['story_url'] == storyUrl) Map<String, dynamic>.from(b),
        ]..sort(
          (a, b) => (b['created_at'] as int).compareTo(a['created_at'] as int),
        );
    return rows;
  }

  @override
  Future<void> removeBookmark(int id) async {
    // Cổng chặn xoá giữa chừng: test chen hành động của user (đóng sheet)
    // vào giữa await để kiểm tra guard setSheet trên sheet đã đóng.
    final gate = bookmarkRemoveGate;
    if (gate != null) await gate.future;
    _bookmarkRows.removeWhere((b) => b['id'] == id);
  }

  /// Không null thì removeBookmark chờ cổng này mở mới hoàn tất.
  Completer<void>? bookmarkRemoveGate;
}

class FakeTtsPlayer extends ChangeNotifier implements TtsPlayer {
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
  List<SpeakChunk> chunks = [];
  @override
  int get currentParaIndex => -1;
  @override
  SpeakChunk? get currentChunk => null;

  void emit() => notifyListeners();

  @override
  void setSleepTimer(int minutes) {}

  @override
  void cancelSleepTimer() {}

  @override
  int get remainingSleepMinutes => 0;

  @override
  Future<void> start(
    ChapterContent c, {
    ChapterContent? raw,
    int paraIndex = 0,
    String? storyUrl,
    String? storyTitle,
  }) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> skipPrev() async {}

  @override
  Future<void> skipNext() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class NoopPrefetcher implements ChapterPrefetcher {
  @override
  Future<void> prefetch(String? startUrl) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> pumpReader(
  WidgetTester tester,
  AppDb db, {
  int? initialParagraph,
  FakeTtsPlayer? tts,
}) async {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('story_reader/volume_keys'),
    (call) async => null,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDbProvider.overrideWithValue(db),
        ttsPlayerProvider.overrideWithValue(tts ?? FakeTtsPlayer()),
        chapterPrefetcherProvider.overrideWithValue(NoopPrefetcher()),
        adapterRepoProvider.overrideWithValue(AdapterRepository([])),
        webFetcherProvider.overrideWithValue(WebFetcher()),
      ],
      child: MaterialApp(
        // RouteAware của màn đọc cần observer để biết route mới đẩy lên —
        // thiếu là didPushNext không fire, test menu treo không chạy được.
        navigatorObservers: [routeObserver],
        home: ReaderScreen(
          url: 'https://x.test/c/1',
          initialParagraph: initialParagraph,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('flattenForProbe dẹp xuống dòng để probe khớp paragraph đa dòng', () {
    // Paragraph trong chương đã chuẩn hoá \s+→' ' (không còn '\n'); plainText
    // selection nhiều dòng join bằng '\n' — không dẹp là contains thất bại và
    // menu quay lại neo điểm chạm đè giữa các dòng đã bôi đen (bug 1.0.45
    // chưa hết với selection nhiều dòng trong một đoạn).
    final para =
        'Câu đầu của đoạn văn dài. Câu kế tiếp nằm trên dòng kế sau khi '
        'xuống hàng giữa hai câu.';
    final sel = 'Câu đầu của đoạn văn dài.\nCâu kế tiếp nằm trên dòng kế';
    expect(para.contains(sel), isFalse, reason: 'bản gốc chứa \n không khớp');
    final flat = ReaderScreen.flattenForProbe(sel);
    expect(flat.contains('\n'), isFalse);
    expect(para.contains(flat), isTrue, reason: 'bản dẹp phải khớp paragraph');
    // Nhiều xuống dòng / khoảng trắng lộn xộn vẫn dẹp về một khoảng trắng.
    expect(ReaderScreen.flattenForProbe('a \n\n  b\n\nc'), 'a b c');
  });

  testWidgets('Bôi đen text → menu Copy/Đổi từ/Dịch hiện đủ', (tester) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    await tester.longPress(find.textContaining('gi ết'));
    await tester.pumpAndSettle();

    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Đổi từ'), findsOneWidget);
    expect(find.text('Tìm kiếm'), findsOneWidget);
    expect(find.text('Dịch'), findsOneWidget);
    expect(find.text('Đánh dấu'), findsOneWidget);

    // Chọn ở nửa trên body: menu nằm ngay DƯỚI vùng chọn, không đè lên
    // điểm chữ đang bôi đen (như app đọc truyện mẫu).
    final press = tester.getCenter(find.textContaining('gi ết'));
    final menu = tester.getRect(find.byKey(const Key('selection_menu')));
    expect(menu.top, greaterThan(press.dy), reason: 'menu đè lên vùng chọn');
    expect(menu.contains(press), isFalse, reason: 'menu đè lên điểm chọn');
  });

  testWidgets('Cuộn sâu xuống giữa chương dài, nhấn giữ vẫn hiện menu', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: List.generate(40, (j) => 'Đoạn số $j. ' * 8),
    );
    await pumpReader(tester, db);

    // Cuộn tới giữa chương như người dùng đọc tới đoạn sâu.
    await tester.fling(
      find.byType(SingleChildScrollView),
      const Offset(0, -2000),
      1000,
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.textContaining('Đoạn số 20'));
    await tester.pumpAndSettle();

    // Menu sát vùng chọn: chọn ở nửa dưới thì menu nằm TRÊN vùng chọn —
    // bằng mọi giá không đè lên điểm chữ đang bôi đen.
    final press = tester.getCenter(find.textContaining('Đoạn số 20'));
    final menu = tester.getRect(find.byKey(const Key('selection_menu')));
    expect(menu.contains(press), isFalse, reason: 'menu đè lên điểm chọn');
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Đổi từ'), findsOneWidget);
    expect(find.text('Dịch'), findsOneWidget);
  });

  testWidgets('Cuộn sau khi bôi đen: menu đi theo chữ, ra khỏi màn thì ẩn', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: [
        'Đoạn đầu ngắn để bôi đen.',
        ...List.generate(40, (j) => 'Đoạn đệm số $j. ' * 8),
      ],
    );
    await pumpReader(tester, db);

    await tester.longPress(find.textContaining('Đoạn đầu ngắn'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('selection_menu')), findsOneWidget);
    final menuBefore = tester
        .getRect(find.byKey(const Key('selection_menu')))
        .top;
    final textBefore = tester
        .getTopLeft(find.textContaining('Đoạn đầu ngắn'))
        .dy;

    final pos = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    pos.jumpTo(40);
    await tester.pump();

    expect(find.byKey(const Key('selection_menu')), findsOneWidget);
    final menuAfter = tester
        .getRect(find.byKey(const Key('selection_menu')))
        .top;
    final textAfter = tester
        .getTopLeft(find.textContaining('Đoạn đầu ngắn'))
        .dy;
    expect(textBefore - textAfter, closeTo(40, 1));
    expect(
      menuBefore - menuAfter,
      closeTo(textBefore - textAfter, 1),
      reason: 'menu đứng yên trong khi chữ đã cuộn',
    );

    pos.jumpTo(pos.maxScrollExtent);
    await tester.pump();
    expect(
      find.byKey(const Key('selection_menu')),
      findsNothing,
      reason: 'chữ đã ra khỏi màn mà menu vẫn đè lên đoạn khác',
    );

    pos.jumpTo(0);
    await tester.pump();
    expect(find.byKey(const Key('selection_menu')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const Key('selection_menu'))).top,
      closeTo(menuBefore, 1),
    );
  });

  testWidgets('Đổi từ: hộp thoại điền sẵn, lưu xong chương áp ngay', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);
    expect(find.text('Hắn gi ết người rồi bỏ trốn.'), findsOneWidget);

    await tester.longPress(find.textContaining('gi ết'));
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('DEBUG doi_tu=${tester.getRect(find.text('Đổi từ'))}');
    await tester.tap(find.text('Đổi từ'));
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print(
      'DEBUG bubble_sau=${find.byKey(const Key('selection_menu')).evaluate().isNotEmpty ? tester.getRect(find.byKey(const Key('selection_menu'))) : 'gone'}',
    );
    // Hộp thoại sửa lỗi mở với cụm từ sai điền sẵn text vừa bôi đen.
    expect(find.text('Thêm cụm từ'), findsOneWidget);
    expect(find.text('Chỉ truyện này'), findsOneWidget);
    expect(find.text('Mọi truyện'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'gi ết');
    await tester.enterText(find.byType(TextField).at(1), 'giết');
    await tester.tap(find.text('Lưu'));
    await tester.pumpAndSettle();

    // Chương đang mở áp bản sửa NGAY (không phải mở lại chương), và cặp
    // cụm từ đã vào DB để các lần mở sau dùng chung. Bỏ chọn xong thanh
    // lệnh cũng tự ẩn.
    expect(find.text('Hắn giết người rồi bỏ trốn.'), findsOneWidget);
    expect(find.text('Hắn gi ết người rồi bỏ trốn.'), findsNothing);
    expect(
      await db.getWordFixes(),
      contains(const WordFix('gi ết', 'giết', storyUrl: 'https://x.test/c')),
    );
    expect(find.text('Copy'), findsNothing);
  });

  testWidgets('Mở tìm kiếm: sheet hiện ngay trên bàn phím, không bị trùm', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Đoạn một có chữ cần tìm.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    // Giả bàn phím chiếm 300px LOGICAL đáy màn (FakeViewPadding tính theo
    // pixel vật lý nên phải nhân devicePixelRatio) như trên máy thật lúc ô
    // nhập có focus.
    tester.view.viewInsets = FakeViewPadding(
      bottom: 300 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);

    await tester.tap(find.byTooltip('Tìm trong chương'));
    await tester.pumpAndSettle();

    // Sheet phải hiện đủ phần nhập + gợi ý NGAY khi mở, nằm trên bàn phím
    // (bug đã gặp: sheet không nhính theo viewInsets nên bị trùm hết).
    expect(find.text('Nhập từ khoá để tìm trong chương'), findsOneWidget);
    final hint = tester.getRect(find.text('Nhập từ khoá để tìm trong chương'));
    final screenH =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(
      hint.bottom,
      lessThan(screenH - 300),
      reason: 'sheet bị bàn phím đè: $hint',
    );
  });

  testWidgets('Kết quả tìm kiếm tô màu phần khớp từ khoá', (tester) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Đoạn một có chữ cần tìm.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    await tester.tap(find.byTooltip('Tìm trong chương'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'cần');
    await tester.pumpAndSettle();

    expect(find.text('1 đoạn khớp'), findsOneWidget);

    // Tiêu đề kết quả là Text.rich với span "cần" mang nền tô màu.
    final tile = tester
        .widgetList<Text>(
          find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
        )
        .where((t) => t.textSpan!.toPlainText().contains('Đoạn một'))
        .single;
    final spans = (tile.textSpan! as TextSpan).children!.cast<TextSpan>();
    final highlighted = [
      for (final s in spans)
        if (s.style?.backgroundColor != null) s.text,
    ];
    expect(highlighted, ['cần']);
  });

  testWidgets('Đánh dấu đoạn: lưu DB, vào danh sách, xoá được', (tester) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    await tester.longPress(find.textContaining('gi ết'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đánh dấu'));
    await tester.pumpAndSettle();

    // Đã lưu + snackbar xác nhận; menu thu lại sau khi chọn.
    expect(find.text('Đã đánh dấu đoạn 1'), findsOneWidget);
    expect(find.text('Copy'), findsNothing);
    final marks = await db.getBookmarks('https://x.test/c');
    expect(marks.length, 1);
    expect(marks.single['para_index'], 0);

    // Danh sách đánh dấu: snippet + nhãn chương/đoạn.
    await tester.tap(find.byTooltip('Tuỳ chọn'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đoạn đã đánh dấu'));
    await tester.pumpAndSettle();
    expect(find.text('Đoạn đã đánh dấu'), findsOneWidget);
    expect(find.textContaining('Hắn gi ết người'), findsNWidgets(2));
    expect(find.text('Chương 1 · Đoạn 1'), findsOneWidget);

    // Xoá đánh dấu khỏi danh sách → DB rỗng, sheet báo rỗng.
    await tester.tap(find.byTooltip('Xoá đánh dấu'));
    await tester.pumpAndSettle();
    expect(await db.getBookmarks('https://x.test/c'), isEmpty);
    expect(find.textContaining('Chưa có đoạn nào'), findsOneWidget);
  });

  testWidgets('Bấm dòng đánh dấu cùng chương: nhảy tới đoạn, sheet đóng', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: List.generate(40, (j) => 'Đoạn số $j. ' * 8),
    );
    await db.toggleBookmark(
      storyUrl: 'https://x.test/c',
      chapterUrl: 'https://x.test/c/1',
      chapterTitle: 'Chương 1',
      paraIndex: 30,
      snippet: 'Đoạn số 30.',
    );
    await pumpReader(tester, db);

    await tester.tap(find.byTooltip('Tuỳ chọn'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đoạn đã đánh dấu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chương 1 · Đoạn 31'));
    await tester.pumpAndSettle();

    // Sheet đóng, chương cuộn tới đoạn 30 (nháy sáng đang bật).
    expect(find.text('Đoạn đã đánh dấu'), findsNothing);
    final r = tester.getRect(find.textContaining('Đoạn số 30. '));
    expect(r.top, lessThan(300), reason: 'không cuộn tới đoạn 30: $r');
  });

  testWidgets('Mở màn với initialParagraph: nhảy thẳng tới đoạn', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: List.generate(40, (j) => 'Đoạn số $j. ' * 8),
    );
    await pumpReader(tester, db, initialParagraph: 25);

    final r = tester.getRect(find.textContaining('Đoạn số 25. '));
    expect(r.top, lessThan(300), reason: 'không nhảy tới đoạn 25: $r');
  });

  testWidgets('Tìm kiếm: mở sheet tìm với từ khoá là text bôi đen', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    await tester.longPress(find.textContaining('gi ết'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tìm kiếm'));
    await tester.pumpAndSettle();

    // Sheet tìm kiếm mở sẵn với từ khoá = text vừa bôi đen, có kết quả.
    final tf = tester.widget<TextField>(find.byType(TextField));
    expect(tf.controller!.text, isNotEmpty);
    expect(find.textContaining('đoạn khớp'), findsOneWidget);
  });

  testWidgets('Bôi đen rồi mở màn khác: menu không treo trên màn mới', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    await tester.longPress(find.textContaining('gi ết'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('selection_menu')), findsOneWidget);

    // Mở route mới đè lên (sheet hẹn giờ là một route) — menu nằm trong root
    // overlay, không tự gỡ theo widget tree: phải bị gỡ khi rời route.
    await tester.tap(find.byTooltip('Tuỳ chọn'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('selection_menu')),
      findsNothing,
      reason: 'menu overlay treo trên route mới',
    );
    await tester.tap(find.text('Hẹn giờ tắt'));
    await tester.pumpAndSettle();

    // Quay về màn đọc: menu cũng KHÔNG quay lại (selection đã dọn sạch).
    await tester.tap(find.text('15 phút'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('selection_menu')), findsNothing);
  });

  testWidgets(
    'Bôi đen rồi nghe hết chương tự chuyển: menu không treo trên chương mới',
    (tester) async {
      final db = FakeAppDb();
      final c1 = ChapterContent(
        url: 'https://x.test/c/1',
        title: 'Chương 1',
        paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
      );
      final c2 = ChapterContent(
        url: 'https://x.test/c/2',
        title: 'Chương 2',
        paragraphs: ['Đoạn mới của chương hai.'],
      );
      db.cache[c1.url] = c1;
      db.cache[c2.url] = c2;
      final player = FakeTtsPlayer()
        ..chapter = c1
        ..playing = true;
      await pumpReader(tester, db, tts: player);

      await tester.longPress(find.textContaining('gi ết'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('selection_menu')), findsOneWidget);

      // TTS hết chương tự sang chương kế: reader đi theo chương mới, menu cũ
      // neo vào text chương cũ phải bị gỡ ngay.
      player.chapter = c2;
      player.emit();
      await tester.pumpAndSettle();

      expect(find.text('Chương 2'), findsWidgets);
      expect(
        find.byKey(const Key('selection_menu')),
        findsNothing,
        reason: 'menu overlay treo trên chương mới',
      );
    },
  );

  testWidgets('Xoá đánh dấu rồi đóng sheet giữa lúc chờ DB: không ném lỗi', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await db.toggleBookmark(
      storyUrl: 'https://x.test/c',
      chapterUrl: 'https://x.test/c/1',
      chapterTitle: 'Chương 1',
      paraIndex: 0,
      snippet: 'Hắn gi ết người rồi bỏ trốn.',
    );
    await pumpReader(tester, db);

    await tester.tap(find.byTooltip('Tuỳ chọn'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Đoạn đã đánh dấu'));
    await tester.pumpAndSettle();
    expect(find.text('Chương 1 · Đoạn 1'), findsOneWidget);

    // Bấm xoá: DB chặn giữa chừng bằng cổng — trong lúc chờ, user đóng sheet.
    final gate = Completer<void>();
    db.bookmarkRemoveGate = gate;
    await tester.tap(find.byTooltip('Xoá đánh dấu'));
    await tester.pump();
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();

    // Xoá vẫn hoàn tất ở DB; quan trọng nhất: KHÔNG có lỗi setSheet-sau-
    // dispose văng lên framework.
    expect(tester.takeException(), isNull);
    expect(await db.getBookmarks('https://x.test/c'), isEmpty);
  });

  testWidgets(
    'TTS đổi chương trong lúc sheet tìm mở: bấm kết quả không nhảy sai đoạn',
    (tester) async {
      final db = FakeAppDb();
      final player = FakeTtsPlayer()
        ..chapter = ChapterContent(
          url: 'https://x.test/c/1',
          title: 'Chương 1',
          paragraphs: [for (var i = 0; i < 10; i++) 'Đoạn $i của chương 1.'],
          nextUrl: 'https://x.test/c/2',
        )
        ..playing = true;
      db.cache['https://x.test/c/1'] = player.chapter!;
      db.cache['https://x.test/c/2'] = ChapterContent(
        url: 'https://x.test/c/2',
        title: 'Chương 2',
        paragraphs: [for (var i = 0; i < 10; i++) 'Đoạn $i của chương 2.'],
      );
      await pumpReader(tester, db, tts: player);

      await tester.tap(find.byTooltip('Tìm trong chương'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Đoạn 5');
      await tester.pumpAndSettle();
      expect(find.textContaining('đoạn khớp'), findsOneWidget);

      // Nghe đọc hết chương tự sang chương kế trong lúc sheet còn mở.
      player.chapter = db.cache['https://x.test/c/2'];
      player.emit();
      await tester.pumpAndSettle();

      // Bấm kết quả tính cho chương 1: chỉ đóng sheet, KHÔNG nhảy tới đoạn 5
      // của chương 2 (nhảy là lôi người dùng tới sai đoạn).
      await tester.tap(find.textContaining('Đoạn 5 của chương 1'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Chương 2'), findsWidgets);
      // Không nhảy: đoạn 0 vẫn nằm ở đầu màn (nhảy là đoạn 5 lên đầu).
      final top = tester.getRect(find.textContaining('Đoạn 0 của chương 2'));
      expect(
        top.top,
        lessThan(300),
        reason: 'nhảy sai theo index chương cũ: $top',
      );
    },
  );

  testWidgets('Xoay màn hình khi menu đang mở: menu dựng lại đúng trong body', (
    tester,
  ) async {
    final db = FakeAppDb();
    db.cache['https://x.test/c/1'] = ChapterContent(
      url: 'https://x.test/c/1',
      title: 'Chương 1',
      paragraphs: ['Hắn gi ết người rồi bỏ trốn.', 'Đoạn hai bình thường.'],
    );
    await pumpReader(tester, db);

    await tester.longPress(find.textContaining('gi ết'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('selection_menu')), findsOneWidget);

    // Xoay ngang: menu phải được dựng lại theo toạ độ mới, nằm trọn trong màn.
    tester.view.physicalSize = Size(
      1200 * tester.view.devicePixelRatio,
      600 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final menu = tester.getRect(find.byKey(const Key('selection_menu')));
    final screenW =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    final screenH =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(menu.left, greaterThanOrEqualTo(0));
    expect(menu.right, lessThanOrEqualTo(screenW));
    expect(menu.bottom, lessThanOrEqualTo(screenH));
  });
}
