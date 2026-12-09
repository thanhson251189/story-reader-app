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
    StoryDownloader.state.removeListener(_onStoryDownload);
    _scroll.dispose();
    _filterCtrl.dispose();
    super.dispose();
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
    if (_chapters.isEmpty) return;
    // Mọi mức tải (5/50/100 chương hoặc cả truyện) đều chạy qua StoryDownloader
    // tầng nền để bấm Back hoặc mở chương đọc tiếp vẫn tải đủ, không bị huỷ.
    if (StoryDownloader.running) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đang tải một truyện khác, chờ xong đã')),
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
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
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
              onPressed: _loading ? null : () => _load(force: true),
            ),
            PopupMenuButton<int>(
              icon:
                  (StoryDownloader.running &&
                      StoryDownloader.state.value?.storyUrl == widget.storyUrl)
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download),
              tooltip: 'Tải trước chương',
              enabled: !StoryDownloader.running,
              onSelected: _downloadAhead,
              itemBuilder: (_) => const [
                PopupMenuItem(value: -1, child: Text('Tải cả truyện')),
                PopupMenuItem(value: 5, child: Text('Tải 5 chương tiếp')),
                PopupMenuItem(value: 50, child: Text('Tải 50 chương tiếp')),
                PopupMenuItem(value: 100, child: Text('Tải 100 chương tiếp')),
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
