import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../adapters/adapter_repository.dart';
import '../core/cover_image.dart';
import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../fetcher/web_fetcher.dart';
import '../fetcher/webview_fallback_screen.dart';
import '../reader/reader_screen.dart';
import '../reader/toc_screen.dart';
import '../sources/registry.dart';
import '../sources/source_login_screen.dart';
import '../sources/sources_screen.dart';

enum _Status { loading, done, error }

class _SourceState {
  _Status status = _Status.loading;
  bool active = false;
  List<SearchResult> results = [];
  String? error;
  bool blocked = false;
}

class SearchScreen extends ConsumerStatefulWidget {
  /// Tab đang hiện: quay lại tab phải đọc lại nguồn (cài/xoá nguồn ở tab khác
  /// không tự rebuild màn này vì nằm trong IndexedStack).
  final bool active;
  const SearchScreen({super.key, this.active = true});

  // null nghĩa là chọn tất cả; tập rỗng là không chọn nguồn nào.
  static Set<String>? toggleSource(
    Set<String>? picked,
    String domain,
    List<String> all,
  ) {
    final base = picked == null ? {...all} : {...picked};
    if (!base.remove(domain)) base.add(domain);
    return base.length == all.length ? null : base;
  }

  static String summary(Set<String>? picked) => picked == null
      ? 'Tất cả nguồn'
      : picked.isEmpty
      ? 'Chưa chọn nguồn'
      : picked.length == 1
      ? picked.first
      : '${picked.length} nguồn đã chọn';

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _q = TextEditingController();
  Set<String>? _picked;
  bool _pickerOpen = false;
  int _gen = 0;
  bool _searched = false;
  String? _opening;
  final Map<String, _SourceState> _states = {};
  // Nguồn đang thu gọn; lần tìm mới mở lại hết.
  final Set<String> _collapsed = {};
  Map<String, String> _names = {};
  Set<String> _saved = {};
  final Set<String> _saving = {};
  bool _hideAdult = false;
  bool _installingDefaults = false;
  Set<String> _adultDomains = {};
  late final AdapterRepository _adapterRepo;

  @override
  void initState() {
    super.initState();
    _adapterRepo = ref.read(adapterRepoProvider);
    _adapterRepo.addListener(_onAdaptersChanged);
    unawaited(_loadMeta());
  }

  void _onAdaptersChanged() {
    if (!mounted) return;
    setState(() {});
    unawaited(_loadMeta());
  }

