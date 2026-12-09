import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../adapters/adapter_repository.dart';
import '../core/cover_image.dart';
import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../data/app_db.dart';
import '../fetcher/story_downloader.dart';
import '../fetcher/web_fetcher.dart';
import '../home/open_actions.dart';
import '../reader/reader_screen.dart';
import '../reader/toc_screen.dart';
import '../sources/registry.dart';
import '../sources/sources_screen.dart';
import 'library_checker.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  final bool active;

  /// Nhảy sang tab Khám phá (nút ở màn trống). Home truyền vào; test không
  /// cần thì để null và nút ẩn đi.
  final VoidCallback? onExplore;
  const LibraryScreen({super.key, required this.active, this.onExplore});

  static String? newBadge(
    String? latestUrl,
    String? latestTitle,
    String? lastUrl,
  ) {
    if (latestUrl == null || sameChapterUrl(latestUrl, lastUrl)) return null;
    final n = WebFetcher.trailingNumber(latestUrl);
    final label = n != null ? 'Chương $n' : (latestTitle ?? '').trim();
    return 'Chưa đọc: ${label.isEmpty ? 'chương cuối' : label}';
  }

  // Lọc/tìm theo tên, không phân biệt hoa thường và dấu tiếng Việt.
  static bool matchesQuery(Map<String, dynamic> item, String query) {
    final q = query.trim();
    if (q.isEmpty) return true;
    return TocScreen.fold(title(item)).contains(TocScreen.fold(q));
  }

  static String title(Map<String, dynamic> item) =>
      (item['title'] as String?) ?? '';

  /// Nhãn thẻ "Đọc tiếp": tên truyện, không bao giờ là đường link.
  static String continueLabel({
    required String lastUrl,
    String? savedTitle,
    List<Map<String, dynamic>> library = const [],
  }) {
    final saved = savedTitle?.trim();
    if (saved != null && saved.isNotEmpty) return saved;
    if (lastUrl.startsWith('book:')) {
      final story = BookUrl.storyOf(lastUrl);
      final title = library
          .where((e) => e['story_url'] == story)
          .map((e) => e['title'] as String?)
          .firstOrNull;
      final n = BookUrl.chapterOf(lastUrl);
      final chapter = n == null ? '' : ' — Chương ${n + 1}';
      return title == null || title.trim().isEmpty
          ? 'Sách trong máy$chapter'
          : '${title.trim()}$chapter';
    }
    for (final e in library) {
      final title = (e['title'] as String?)?.trim();
      if (title == null || title.isEmpty) continue;
      final last = e['last_chapter_url'] as String?;
      final story = e['story_url'] as String?;
      if (sameChapterUrl(last, lastUrl) || sameChapterUrl(story, lastUrl)) {
        return title;
      }
    }
    return 'Chương vừa đọc';
  }

  /// Tìm dòng thư viện ứng với chương đang đọc dở (cho thẻ Đọc tiếp).
  static Map<String, dynamic>? findContinueStory(
    String lastUrl,
    List<Map<String, dynamic>> library,
  ) {
    if (lastUrl.startsWith('book:')) {
      final story = BookUrl.storyOf(lastUrl);
      for (final e in library) {
        if (e['story_url'] == story) return e;
      }
      return null;
    }
    for (final e in library) {
      final last = e['last_chapter_url'] as String?;
      final story = e['story_url'] as String?;
      if (sameChapterUrl(last, lastUrl) || sameChapterUrl(story, lastUrl)) {
        return e;
      }
    }
    final guessed = storyUrlFromChapter(lastUrl);
    for (final e in library) {
      final story = e['story_url'] as String?;
      if (story != null && sameChapterUrl(story, guessed)) return e;
    }
    return null;
  }

  /// Tên miền nguồn của truyện, để hai bản cùng tên ở hai trang không lẫn.
  /// Adapter đã cài (nếu có) là nguồn tin cậy — đúng cả khi link có subdomain.
  static String sourceLabel(String storyUrl, {String? adapterDomain}) {
    if (storyUrl.startsWith('book:')) return 'Sách trong máy';
    final d = adapterDomain?.trim();
    if (d != null && d.isNotEmpty) return d;
    return Uri.tryParse(storyUrl)?.host ?? '';
  }

  /// Truyện chưa đọc tới chương cuối đứng trước, trong nhóm đó mới đọc
  /// trước trước (updated_at DESC từ DB).
  static bool hasNew(Map<String, dynamic> item) =>
      newBadge(
        item['latest_chapter_url'] as String?,
        item['latest_chapter_title'] as String?,
        item['last_chapter_url'] as String?,
      ) !=
      null;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  List<Map<String, dynamic>> _library = [];
  bool _loaded = false;
  bool _checking = false;
  String? _checkProgress;
  // Truyện đang được kiểm tra riêng từ nút trên thẻ (null khi không chạy).
  String? _checkingStory;
  // Thẻ "Đọc tiếp" ở đầu thư viện (thay tab Đọc cũ).
  String? _lastUrl;
  String? _lastTitle;
  String? _lastStoryUrl;
  // storyUrl → số chương trong mục lục đã lưu, để hiện "Chương x/y".
  Map<String, int> _tocCounts = {};
  Map<String, String> _statuses = {};
  // Sắp xếp: 'recent' (mới đọc — mặc định theo DB), 'newest' (có chương mới
  // lên đầu), 'title' (tên A–Z, không dấu). Tìm kiếm lọc theo tên.
  String _sort = 'recent';
  String _filter = 'all';
  String _query = '';
  bool _hideAdult = false;
  bool _installingDefaults = false;
  Set<String> _adultDomains = {};
  // Hiện lại truyện 18+ chỉ trong phiên này; rời app là ẩn lại.
  bool _revealAdult = false;
  late final AdapterRepository _adapterRepo;
  final TextEditingController _searchCtrl = TextEditingController();

  String _statusOf(Map<String, dynamic> item) {
    final url = item['story_url'] as String? ?? '';
    return _statuses[normalizeChapterUrl(url)] ?? AppDb.statusReading;
  }

  /// Danh sách hiện trên màn: lọc theo [_filter], [_query] rồi sắp xếp theo [_sort].
  /// DB đã sort updated_at DESC nên 'recent' giữ nguyên thứ tự.
  List<Map<String, dynamic>> _display() {
    var items = _library;
    switch (_filter) {
      case 'reading':
        items = items
            .where((i) => _statusOf(i) == AppDb.statusReading)
            .toList();
      case 'new':
        items = items
            .where(
              (i) =>
                  _statusOf(i) == AppDb.statusReading &&
                  LibraryScreen.hasNew(i),
            )
            .toList();
      case 'done':
        items = items
            .where((i) => _statusOf(i) != AppDb.statusReading)
            .toList();
    }
    if (_query.trim().isNotEmpty) {
      items = items
          .where((i) => LibraryScreen.matchesQuery(i, _query))
          .toList();
    }
    switch (_sort) {
      case 'title':
        items = [...items]
          ..sort(
            (a, b) =>
                TocScreen.fold(LibraryScreen.title(a))
                    .compareTo(TocScreen.fold(LibraryScreen.title(b))),
          );
      case 'newest':
        items = [...items]
          ..sort((a, b) {
            final an = LibraryScreen.hasNew(a);
            final bn = LibraryScreen.hasNew(b);
            if (an != bn) return an ? -1 : 1;
            // Dart sort không stable: nhóm cùng trạng thái phải so rõ thứ tự.
            return (b['updated_at'] as int).compareTo(a['updated_at'] as int);
          });
    }
    return items;
  }

  Future<void> _setSort(String v) async {
    setState(() => _sort = v);
    await ref.read(appDbProvider).setSetting('librarySort', v);
  }

  Future<void> _setFilter(String v) async {
    setState(() => _filter = v);
    await ref.read(appDbProvider).setSetting('libraryFilter', v);
  }

  @override
  void initState() {
    super.initState();
    _adapterRepo = ref.read(adapterRepoProvider);
    _adapterRepo.addListener(_onAdaptersChanged);
    _load();
    // Kiểm tra chương mới chạy ngầm lúc mở app xong cũng phải refresh list.
    LibraryChecker.revision.addListener(_onExternalCheck);
    LibraryChecker.progress.addListener(_onProgress);
    StoryDownloader.state.addListener(_onDownloadState);
  }

  void _onAdaptersChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _adapterRepo.removeListener(_onAdaptersChanged);
    LibraryChecker.revision.removeListener(_onExternalCheck);
    LibraryChecker.progress.removeListener(_onProgress);
    StoryDownloader.state.removeListener(_onDownloadState);
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _quickInstallDefaults() async {
    if (_installingDefaults) return;
    setState(() => _installingDefaults = true);
    try {
      final res = await SourceRegistry(
        ref.read(appDbProvider),
        ref.read(adapterRepoProvider),
      ).installDefaultSources();
      if (!mounted) return;
      if (res.installed > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã cài ${res.installed} nguồn truyện')),
        );
      } else if (res.errors.isNotEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(res.errors.first)));
      }
      await _load();
    } finally {
      if (mounted) setState(() => _installingDefaults = false);
    }
  }

  String? _shownDownloadMessage;

  void _onDownloadState() {
    if (!mounted) return;
    setState(() {});
    final s = StoryDownloader.state.value;
    if (s != null && s.running) _shownDownloadMessage = null;
    if (s != null &&
        !s.running &&
        s.message != null &&
        s.message != _shownDownloadMessage) {
      _shownDownloadMessage = s.message;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(s.message!)));
    }
  }

  void _onProgress() {
    if (mounted) setState(() {});
  }

  void _onExternalCheck() {
    if (LibraryChecker.running) return;
    _load();
  }

  @override
  void didUpdateWidget(LibraryScreen old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _load();
  }

  Future<void> _load() async {
    final db = ref.read(appDbProvider);
    final lib = await db.getLibrary();
    // Đếm chương trong mục lục đã lưu cho từng truyện; truyện chưa có mục
    // lục (hoặc DB lỗi) thì bỏ qua, subtitle về dạng cũ.
    // Đếm bằng một truy vấn GROUP BY thay vì getToc cho từng truyện (mỗi lần
    // getToc còn phải dò biến thể URL truyện trên 3 bảng).
    final counts = <String, int>{};
    try {
      final tocCounts = await db.tocCountByStory();
      for (final item in lib) {
        final url = item['story_url'] as String?;
        if (url == null) continue;
        final n = tocCounts[normalizeChapterUrl(url)];
        if (n != null && n > 0) counts[url] = n;
      }
    } catch (e) {
      debugPrint('Đếm chương thư viện lỗi: $e');
    }
    final sort = await db.getSetting('librarySort') ?? 'recent';
    final filter = await db.getSetting('libraryFilter') ?? 'all';
    final lastUrl = await db.getSetting('lastUrl');
    final lastTitle = await db.getSetting('lastTitle');
    final lastStoryUrl = await db.getSetting('lastStoryUrl');
    final statuses = await db.getStoryStatuses();
    final hideAdult = await SourceRegistry.hideAdultEnabled(db);
    final adultDomains = await SourceRegistry.adultDomains(db);
    if (mounted) {
      setState(() {
        _library = lib;
        _tocCounts = counts;
        _statuses = statuses;
        _sort = sort;
        _filter = filter;
        _lastUrl = lastUrl;
        _lastTitle = lastTitle;
        _lastStoryUrl = lastStoryUrl;
        _hideAdult = hideAdult;
        _adultDomains = adultDomains;
        _loaded = true;
      });
    }
  }

  bool _isAdultItem(Map<String, dynamic> item) => SourceRegistry.isAdultStory(
    item['story_url'] as String? ?? '',
    _adultDomains,
    ref.read(adapterRepoProvider),
  );

  bool _isAdultUrl(String url) => SourceRegistry.isAdultStory(
    storyUrlFromChapter(url),
    _adultDomains,
    ref.read(adapterRepoProvider),
  );

  void _open(Map<String, dynamic> item) {
    final url =
        (item['last_chapter_url'] as String?) ?? item['story_url'] as String;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          url: url,
          storyUrl: item['story_url'] as String,
          storyTitle: item['title'] as String?,
        ),
      ),
    ).then((_) => _load());
  }

  String _subtitle(Map<String, dynamic> item) {
    final last = item['last_chapter_url'] as String? ?? '';
    final total = _tocCounts[item['story_url']];
    final suffix = total == null ? '' : '/$total';
    if (last.startsWith('book:')) {
      final n = BookUrl.chapterOf(last);
      return n == null ? 'Sách trong máy' : 'Chương ${n + 1}$suffix';
    }
    // "Đang đọc: 87/1363" đủ nghĩa, bỏ chữ "Chương" cho đỡ chật ở cỡ chữ to.
    final n = WebFetcher.trailingNumber(last);
    return n != null
        ? 'Đang đọc: $n$suffix'
        : Uri.tryParse(last)?.pathSegments.lastOrNull ?? '';
  }

  Future<void> _checkNew() async {
    if (_checking) return;
    if (LibraryChecker.running) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang kiểm tra chương mới, chờ chút nhé')),
      );
      return;
    }
    final webItems = _library
        .where((i) => !(i['story_url'] as String).startsWith('book:'))
        .toList();
    if (webItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Thư viện chỉ có sách trong máy')),
      );
      return;
    }
    final items = webItems
        .where((i) => _statusOf(i) == AppDb.statusReading)
        .toList();
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Không có truyện đang theo dõi để kiểm tra'),
        ),
      );
      return;
    }
    setState(() => _checking = true);
    final res = await LibraryChecker.check(
      db: ref.read(appDbProvider),
      fetcher: ref.read(webFetcherProvider),
      repo: ref.read(adapterRepoProvider),
      items: items,
      onProgress: (progress) {
        if (mounted) setState(() => _checkProgress = progress);
      },
    );
    await _load();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checkProgress = null;
    });
    if (res.ran && !res.cancelled) {
      await ref
          .read(appDbProvider)
          .setSetting(
            LibraryChecker.lastCheckKey,
            '${DateTime.now().millisecondsSinceEpoch}',
          );
    }
    if (!mounted || res.cancelled) return;
    final msg = res.fresh > 0
        ? '${res.fresh} truyện có chương mới'
        : 'Không có chương mới';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          res.warns.isEmpty ? msg : '$msg\n${res.warns.join('\n')}',
        ),
      ),
    );
  }

  /// Kiểm tra chương mới cho riêng một truyện từ nút trên thẻ. Không cập
  /// nhật mốc 6 giờ của lần kiểm tra cả thư viện — các truyện khác chưa quét.
  Future<void> _checkOne(Map<String, dynamic> item) async {
    final storyUrl = item['story_url'] as String? ?? '';
    if (storyUrl.startsWith('book:') || _checkingStory != null) return;
    if (LibraryChecker.running) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang kiểm tra chương mới, chờ chút nhé')),
      );
      return;
    }
    setState(() => _checkingStory = storyUrl);
    final db = ref.read(appDbProvider);
    try {
      final res = await LibraryChecker.check(
        db: db,
        fetcher: ref.read(webFetcherProvider),
        repo: ref.read(adapterRepoProvider),
        items: [item],
        skipInactive: false,
      );
      await _load();
      if (!mounted) return;
      if (!res.ran) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Đang kiểm tra chương mới, chờ chút nhé'),
          ),
        );
        return;
      }
      if (res.warns.isNotEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(res.warns.join('\n'))));
        return;
      }
      final rows = await db.getLibrary();
      final row = rows
          .where((r) => sameChapterUrl(r['story_url'] as String?, storyUrl))
          .firstOrNull;
      if (row == null || !mounted) return;
      final badge = LibraryScreen.newBadge(
        row['latest_chapter_url'] as String?,
        row['latest_chapter_title'] as String?,
        row['last_chapter_url'] as String?,
      );
      if (badge == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Không có chương mới')));
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.fresh > 0
                ? 'Có chương mới — $badge'
                : 'Còn chương chưa đọc — $badge',
          ),
          action: SnackBarAction(
            label: 'Đọc',
            onPressed: () => unawaited(_openNextUnread(row)),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Kiểm tra chương mới lỗi: ${friendlyError(e)}'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingStory = null);
    }
  }

  /// Mở chương chưa đọc kế tiếp — chương ngay sau vị trí đang đọc, không nhảy
  /// thẳng chương mới nhất để đọc lần lượt các chương mới.
  Future<void> _openNextUnread(Map<String, dynamic> row) async {
    final storyUrl = row['story_url'] as String? ?? '';
    final last = row['last_chapter_url'] as String? ?? storyUrl;
    List<ChapterRef> toc;
    try {
      toc = await ref.read(appDbProvider).getToc(storyUrl);
    } catch (_) {
      toc = const [];
    }
    final url = ReaderScreen.nextChapterAfter(last, toc)?.url ?? last;
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          url: url,
          storyUrl: storyUrl,
          storyTitle: row['title'] as String?,
        ),
      ),
    );
    if (mounted) _load();
  }

  /// Chạm giữ thẻ: menu thao tác — xóa không còn là chạm giữ trực tiếp nên
  /// không xóa nhầm.
  Future<void> _showItemMenu(Map<String, dynamic> item) async {
    final storyUrl = item['story_url'] as String? ?? '';
    final isBook = storyUrl.startsWith('book:');
    final status = _statusOf(item);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.menu_book),
                title: const Text('Đọc tiếp'),
                onTap: () => Navigator.pop(ctx, 'open'),
              ),
              ListTile(
                leading: const Icon(Icons.list),
                title: const Text('Mục lục'),
                onTap: () => Navigator.pop(ctx, 'toc'),
              ),
              ListTile(
                leading: const Icon(Icons.headphones),
                title: const Text('Nghe từ chương đang đọc'),
                onTap: () => Navigator.pop(ctx, 'listen'),
              ),
              if (!isBook)
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: const Text('Tải cả truyện'),
                  onTap: () => Navigator.pop(ctx, 'download'),
                ),
              if (!isBook)
                ListTile(
                  leading: const Icon(Icons.delete_sweep_outlined),
                  title: const Text('Xoá chương đã tải'),
                  onTap: () => Navigator.pop(ctx, 'clearCache'),
                ),
              if (!isBook)
                ListTile(
                  leading: const Icon(Icons.new_releases_outlined),
                  title: const Text('Kiểm tra chương mới'),
                  onTap: () => Navigator.pop(ctx, 'check'),
                ),
              if (status == AppDb.statusReading) ...[
                ListTile(
                  leading: const Icon(Icons.check_circle_outline),
                  title: const Text('Đánh dấu đã đọc xong'),
                  onTap: () => Navigator.pop(ctx, 'markCompleted'),
                ),
                if (!isBook)
                  ListTile(
                    leading: const Icon(Icons.pause_circle_outline),
                    title: const Text('Tạm ngừng theo dõi'),
                    onTap: () => Navigator.pop(ctx, 'markPaused'),
                  ),
              ] else
                ListTile(
                  leading: const Icon(Icons.play_circle_outline),
                  title: const Text('Chuyển lại Đang đọc'),
                  onTap: () => Navigator.pop(ctx, 'markReading'),
                ),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('Xóa khỏi thư viện'),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'open':
        _open(item);
      case 'toc':
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => TocScreen(
              storyUrl: item['story_url'] as String,
              currentChapterUrl: item['last_chapter_url'] as String?,
              storyTitle: item['title'] as String?,
              fromOutsideReader: true,
            ),
          ),
        ).then((_) => _load());
      case 'listen':
        unawaited(_listen(item));
      case 'download':
        unawaited(_downloadAll(item));
      case 'clearCache':
        unawaited(_clearCached(item));
      case 'check':
        unawaited(_checkOne(item));
      case 'markCompleted':
        await _updateStoryStatus(storyUrl, AppDb.statusCompleted);
      case 'markPaused':
        await _updateStoryStatus(storyUrl, AppDb.statusPaused);
      case 'markReading':
        await _updateStoryStatus(storyUrl, AppDb.statusReading);
      case 'delete':
        _remove(item);
    }
  }

  Future<void> _updateStoryStatus(String storyUrl, String status) async {
    await ref.read(appDbProvider).setStoryStatus(storyUrl, status);
    await _load();
  }

  /// Nghe ngay từ thẻ thư viện, không phải mở màn đọc: mini-player hiện lên
  /// trên thanh tab, chương kế vẫn tự sang như chế độ nghe trong màn đọc.
  Future<void> _listen(Map<String, dynamic> item) async {
    final storyUrl = item['story_url'] as String? ?? '';
    if (storyUrl.isEmpty) return;
    final isBook = storyUrl.startsWith('book:');
    final last = (item['last_chapter_url'] as String?)?.trim() ?? '';
    // Chương sách trong máy đã nằm sẵn trong cache; URL trần book:<id>
    // không phải chương nên khi thiếu vị trí thì rơi về chương đầu.
    final chapterUrl = last.isNotEmpty
        ? last
        : (isBook ? '$storyUrl:0' : storyUrl);
    final savedPara = await ref.read(appDbProvider).getTtsPara(chapterUrl);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          isBook ? 'Đang mở sách để nghe…' : 'Đang tải chương để nghe…',
        ),
      ),
    );
    final ok = await ref
        .read(ttsPlayerProvider)
        .playChapter(
          chapterUrl,
          storyUrl: storyUrl,
          storyTitle: item['title'] as String?,
          paraIndex: savedPara,
        );
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Không tải được chương để nghe. Mở truyện bằng tay để xem chi tiết.',
        ),
      ),
    );
  }

  Future<void> _downloadAll(Map<String, dynamic> item) async {
    final storyUrl = item['story_url'] as String? ?? '';
    if (storyUrl.isEmpty || storyUrl.startsWith('book:')) return;
    if (StoryDownloader.running) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang tải một truyện khác, chờ xong đã')),
      );
      return;
    }
    var started = false;
    final ok = await StoryDownloader.start(
      db: ref.read(appDbProvider),
      fetcher: ref.read(webFetcherProvider),
      adapters: ref.read(adapterRepoProvider),
      storyUrl: storyUrl,
      onStarted: () {
        started = true;
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Đang tải cả truyện. Tiến độ hiện ở đầu thư viện.'),
          ),
        );
      },
    );
    if (!mounted || ok || started) return;
    final msg = StoryDownloader.state.value?.message;
    if (msg != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _clearCached(Map<String, dynamic> item) async {
    final storyUrl = item['story_url'] as String? ?? '';
    if (storyUrl.isEmpty || storyUrl.startsWith('book:')) return;
    final dl = StoryDownloader.state.value;
    if (dl != null && dl.running && dl.storyUrl == storyUrl) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang tải truyện này, dừng tải trước đã')),
      );
      return;
    }
    final db = ref.read(appDbProvider);
    final count = await db.cachedChapterCountForStory(storyUrl);
    if (!mounted) return;
    if (count == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Truyện này chưa có chương nào tải sẵn')),
      );
      return;
    }
    final title = (item['title'] as String? ?? '').trim();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Xoá chương đã tải?'),
        content: Text(
          'Xoá $count chương đã tải của "${title.isEmpty ? 'truyện này' : title}". '
          'Đọc lại sẽ tải từ web như bình thường.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Xoá'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final deleted = await db.clearCachedChaptersForStory(storyUrl);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Đã xoá $deleted chương đã tải')));
    await _load();
  }

  Future<void> _remove(Map<String, dynamic> item) async {
    final storyUrl = item['story_url'] as String? ?? '';
    final isBook = storyUrl.startsWith('book:');
    final title = (item['title'] as String? ?? '').trim();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(isBook ? 'Xoá sách đã nhập?' : 'Xoá khỏi thư viện?'),
        content: Text(
          isBook
              ? '"${title.isEmpty ? 'Sách này' : title}" cùng toàn bộ nội dung '
                    'sách đã nhập trong ứng dụng sẽ bị xoá. Nếu đã xoá file gốc '
                    'trên máy, bạn sẽ không đọc lại được.'
              : title,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Xoá'),
          ),
        ],
      ),
    );
    if (ok == true) {
      final dl = StoryDownloader.state.value;
      if (dl != null && dl.running && dl.storyUrl == storyUrl) {
        StoryDownloader.cancel();
      }
      final player = ref.read(ttsPlayerProvider);
      final activeStory = player.readingStoryUrl;
      final activeCh = player.chapter?.url;
      final isPlayingDeleted =
          (activeStory != null && sameChapterUrl(activeStory, storyUrl)) ||
          (activeCh != null &&
              storyUrl.startsWith('book:') &&
              activeCh.startsWith('$storyUrl:'));
      if (isPlayingDeleted) {
        await player.closeSession();
      }
      await ref.read(appDbProvider).removeFromLibrary(storyUrl);
      final cover = item['cover_url'] as String?;
      if (cover != null && !cover.startsWith('http')) {
        try {
          final f = File(cover);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      await _load();
    }
  }

  static const _sortLabels = {
    'recent': 'Mới đọc trước',
    'newest': 'Chưa đọc hết lên đầu',
    'title': 'Tên A–Z',
  };

  @override
  Widget build(BuildContext context) {
    final all = _display();
    final hasSources = ref.read(adapterRepoProvider).all.isNotEmpty;
    final adultCount = _hideAdult ? all.where(_isAdultItem).length : 0;
    final hideNow = _hideAdult && !_revealAdult;
    final items = hideNow ? all.where((i) => !_isAdultItem(i)).toList() : all;
    final hidden = hideNow
        ? all.where(_isAdultItem).toList()
        : const <Map<String, dynamic>>[];
    final lastHidden =
        hideNow && (_lastUrl?.isNotEmpty ?? false) && _isAdultUrl(_lastUrl!);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Thư viện'),
        actions: [
          IconButton(
            icon: _checking
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.new_releases_outlined),
            tooltip: 'Kiểm tra chương mới',
            onPressed: _checking ? null : _checkNew,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.sort),
            tooltip: 'Sắp xếp',
            onSelected: _setSort,
            itemBuilder: (_) => [
              for (final e in _sortLabels.entries)
                PopupMenuItem(
                  value: e.key,
                  child: Row(
                    children: [
                      Icon(
                        _sort == e.key
                            ? Icons.check_box
                            : Icons.check_box_outline_blank,
                        size: 18,
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text(e.value)),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (StoryDownloader.state.value case final dl? when dl.running)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      dl.title.isEmpty
                          ? 'Đang tải cả truyện: ${dl.done}/${dl.total}'
                          : 'Đang tải ${dl.title}: ${dl.done}/${dl.total}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  TextButton(
                    onPressed: StoryDownloader.cancel,
                    child: const Text('Dừng'),
                  ),
                ],
              ),
            ),
          if (_checking || LibraryChecker.running)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Đang kiểm tra ${_checkProgress ?? LibraryChecker.progress.value ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  TextButton(
                    onPressed: LibraryChecker.cancel,
                    child: const Text('Dừng'),
                  ),
                ],
              ),
            ),
          if (_loaded && (_lastUrl?.isNotEmpty ?? false) && !lastHidden)
            _continueCard(),
          if (_loaded) _addButtons(),
          Expanded(
            child: !_loaded
                ? const Center(child: CircularProgressIndicator())
                : _library.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.local_library_outlined,
                            size: 64,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Chưa có truyện trong thư viện',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            hasSources
                                ? 'Bấm Dán link hoặc Nhập file ở trên, hoặc sang '
                                      'tab Tìm kiếm / Khám phá để mở đọc truyện.'
                                : 'Chưa cài nguồn truyện nào. Cài nhanh nguồn mặc '
                                      'định để xem và tìm truyện, hoặc bấm Dán link / '
                                      'Nhập file ở trên.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          if (!hasSources) ...[
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  onPressed: _installingDefaults
                                      ? null
                                      : _quickInstallDefaults,
                                  icon: _installingDefaults
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.download_for_offline_outlined,
                                        ),
                                  label: Text(
                                    _installingDefaults
                                        ? 'Đang cài nguồn...'
                                        : 'Cài nhanh nguồn mặc định',
                                  ),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => const SourcesScreen(),
                                    ),
                                  ).then((_) => _load()),
                                  icon: const Icon(Icons.dns_outlined),
                                  label: const Text('Cài nguồn truyện'),
                                ),
                              ],
                            ),
                          ] else if (widget.onExplore != null) ...[
                            const SizedBox(height: 16),
                            FilledButton.tonalIcon(
                              onPressed: widget.onExplore,
                              icon: const Icon(Icons.explore_outlined),
                              label: const Text('Mở Khám phá'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (v) => setState(() => _query = v),
                          decoration: InputDecoration(
                            isDense: true,
                            prefixIcon: const Icon(Icons.search, size: 20),
                            prefixIconConstraints: const BoxConstraints(
                              minWidth: 36,
                              minHeight: 36,
                            ),
                            hintText: 'Tìm truyện trong thư viện',
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.close, size: 18),
                                    tooltip: 'Xóa tìm kiếm',
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() => _query = '');
                                    },
                                  ),
                          ),
                        ),
                      ),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        child: Row(
                          children: [
                            for (final f in const [
                              ('all', 'Tất cả'),
                              ('reading', 'Đang đọc'),
                              ('new', 'Có chương mới'),
                              ('done', 'Đã xong'),
                            ])
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(f.$2),
                                  selected: _filter == f.$1,
                                  showCheckmark: false,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => _setFilter(f.$1),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: items.isEmpty
                            ? Center(
                                child: Text(
                                  _query.trim().isNotEmpty
                                      ? 'Không có truyện khớp "${_query.trim()}"'
                                      : 'Không có truyện trong mục này',
                                ),
                              )
                            : ListView(
                                padding: const EdgeInsets.all(16),
                                children: [
                                  for (final item in items) _card(item),
                                  if (hidden.isNotEmpty ||
                                      (_hideAdult && adultCount > 0))
                                    Card(
                                      child: ListTile(
                                        leading: Icon(
                                          _revealAdult
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined,
                                        ),
                                        title: Text(
                                          _revealAdult
                                              ? 'Đang hiện $adultCount truyện 18+'
                                              : 'Đã ẩn $adultCount truyện 18+',
                                        ),
                                        trailing: TextButton(
                                          onPressed: () => setState(
                                            () => _revealAdult = !_revealAdult,
                                          ),
                                          child: Text(
                                            _revealAdult ? 'Ẩn lại' : 'Hiện',
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  /// Thẻ "Đọc tiếp" ở đầu thư viện — trước đây là tab Đọc riêng.
  Widget _continueCard() {
    final url = _lastUrl!;
    final row = LibraryScreen.findContinueStory(url, _library);
    final resolvedStoryUrl =
        (row?['story_url'] as String?) ??
        (_lastStoryUrl?.isNotEmpty == true ? _lastStoryUrl : null) ??
        (url.startsWith('book:') ? BookUrl.storyOf(url) : null);
    final rowTitle = (row?['title'] as String?)?.trim();
    final resolvedTitle = (rowTitle != null && rowTitle.isNotEmpty)
        ? rowTitle
        : (_lastTitle?.trim().isNotEmpty == true ? _lastTitle!.trim() : null);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Card(
        child: ListTile(
          leading: const Icon(Icons.history),
          title: Text(
            LibraryScreen.continueLabel(
              lastUrl: url,
              savedTitle: _lastTitle,
              library: _library,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.arrow_forward),
          onTap: () =>
              openWebLink(
                context,
                url,
                storyUrl: resolvedStoryUrl,
                storyTitle: resolvedTitle,
              ).then((_) {
                if (mounted) _load();
              }),
        ),
      ),
    );
  }

  Widget _addButtons() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () =>
                  showPasteLinkDialog(context).then((_) => _load()),
              icon: const Icon(Icons.link),
              label: const Text('Dán link'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: 'Hỗ trợ EPUB, MOBI, FB2, TXT',
              child: OutlinedButton.icon(
                onPressed: () => pickAndImportBook(
                  context,
                  ref.read(appDbProvider),
                ).then((_) => _load()),
                icon: const Icon(Icons.file_open_outlined),
                label: const Text(
                  'Nhập sách (EPUB, TXT…)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(Map<String, dynamic> item) {
    final badge = LibraryScreen.newBadge(
      item['latest_chapter_url'] as String?,
      item['latest_chapter_title'] as String?,
      item['last_chapter_url'] as String?,
    );
    final storyUrl = item['story_url'] as String? ?? '';
    final total = _tocCounts[storyUrl];
    final source = LibraryScreen.sourceLabel(
      storyUrl,
      adapterDomain: ref.read(adapterRepoProvider).forUrl(storyUrl)?.domain,
    );
    final small = Theme.of(context).textTheme.bodySmall;
    final primary = Theme.of(context).colorScheme.primary;
    // Thẻ tự dựng thay vì ListTile: hai nút xếp dọc trong trailing của ListTile
    // bị giới hạn chiều cao và tràn ở cỡ chữ lớn.
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _open(item),
        onLongPress: () => _showItemMenu(item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 48,
                child: CoverImage(url: item['cover_url'] as String?),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item['title'] as String? ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 2),
                    // Máy để chữ to thì dòng "Đang đọc: 12/345" cần xuống
                    // dòng, cắt một dòng là mất đúng số chương cần thấy.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Có tổng số chương rồi thì "87/1363" đã nói chưa
                        // đọc hết; chấm nhỏ giữ tín hiệu, không lặp cả dòng.
                        if (badge != null && total != null)
                          Semantics(
                            label: 'Còn chương chưa đọc',
                            child: Padding(
                              padding: const EdgeInsets.only(top: 5, right: 6),
                              child: Icon(
                                Icons.circle,
                                key: ValueKey('new-dot-$storyUrl'),
                                size: 8,
                                color: primary,
                              ),
                            ),
                          ),
                        Expanded(
                          child: Text(
                            _subtitle(item),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: small,
                          ),
                        ),
                      ],
                    ),
                    if (source.isNotEmpty)
                      Text(
                        source,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small?.copyWith(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ),
                    if (_statusOf(item) != AppDb.statusReading)
                      Text(
                        _statusOf(item) == AppDb.statusCompleted
                            ? 'Đã đọc xong'
                            : 'Tạm ngừng theo dõi',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small?.copyWith(
                          color: Theme.of(context).colorScheme.secondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    // Chưa lưu được mục lục (không có tổng) thì dòng này là
                    // thông tin duy nhất báo còn chương chưa đọc.
                    if (badge != null && total == null)
                      Text(
                        badge,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: primary,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              // Cất nút Xoá khỏi mặt tiền thẻ để không bấm nhầm; thay bằng nút
              // Nghe nhanh và menu Tuỳ chọn đầy đủ (Mục lục, Tải, Kiểm tra, Xoá).
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.headphones_outlined),
                    tooltip: 'Nghe tiếp',
                    onPressed: () => unawaited(_listen(item)),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.more_vert),
                    tooltip: 'Tuỳ chọn',
                    onPressed: () => _showItemMenu(item),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
