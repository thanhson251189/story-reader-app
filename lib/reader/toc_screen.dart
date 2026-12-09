import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../fetcher/story_downloader.dart';
import '../fetcher/web_fetcher.dart';
import '../translate/cjk_utils.dart';
import 'reader_screen.dart';

class TocScreen extends ConsumerStatefulWidget {
  final String storyUrl;
  final String? currentChapterUrl;
  final String? storyTitle;

  /// true khi mục lục được mở trực tiếp từ ngoài màn đọc (Dán link, Thư viện,
  /// Tìm kiếm) — chạm vào chương phải `push` màn đọc (để bấm Back còn quay lại
  /// chọn chương khác), thay vì `pushReplacement` như khi đang ở trong màn đọc.
  final bool fromOutsideReader;

  const TocScreen({
    super.key,
    required this.storyUrl,
    this.currentChapterUrl,
    this.storyTitle,
    this.fromOutsideReader = false,
  });

  static String chapterLabel(String title, int number) {
    final t = title.trim();
    if (RegExp(r'^(chương|chapter)\b', caseSensitive: false).hasMatch(t)) {
      return t;
    }
    final rest = t.replaceFirst(RegExp(r'^\d+(?:\s*[:.,\-–]|\s*\n)\s*'), '');
    return rest.isEmpty ? 'Chương $number' : 'Chương $number: $rest';
  }

  static final Map<String, String> _foldMap = () {
    const from =
        'àáảãạăắằẳẵặâấầẩẫậèéẻẽẹêếềểễệìíỉĩịòóỏõọôốồổỗộơớờởỡợùúủũụưứừửữựỳýỷỹỵđ';
    const to =
        'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
    return {for (var i = 0; i < from.length; i++) from[i]: to[i]};
  }();

  static String fold(String s) {
    final b = StringBuffer();
    for (final r in s.toLowerCase().runes) {
      final c = String.fromCharCode(r);
      b.write(_foldMap[c] ?? c);
    }
    return b.toString();
  }

  // So khớp chương đang đọc với mục lục: bỏ qua khác biệt vô hại giữa URL
  // trang chương (location.href) và href trong mục lục. Quy tắc thật nằm ở
  // normalizeChapterUrl (core/models) để bộ dữ liệu dùng chung cho fillNav.
  static String normUrl(String url) => normalizeChapterUrl(url);

  @override
  ConsumerState<TocScreen> createState() => _TocScreenState();
}

class _TocScreenState extends ConsumerState<TocScreen> {
  static const _row = 48.0;