  @override
  void didUpdateWidget(SearchScreen old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      setState(() {});
      unawaited(_loadMeta());
    }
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
      await _loadMeta();
    } finally {
      if (mounted) setState(() => _installingDefaults = false);
    }
  }

  Future<void> _openSources() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SourcesScreen()),
    );
    if (!mounted) return;
    setState(() {});
    await _loadMeta();
  }

  Future<void> _loadMeta() async {
    final db = ref.read(appDbProvider);
    final overrides = await loadAdapterNames(db);
    final cache = await db.getSetting('registryIndexCache');
    final lib = await db.getLibrary();
    final hideAdult = await SourceRegistry.hideAdultEnabled(db);
    final adult = await SourceRegistry.adultDomains(db);
    if (!mounted) return;
    setState(() {
      _names = SourceRegistry.namesFromCache(cache, overrides);
      _saved = lib.map((e) => e['story_url'] as String).toSet();
      _hideAdult = hideAdult;
      _adultDomains = adult;
    });
  }

  String _label(SourceAdapter a) => SourceRegistry.labelFor(a.domain, _names);

  bool _isSaved(String url) => _saved.any((s) => sameChapterUrl(s, url));

  @override
  void dispose() {
    _adapterRepo.removeListener(_onAdaptersChanged);
    _q.dispose();
    super.dispose();
  }

  List<SourceAdapter> get _adapters => ref.read(adapterRepoProvider).all;

  List<SourceAdapter> get _supported => _adapters
      .where(
        (a) =>
            a.searchUrl != null &&
            !(_hideAdult &&
                SourceRegistry.isAdultHost(a.domain, _adultDomains)),
      )
      .toList();

  // Tab nằm trong IndexedStack: công tắc ẩn 18+ đổi ở Cài đặt không tự
  // làm mới màn này. Đọc lại trước mỗi lần tìm / mở danh sách nguồn.
  Future<void> _refreshAdult() async {
    final db = ref.read(appDbProvider);
    final hide = await SourceRegistry.hideAdultEnabled(db);
    final adult = await SourceRegistry.adultDomains(db);
    if (!mounted) return;
    final changed =
        hide != _hideAdult ||
        adult.length != _adultDomains.length ||
        !adult.containsAll(_adultDomains);
    if (!changed) return;
    setState(() {
      _hideAdult = hide;
      _adultDomains = adult;
    });
  }

  Future<void> _run() async {
    await _refreshAdult();
    if (!mounted) return;
    final q = _q.text.trim();
    if (q.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Nhập từ khoá trước đã')));
      return;
    }
    final picked = _picked;
    final targets = _supported
        .where((a) => picked == null || picked.contains(a.domain))
        .toList();
    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _supported.isEmpty
                ? 'Chưa có nguồn nào hỗ trợ tìm kiếm'
                : 'Chưa chọn nguồn nào để tìm',
          ),
          action: _supported.isEmpty
              ? SnackBarAction(label: 'Cài nguồn', onPressed: _openSources)
              : null,
        ),
      );
      return;
    }
    final gen = ++_gen;
    setState(() {
      _searched = true;
      _pickerOpen = false;
      _states.clear();
      _collapsed.clear();
      for (final a in targets) {
        _states[a.domain] = _SourceState();
      }
    });
    final queue = [...targets];
    Future<void> worker() async {
      while (queue.isNotEmpty && gen == _gen) {
        final a = queue.removeAt(0);
        if (mounted && gen == _gen) {
          setState(() => _states[a.domain]?.active = true);
        }
        try {
          final r = await ref.read(webFetcherProvider).searchStories(q, a);
          if (gen != _gen || !mounted) return;
          setState(() {
            _states[a.domain]!
              ..active = false
              ..status = _Status.done
              ..results = r;
          });
        } catch (e) {
          if (gen != _gen || !mounted) return;
          setState(() {
            _states[a.domain]!
              ..active = false
              ..status = _Status.error
              ..blocked = e is ChallengeException
              ..error = friendlyError(e);
          });
        }
      }
    }

    // Mỗi nguồn một headless webview; giới hạn 2 để máy yếu không nghẽn.
    await Future.wait([worker(), worker()]);
  }

  Future<Map<String, dynamic>?> _viaWebView(String url, String js) =>
      Navigator.push<Map<String, dynamic>>(
        context,
        MaterialPageRoute(
          builder: (_) => WebViewFallbackScreen(url: url, extractJs: js),
        ),
      );

  Future<void> _searchViaWebView(SourceAdapter a) async {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    final map = await _viaWebView(
      WebFetcher.searchUrlFor(a, q),
      WebFetcher.searchJs(a),
    );
    if (map == null || !mounted) return;
    setState(() {
      _states[a.domain]!
        ..status = _Status.done
        ..blocked = false
        ..results = WebFetcher.parseSearch(map);
    });
  }

  Future<void> _openStory(SearchResult r, SourceAdapter a) async {
    if (_opening != null) return;
    setState(() => _opening = r.url);
    try {
      NovelInfo info;
      try {
        info = await ref.read(webFetcherProvider).fetchStory(r.url, a);
      } on ChallengeException {
        final map = await _viaWebView(r.url, WebFetcher.storyJs(a));
        if (map == null || !mounted) return;
        info = WebFetcher.parseStory(map);
      }
      final db = ref.read(appDbProvider);
      await db.saveTocUnlessShorter(r.url, info);
      final lib = await db.getLibrary();
      final saved = lib
          .where((e) => sameChapterUrl(e['story_url'] as String?, r.url))
          .firstOrNull;
      final storyUrl = saved?['story_url'] as String? ?? r.url;
      final last = saved?['last_chapter_url'] as String?;
      final storyTitle = info.title.trim().isEmpty
          ? (r.title.trim().isEmpty ? 'Truyện đang đọc' : r.title.trim())
          : info.title.trim();
      final url =
          last ?? (info.chapters.isEmpty ? r.url : info.chapters.first.url);
      // Đồng nhất với tab Khám phá: chọn mở đọc một truyện thì tự lưu vào Thư
      // viện để người dùng đọc xong thoát ra không bị mất dấu truyện vừa đọc.
      if (saved == null) {
        try {
          await db.upsertLibrary(
            storyUrl: storyUrl,
            title: storyTitle,
            coverUrl: info.coverUrl ?? r.coverUrl,
            lastChapterUrl: url,
          );
          if (info.chapters.isNotEmpty) {
            final latest = info.chapters.last;
            await db.setLatestChapter(storyUrl, latest.url, latest.title);
          }
          if (mounted) setState(() => _saved.add(storyUrl));
        } catch (_) {}
      }
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ReaderScreen(
            url: url,
            storyUrl: storyUrl,
            storyTitle: storyTitle,
          ),
        ),
      );
      await _loadMeta();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không mở được truyện: ${friendlyError(e)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<void> _openStoryToc(SearchResult r) async {
    if (_opening != null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TocScreen(
          storyUrl: r.url,
          storyTitle: r.title,
          fromOutsideReader: true,
        ),
      ),
    );
    if (mounted) await _loadMeta();
  }

  /// Lưu ngay tên truyện đã có. Không chờ tải hết mục lục — tải chương đầu
  /// chạy sau, lỗi thì vẫn giữ truyện trong thư viện và nói rõ.
  Future<void> _save(SearchResult r, SourceAdapter a) async {
    if (_saving.contains(r.url)) return;
    final db = ref.read(appDbProvider);
    if (_isSaved(r.url) || await db.isInLibrary(r.url)) {
      if (!mounted) return;
      setState(() => _saved.add(r.url));
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Đã nằm trong thư viện')));
      return;
    }
    _saving.add(r.url);
    try {
      final title = r.title.trim().isEmpty ? 'Truyện đã lưu' : r.title.trim();
      String? last;
      try {
        final toc = await db.getToc(r.url);
        if (toc.isNotEmpty) last = toc.first.url;
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Không đọc được mục lục đã lưu: ${friendlyError(e)}',
              ),
            ),
          );
        }
      }
      try {
        await db.upsertLibrary(
          storyUrl: r.url,
          title: title,
          coverUrl: r.coverUrl,
          lastChapterUrl: last,
        );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Không lưu được: ${friendlyError(e)}')),
          );
        }
        return;
      }
      if (!mounted) return;
      setState(() => _saved.add(r.url));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Đã lưu "$title" vào thư viện')));
      if (last != null) return;
      try {
        final info = await ref.read(webFetcherProvider).fetchStory(r.url, a);
        final wrote = await db.saveTocUnlessShorter(r.url, info);
        final chapters = wrote ? info.chapters : await db.getToc(r.url);
        if (chapters.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Đã lưu tên truyện. Chưa lấy được chương đầu — mở truyện khi có mạng.',
                ),
              ),
            );
          }
          return;
        }
        await db.touchLibrary(r.url, chapters.first.url);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Đã lưu tên truyện. Chưa lấy được chương đầu: ${friendlyError(e)}',
              ),
            ),
          );
        }
      }
    } finally {
      _saving.remove(r.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final unsupported = _adapters
        .where(
          (a) =>
              a.searchUrl == null &&
              !(_hideAdult &&
                  SourceRegistry.isAdultHost(a.domain, _adultDomains)),
        )
        .toList();
    final noSearchSources = _supported.isEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('Tìm kiếm')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _q,
                    textInputAction: TextInputAction.search,
                    autocorrect: false,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Tên truyện, tác giả...',
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _q.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear),
                              tooltip: 'Xoá từ khoá',
                              onPressed: () => setState(() => _q.clear()),
                            ),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _run(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _run, child: const Text('Tìm')),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              onPressed: () {
                setState(() => _pickerOpen = !_pickerOpen);
                if (_pickerOpen) unawaited(_refreshAdult());
              },
              icon: Icon(
                _pickerOpen ? Icons.arrow_drop_up : Icons.arrow_drop_down,
              ),
              label: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  SearchScreen.summary(_picked),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          if (_pickerOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Card(
                margin: EdgeInsets.zero,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        children: [
                          CheckboxListTile(
                            dense: true,
                            title: const Text('Tất cả nguồn'),
                            value: _picked == null,
                            onChanged: (v) => setState(
                              () => _picked = v == true ? null : <String>{},
                            ),
                          ),
                          for (final a in _supported)
                            CheckboxListTile(
                              dense: true,
                              title: Text(_label(a)),
                              value:
                                  _picked == null ||
                                  _picked!.contains(a.domain),
                              onChanged: (_) => setState(() {
                                _picked = SearchScreen.toggleSource(
                                  _picked,
                                  a.domain,
                                  _supported.map((x) => x.domain).toList(),
                                );
                              }),
                            ),
                        ],
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => setState(() => _pickerOpen = false),
                        child: const Text('Đóng'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (unsupported.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                'Chưa hỗ trợ tìm: ${unsupported.map(_label).join(', ')}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _pickerOpen
                  ? () => setState(() => _pickerOpen = false)
                  : null,
              child: !_searched
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.travel_explore,
                              size: 64,
                              color: Theme.of(context).colorScheme.outline,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              noSearchSources
                                  ? 'Chưa cài nguồn để tìm'
                                  : 'Tìm truyện trong các nguồn',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              noSearchSources
                                  ? 'Bấm Cài nhanh bên dưới để cài bộ nguồn mặc định, '
                                        'hoặc vào Nguồn truyện để chọn riêng.'
                                  : 'Nhập từ khoá rồi bấm Tìm. Chạm tên truyện để '
                                        'đọc ngay, hoặc bấm biểu tượng danh sách để chọn chương.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            if (noSearchSources) ...[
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
                                    onPressed: _openSources,
                                    icon: const Icon(Icons.dns_outlined),
                                    label: const Text('Cài nguồn truyện'),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        for (final a in _adapters.where(
                          (x) => _states.containsKey(x.domain),
                        ))
                          _sourceSection(a),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sourceSection(SourceAdapter a) {
    final s = _states[a.domain]!;
    final collapsed = _collapsed.contains(a.domain);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Bấm cả dòng tiêu đề để thu/mở; mũi tên cùng kiểu với nút chọn nguồn.
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() {
            collapsed ? _collapsed.remove(a.domain) : _collapsed.add(a.domain);
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: Row(
              children: [
                Text(_label(a), style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(width: 8),
                if (s.status == _Status.loading)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      if (!s.active) ...[
                        const SizedBox(width: 6),
                        Text(
                          'Đang chờ…',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  )
                else if (s.status == _Status.done)
                  Text(
                    '${s.results.length} kết quả',
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                else
                  Icon(
                    Icons.warning_amber,
                    size: 16,
                    color: Theme.of(context).colorScheme.error,
                  ),
                const Spacer(),
                Icon(
                  collapsed ? Icons.arrow_drop_down : Icons.arrow_drop_up,
                  color: Theme.of(context).colorScheme.outline,
                ),
              ],
            ),
          ),
        ),
        if (!collapsed && s.status == _Status.error)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Nguồn này không trả kết quả: ${s.error}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (s.blocked)
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        spacing: 4,
                        children: [
                          if (a.loginUrl != null)
                            TextButton.icon(
                              onPressed: () async {
                                final names = await loadAdapterNames(
                                  ref.read(appDbProvider),
                                );
                                if (!mounted) return;
                                await openSourceLogin(
                                  context,
                                  a,
                                  names[a.domain] ?? a.domain,
                                );
                                if (mounted) unawaited(_run());
                              },
                              icon: const Icon(Icons.login),
                              label: const Text('Đăng nhập'),
                            ),
                          TextButton.icon(
                            onPressed: () => _searchViaWebView(a),
                            icon: const Icon(Icons.open_in_browser),
                            label: const Text('Mở WebView'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (!collapsed && s.status == _Status.done && s.results.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Không tìm thấy truyện khớp.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (!collapsed)
          for (final r in s.results)
            Card(
              child: ListTile(
                leading: CoverImage(url: r.coverUrl, width: 40, height: 56),
                title: Text(
                  r.title.trim().isEmpty ? 'Không có tên' : r.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Chọn chương (Mục lục)',
                      icon: const Icon(Icons.list),
                      onPressed: _opening != null
                          ? null
                          : () => _openStoryToc(r),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _isSaved(r.url)
                          ? 'Đã trong thư viện'
                          : 'Lưu vào thư viện',
                      icon: Icon(
                        _isSaved(r.url)
                            ? Icons.bookmark
                            : Icons.bookmark_add_outlined,
                      ),
                      onPressed: () => _save(r, a),
                    ),
                    if (_opening == r.url)
                      const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      const Icon(Icons.arrow_forward),
                  ],
                ),
                onTap: () => _openStory(r, a),
              ),
            ),
        const SizedBox(height: 16),
      ],
    );
  }
}