  List<ChapterRef> _chapters = [];
  List<String> _displayTitles = [];
  List<int> _numbers = [];
  Map<String, int> _indexByUrl = {};
  List<int> _view = [];
  Set<String> _cached = {};
  // URL chương đã từng mở (đã chuẩn hoá) — tô xám + dấu check.
  Set<String> _opened = {};
  bool _loading = true;
  String? _error;
  String? _title;
  bool _inLibrary = false;
  bool _savingLib = false;
  bool _downloading = false;
  bool _dlCancel = false;
  int _dlDone = 0;
  int _dlTotal = 0;
  String? _dlResult;
  bool _desc = false;
  String _query = '';
  final ScrollController _scroll = ScrollController();
  final TextEditingController _filterCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _title = widget.storyTitle?.trim().isEmpty == true
        ? null
        : widget.storyTitle?.trim();
    StoryDownloader.state.addListener(_onStoryDownload);
    _load();
  }

  void _onStoryDownload() {
    final s = StoryDownloader.state.value;
    if (!mounted || s == null || s.storyUrl != widget.storyUrl) return;
    setState(() {
      if (!s.running && s.message != null) _dlResult = s.message;
    });
    // Tải xong/dừng thì mục lục phải tô lại dấu "đã có trong máy".
    if (!s.running) unawaited(_load());
  }

  @override
  void dispose() {
    // Rời mục lục (Back hoặc mở chương) phải dừng tải. Không có cờ này thì vòng
    // lặp vẫn tải tiếp sau khi thanh tiến độ và nút Huỷ đã biến mất.
    _dlCancel = true;
    StoryDownloader.state.removeListener(_onStoryDownload);
    _scroll.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }

  /// Nghỉ [seconds] giây, nhưng thoát trong vòng 1 giây nếu user huỷ hoặc rời màn.
  /// true = nghỉ hết; false = đã huỷ.
  Future<bool> _pause(int seconds) async {
    for (var s = 0; s < seconds && !_dlCancel; s++) {
      await Future.delayed(const Duration(seconds: 1));
    }
    return !_dlCancel;
  }

  Future<void> _load({bool force = false}) async {
    if (force || _error != null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final db = ref.read(appDbProvider);
    var chapters = force ? <ChapterRef>[] : await db.getToc(widget.storyUrl);
    try {
      if (chapters.isEmpty) {
        final adapter = ref.read(adapterRepoProvider).forUrl(widget.storyUrl);
        if (adapter == null) throw Exception('Chưa có adapter cho trang này');
        final info = await ref
            .read(webFetcherProvider)
            .fetchStory(widget.storyUrl, adapter);
        if (!info.tocComplete) throw IncompleteTocException();
        chapters = info.chapters;
        _title = info.title;
        await db.saveStoryInfo(
          widget.storyUrl,
          info,
          lastChapterUrl: widget.currentChapterUrl,
        );
      }
      if (_title == null || _title!.isEmpty) {
        try {
          final lib = await db.getLibrary();
          for (final row in lib) {
            if (sameChapterUrl(row['story_url'] as String?, widget.storyUrl)) {
              final savedTitle = (row['title'] as String? ?? '').trim();
              if (savedTitle.isNotEmpty) _title = savedTitle;
              _inLibrary = true;
              break;
            }
          }
        } catch (_) {}
      } else {
        try {
          _inLibrary = await db.isInLibrary(widget.storyUrl);
        } catch (_) {}
      }
      final cached = await db.getCachedChapterUrls();
      final opened = await db.openedChapterUrls();
      final displayTitles = await _buildDisplayTitles(chapters);
      if (!mounted) return;
      setState(() {
        _chapters = chapters;
        _displayTitles = displayTitles;
        _cached = cached.map(TocScreen.normUrl).toSet();
        _opened = opened.map(TocScreen.normUrl).toSet();
        _loading = false;
        _error = null;
        _numbers = [
          for (var i = 0; i < chapters.length; i++)
            WebFetcher.trailingNumber(chapters[i].url) ?? i + 1,
        ];
        _indexByUrl = {
          for (var i = 0; i < chapters.length; i++)
            TocScreen.normUrl(chapters[i].url): i,
        };
        _rebuildView();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpToCurrent();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = friendlyError(e);
      });
    }
  }

  Future<List<String>> _buildDisplayTitles(List<ChapterRef> chapters) async {
    final hasCn = chapters.take(5).any((c) => CjkUtils.isChineseShort(c.title));
    if (!hasCn) return [for (final c in chapters) c.title];
    final tr = ref.read(translationServiceProvider);
    final override = await tr.getStoryModeOverride(widget.storyUrl);
    if (override?.name == 'off') return [for (final c in chapters) c.title];
    if (override == null) {
      final settings = await tr.loadSettings();
      if (!settings.autoChinese || settings.defaultMode.name == 'off') {
        return [for (final c in chapters) c.title];
      }
    }
    await tr.dict.ensureLoaded();
    final glossary = await ref
        .read(appDbProvider)
        .getGlossary(storyUrl: widget.storyUrl);
    final storyNames = <String, String>{};
    final globalNames = <String, String>{};
    for (final g in glossary) {
      if (g.isGlobal) {
        globalNames[g.source] = g.target;
      } else {
        storyNames[g.source] = g.target;
      }
    }
    return [
      for (final c in chapters)
        CjkUtils.isChineseShort(c.title)
            ? tr.converter.convertText(
                c.title,
                storyNames: storyNames,
                globalNames: globalNames,
                normalizeHeading: true,
              )
            : c.title,
    ];
  }

  Future<void> _downloadAhead(int count) async {
    if (count < 0 || count >= 50) {
      // Tải cả truyện hoặc tải gói lớn (50–100 chương) chạy ở StoryDownloader
      // tầng nền để bấm Back hoặc mở chương đọc tiếp vẫn tải đủ, không bị huỷ
      // ngầm khi rời màn Mục lục.
      if (StoryDownloader.running) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Đang tải một truyện khác, chờ xong đã'),
          ),
        );
        return;
      }
      var translateAi = false;
      final tr = ref.read(translationServiceProvider);
      final hasCn = _chapters
          .take(3)
          .any((c) => CjkUtils.isChineseShort(c.title));
      if (hasCn) {
        final s = await tr.loadSettings();
        if (s.aiConfig.hasKey && mounted) {
          final pick = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Tải kèm dịch AI?'),
              content: const Text(
                'Truyện tiếng Trung: bạn có muốn AI dịch sẵn các chương khi tải không? '
                '(Sẽ tốn lượt API theo số chương tải.)',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Chỉ tải gốc'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Tải + Dịch AI'),
                ),
              ],
            ),
          );
          if (pick == null || !mounted) return;
          translateAi = pick;
        }
      }
      var started = false;
      final ok = await StoryDownloader.start(
        db: ref.read(appDbProvider),
        fetcher: ref.read(webFetcherProvider),
        adapters: ref.read(adapterRepoProvider),
        storyUrl: widget.storyUrl,
        fromChapterUrl: widget.currentChapterUrl,
        maxCount: count < 0 ? null : count,
        translator: tr,
        translateWithAi: translateAi,
        onStarted: () {
          started = true;
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                count < 0
                    ? 'Đang tải cả truyện ở nền. Có thể mở chương đọc bình thường.'
                    : 'Đang tải $count chương ở nền. Có thể mở chương đọc bình thường.',
              ),
            ),
          );
        },
      );
      if (!mounted || ok || started) return;
      final msg = StoryDownloader.state.value?.message;
      if (msg != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
      }
      return;
    }
    if (_downloading || _chapters.isEmpty) return;
    setState(() {
      _downloading = true;
      _dlCancel = false;
      _dlDone = 0;
      _dlTotal = count;
      _dlResult = null;
    });
    final db = ref.read(appDbProvider);
    final fetcher = ref.read(webFetcherProvider);
    var start = 0;
    if (widget.currentChapterUrl != null) {
      final cur = TocScreen.normUrl(widget.currentChapterUrl!);
      final i = _chapters.indexWhere((c) => TocScreen.normUrl(c.url) == cur);
      if (i >= 0) start = i;
    }
    var downloaded = 0;
    var already = 0;
    var covered = 0;
    var fail = 0;
    var streak = 0;
    var challenges = 0;
    var pace = 5;
    String? lastErr;
    var i = start;
    while (i < _chapters.length && covered < count && !_dlCancel) {
      final url = _chapters[i].url;
      if (_cached.contains(TocScreen.normUrl(url))) {
        // Đã có trong máy vẫn ghim, và tính vào N chương được yêu cầu. Không
        // tính thì "Tải 5 chương tiếp" bỏ qua chương có sẵn rồi tải thêm cho
        // đủ 5 chương mới — xa hơn đoạn user vừa xin.
        await db.pinChapter(url);
        if (_dlCancel) break;
        already++;
        covered++;
        i++;
        if (mounted) setState(() => _dlDone = covered);
        continue;
      }
      final adapter = ref.read(adapterRepoProvider).forUrl(url);
      if (adapter == null) break;
      try {
        final c = await fetcher.fetchChapter(url, adapter);
        // Cache kèm chương trước/sau suy từ mục lục: thiếu next_url thì chuỗi
        // tải trước và nghe nền dừng ở chương này.
        await db.cacheChapter(await db.fillNav(c));
        await db.pinChapter(url);
        downloaded++;
        if (_dlCancel) {
          if (mounted) {
            setState(() {
              _cached.add(TocScreen.normUrl(url));
              _cached.add(TocScreen.normUrl(c.url));
            });
          }
          break;
        }
        covered++;
        streak = 0;
        i++;
        if (mounted) {
          setState(() {
            _cached.add(TocScreen.normUrl(url));
            _cached.add(TocScreen.normUrl(c.url));
            _dlDone = covered;
          });
        }
      } on ChallengeException {
        fail++;
        challenges++;
        lastErr = 'trang chặn bot';
        if (challenges >= 8) break;
        // Nguồn chặn bot theo số lượt tải: nghỉ dài rồi thử lại đúng chương.
        pace = (pace + 2).clamp(5, 15);
        if (!await _pause(60)) break;
        continue;
      } catch (e) {
        fail++;
        lastErr = e.toString().replaceFirst('Exception: ', '');
        // 3 lần hỏng liên tiếp thường là bị chặn — dừng để khỏi đập tiếp.
        if (++streak >= 3) break;
        i++;
        if (!await _pause(5)) break;
      }
      if (_dlCancel) break;
      // Nhịp tối thiểu bằng prefetcher (5s) để tránh bị chặn. Nghỉ từng giây
      // để Huỷ / rời màn có hiệu lực, không chờ hết 5–15s mới dừng.
      if (covered < count && i < _chapters.length) {
        if (!await _pause(pace)) break;
      }
    }
    if (!mounted) return;
    final err = fail > 0 ? ', $fail lỗi: $lastErr' : '';
    final String msg;
    if (_dlCancel) {
      msg = downloaded > 0
          ? 'Đã huỷ, tải được $downloaded chương$err'
          : 'Đã huỷ$err';
    } else if (downloaded == 0 && already > 0 && fail == 0) {
      msg = 'Đã có đủ $already chương trong máy';
    } else if (already > 0 && downloaded > 0) {
      msg = 'Đã xong $covered chương, tải mới $downloaded$err';
    } else {
      msg = 'Đã tải $downloaded chương$err';
    }
    setState(() {
      _downloading = false;
      _dlResult = msg;
    });
  }

  Future<void> _addToLibraryFromToc() async {
    if (_savingLib || _chapters.isEmpty) return;
    if (_inLibrary) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Đã nằm trong thư viện')));
      return;
    }
    setState(() => _savingLib = true);
    try {
      final db = ref.read(appDbProvider);
      final title = (_title != null && _title!.trim().isNotEmpty)
          ? _title!.trim()
          : (Uri.tryParse(widget.storyUrl)?.pathSegments.lastOrNull ??
                'Truyện đã lưu');
      final lastUrl = widget.currentChapterUrl ?? _chapters.first.url;
      await db.upsertLibrary(
        storyUrl: widget.storyUrl,
        title: title,
        lastChapterUrl: lastUrl,
      );
      if (_chapters.isNotEmpty) {
        final latest = _chapters.last;
        await db.setLatestChapter(widget.storyUrl, latest.url, latest.title);
      }
      if (!mounted) return;
      setState(() => _inLibrary = true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Đã lưu "$title" vào thư viện')));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không lưu được: ${friendlyError(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingLib = false);
    }
  }

  Future<void> _jumpDialog() async {
    if (_chapters.isEmpty) return;
    final target = await showDialog<int>(
      context: context,
      builder: (_) => _JumpChapterDialog(total: _chapters.length),
    );
    if (target == null || !mounted || !_scroll.hasClients) return;
    // Tìm theo số chương hiển thị trước; không khớp thì dùng chỉ số thứ tự.
    var ci = _numbers.indexOf(target);
    if (ci < 0) ci = (target - 1).clamp(0, _chapters.length - 1);
    final vi = _view.indexOf(ci);
    if (vi < 0) return;
    _scroll.jumpTo(
      (vi * _row - _row).clamp(0.0, _scroll.position.maxScrollExtent),
    );
  }

  String _label(int i) {
    final title = i < _displayTitles.length
        ? _displayTitles[i]
        : _chapters[i].title;
    return TocScreen.chapterLabel(title, _numbers[i]);
  }

  void _rebuildView() {
    var idx = List<int>.generate(_chapters.length, (i) => i);
    if (_desc) idx = idx.reversed.toList();
    final q = _query.trim();
    if (q.isNotEmpty) {
      final f = TocScreen.fold(q);
      idx = idx
          .where(
            (i) =>
                '${_numbers[i]}'.contains(q) ||
                TocScreen.fold(_label(i)).contains(f),
          )
          .toList();
    }
    _view = idx;
  }

  void _jumpToCurrent() {
    final url = widget.currentChapterUrl;
    if (url == null || !_scroll.hasClients) return;
    final ci = _indexByUrl[TocScreen.normUrl(url)];
    if (ci == null) return;
    final vi = _view.indexOf(ci);
    if (vi < 0) return;
    _scroll.jumpTo(
      (vi * _row - 2 * _row).clamp(0.0, _scroll.position.maxScrollExtent),
    );
  }

  void _toggleSort() {
    final top = _view.isEmpty
        ? null
        : _view[(_scroll.hasClients ? _scroll.offset / _row : 0).floor().clamp(
            0,
            _view.length - 1,
          )];
    setState(() {
      _desc = !_desc;
      _rebuildView();
    });
    if (top == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final vi = _view.indexOf(top);
      if (vi >= 0) {
        _scroll.jumpTo(
          (vi * _row).clamp(0.0, _scroll.position.maxScrollExtent),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final currentNorm = widget.currentChapterUrl == null
        ? null
        : TocScreen.normUrl(widget.currentChapterUrl!);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _title ?? 'Mục lục',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.pin_outlined),
            tooltip: 'Nhảy tới chương',
            onPressed: _chapters.isEmpty ? null : _jumpDialog,
          ),
          IconButton(
            icon: Icon(_desc ? Icons.arrow_downward : Icons.arrow_upward),
            tooltip: 'Đảo thứ tự chương',
            onPressed: _chapters.isEmpty ? null : _toggleSort,
          ),
          if (!widget.storyUrl.startsWith('book:')) ...[
            IconButton(
              icon: _savingLib
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      _inLibrary ? Icons.bookmark : Icons.bookmark_add_outlined,
                    ),
              tooltip: _inLibrary ? 'Đã trong thư viện' : 'Lưu vào thư viện',
              onPressed: _loading || _savingLib || _chapters.isEmpty
                  ? null
                  : _addToLibraryFromToc,
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Làm mới mục lục',
              onPressed: _loading || _downloading
                  ? null
                  : () => _load(force: true),
            ),
            PopupMenuButton<int>(
              icon: _downloading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download),
              tooltip: 'Tải trước chương',
              enabled: !_downloading,
              onSelected: _downloadAhead,
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: -1,
                  child: Text('Tải cả truyện (chạy nền)'),
                ),
                PopupMenuItem(value: 5, child: Text('Tải 5 chương tiếp')),
                PopupMenuItem(
                  value: 50,
                  child: Text('Tải 50 chương tiếp (chạy nền)'),
                ),
                PopupMenuItem(
                  value: 100,
                  child: Text('Tải 100 chương tiếp (chạy nền)'),
                ),
              ],
            ),
          ],
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _load,
                      child: const Text('Thử lại'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (StoryDownloader.state.value case final dl?
                    when dl.storyUrl == widget.storyUrl && dl.running)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: LinearProgressIndicator(
                            value: dl.total == 0 ? null : dl.done / dl.total,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text('${dl.done}/${dl.total}'),
                        TextButton(
                          onPressed: StoryDownloader.cancel,
                          child: const Text('Dừng'),
                        ),
                      ],
                    ),
                  ),
                if (_downloading)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: LinearProgressIndicator(
                            value: _dlTotal == 0 ? null : _dlDone / _dlTotal,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text('$_dlDone/$_dlTotal'),
                        TextButton(
                          onPressed: () => setState(() => _dlCancel = true),
                          child: const Text('Huỷ'),
                        ),
                      ],
                    ),
                  ),
                if (_dlResult != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _dlResult!,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          tooltip: 'Ẩn kết quả tải',
                          onPressed: () => setState(() => _dlResult = null),
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: TextField(
                    controller: _filterCtrl,
                    onChanged: (v) => setState(() {
                      _query = v;
                      _rebuildView();
                    }),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 20),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      hintText: 'Lọc theo số hoặc tên chương',
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              tooltip: 'Xóa bộ lọc',
                              onPressed: () => setState(() {
                                _filterCtrl.clear();
                                _query = '';
                                _rebuildView();
                              }),
                            ),
                    ),
                  ),
                ),
                Expanded(
                  child: _view.isEmpty
                      ? const Center(child: Text('Không có chương khớp bộ lọc'))
                      : Scrollbar(
                          controller: _scroll,
                          thumbVisibility: true,
                          interactive: true,
                          thickness: 6,
                          radius: const Radius.circular(3),
                          child: ListView.builder(
                            controller: _scroll,
                            itemExtent: _row,
                            itemCount: _view.length,
                            itemBuilder: (_, vi) {
                              final i = _view[vi];
                              final c = _chapters[i];
                              final isCurrent =
                                  currentNorm != null &&
                                  TocScreen.normUrl(c.url) == currentNorm;
                              // Chương đã từng mở: tô xám. Icon cached ưu tiên
                              // hơn vì chỉ dẫn chuyện có thể đọc offline.
                              final isRead =
                                  !isCurrent &&
                                  _opened.contains(TocScreen.normUrl(c.url));
                              final isCached = _cached.contains(
                                TocScreen.normUrl(c.url),
                              );
                              return ListTile(
                                dense: true,
                                title: Text(
                                  _label(i),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: isCurrent
                                      ? TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primary,
                                          fontWeight: FontWeight.bold,
                                        )
                                      : (isRead
                                            ? TextStyle(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              )
                                            : null),
                                ),
                                trailing: (!isRead && !isCached)
                                    ? null
                                    : Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (isRead)
                                            Tooltip(
                                              message: 'Đã đọc',
                                              child: Icon(
                                                Icons.check_circle_outline,
                                                size: 17,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .outline,
                                              ),
                                            ),
                                          if (isRead && isCached)
                                            const SizedBox(width: 4),
                                          if (isCached)
                                            const Tooltip(
                                              message: 'Đã tải sẵn trong máy',
                                              child: Icon(
                                                Icons.offline_pin,
                                                size: 17,
                                                color: Colors.green,
                                              ),
                                            ),
                                        ],
                                      ),
                                onTap: () {
                                  final route = MaterialPageRoute(
                                    builder: (_) => ReaderScreen(
                                      url: c.url,
                                      storyUrl: widget.storyUrl,
                                      storyTitle: _title,
                                    ),
                                  );
                                  if (widget.fromOutsideReader) {
                                    Navigator.push(context, route).then((_) {
                                      if (mounted) _load();
                                    });
                                  } else {
                                    Navigator.pushReplacement(context, route);
                                  }
                                },
                              );
                            },
                          ),
                        ),
                ),
              ],
            ),
    );
  }
}

class _JumpChapterDialog extends StatefulWidget {
  final int total;
  const _JumpChapterDialog({required this.total});

  @override
  State<_JumpChapterDialog> createState() => _JumpChapterDialogState();
}

class _JumpChapterDialogState extends State<_JumpChapterDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nhảy tới chương'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          hintText: 'Nhập số thứ tự (1 – ${widget.total})',
        ),
        onSubmitted: (v) => Navigator.pop(context, int.tryParse(v.trim())),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Huỷ'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, int.tryParse(_ctrl.text.trim())),
          child: const Text('Đi tới'),
        ),
      ],
    );
  }
}
