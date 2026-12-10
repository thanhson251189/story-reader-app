import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../core/models.dart';

/// Chương truyện tranh (nội dung là ảnh): app chỉ đọc truyện chữ.
class ComicChapterException implements Exception {
  @override
  String toString() => 'Chương này là ảnh (truyện tranh), app chưa đọc được.';
}

class WebFetcher {
  static const _ua =
      'Mozilla/5.0 (Linux; Android 13; CPH2629) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  static InAppWebViewSettings get settings => InAppWebViewSettings(
    javaScriptEnabled: true,
    domStorageEnabled: true,
    databaseEnabled: true,
    cacheEnabled: true,
    userAgent: _ua,
  );

  static String chapterJs(SourceAdapter a) {
    final sel = jsonEncode(a.selectors);
    final remove = jsonEncode(a.removeSelectors);
    // Site chỉ ngắt đoạn bằng một <br> thì mỗi dòng mới là một đoạn; nội dung
    // có thể nằm ngoài <p> nên bỏ qua nhánh gom theo <p>.
    final lineMode = a.paragraphBreak == 'line';
    final split = lineMode ? r'/\n+/' : r'/\n{2,}/';
    return '''
(function(){
  const sel = $sel;
  const remove = $remove;
  const lineMode = $lineMode;
  const abs = h => {
    if (!h || h === '#') return null;
    try { return new URL(h, location.href).href; } catch(_) { return null; }
  };
  const q = s => s ? document.querySelector(s) : null;
  const n = q(sel.nextLink), p = q(sel.prevLink);
  const t = q(sel.chapterTitle);
  const title = t ? t.innerText.trim() : document.title.split('|')[0].trim();
  remove.forEach(s => { try { document.querySelectorAll(s).forEach(e => e.remove()); } catch(_){} });
  const c = q(sel.content);
  let ps = [];
  if (c) {
    // Nhiều site nhét cả chương vào một <p> dài ngăn cách bằng <br>: nội dung
    // innerText lúc đó xuống từng dòng, tách theo dòng mới thành các đoạn.
    if (!lineMode) {
      ps = Array.from(c.querySelectorAll('p')).map(p => p.innerText.trim())
        .flatMap(t => t.split(/\\n+/))
        .map(t => t.trim()).filter(Boolean);
    }
    if (!ps.length) ps = c.innerText.split($split).map(t => t.trim()).filter(Boolean);
  }
  return JSON.stringify({
    url: location.href,
    title: title,
    paragraphs: ps,
    nextUrl: n ? abs(n.getAttribute('href')) : null,
    nextText: n ? n.innerText.trim() : '',
    prevUrl: p ? abs(p.getAttribute('href')) : null
  });
})()
''';
  }

  static String storyJs(SourceAdapter a) {
    final sel = jsonEncode(a.selectors);
    return '''
(function(){
  const sel = $sel;
  const abs = h => {
    if (!h) return null;
    try { return new URL(h, location.href).href; } catch(_) { return null; }
  };
  const q = s => s ? document.querySelector(s) : null;
  const seen = {};
  const chapters = [];
  document.querySelectorAll(sel.chapterList || 'a').forEach(a => {
    const u = abs(a.getAttribute('href'));
    if (u && !seen[u]) { seen[u] = 1; chapters.push({title: a.innerText.trim(), url: u}); }
  });
  const t = q(sel.storyTitle), cov = q(sel.cover), c = q(sel.content);
  const tocEl = sel.tocLink ? q(sel.tocLink) : null;
  return JSON.stringify({
    url: location.href,
    title: t ? t.innerText.trim() : document.title.split('|')[0].trim(),
    coverUrl: cov ? abs(cov.getAttribute('src')) : null,
    hasContent: !!(c && c.innerText.trim()),
    tocUrl: tocEl ? abs(tocEl.getAttribute('href')) : null,
    chapters: chapters
  });
})()
''';
  }

  static String searchUrlFor(SourceAdapter a, String query) =>
      a.searchUrl!.replaceAll('{query}', Uri.encodeComponent(query));

  static String searchJs(SourceAdapter a) {
    final sel = jsonEncode(a.selectors);
    return '''
(function(){
  const sel = $sel;
  const abs = h => {
    if (!h) return null;
    try { return new URL(h, location.href).href; } catch(_) { return null; }
  };
  const seen = {};
  const results = [];
  document.querySelectorAll(sel.searchList || 'a').forEach(el => {
    const link = el.tagName === 'A' ? el : el.querySelector('a');
    if (!link) return;
    const u = abs(link.getAttribute('href'));
    if (!u || seen[u]) return;
    seen[u] = 1;
    const t = el.querySelector(sel.searchTitle || 'h3') || link;
    const img = el.querySelector('img');
    results.push({
      title: t.innerText.trim(),
      url: u,
      coverUrl: img ? abs(img.getAttribute('src')) : null
    });
  });
  return JSON.stringify({results: results});
})()
''';
  }

  Future<List<SearchResult>> searchStories(
    String query,
    SourceAdapter a,
  ) async {
    final api = a.api;
    if (api != null && api.searchUrl != null && api.storyPageUrl != null) {
      return _searchJsonApi(api, query);
    }
    final map = await _fetch(
      searchUrlFor(a, query),
      searchJs(a),
      ok: (m) => m.containsKey('results'),
    );
    return parseSearch(map);
  }

  static List<SearchResult> parseSearch(Map<String, dynamic> map) =>
      (map['results'] as List? ?? [])
          .map(
            (e) => SearchResult.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .where((r) => r.title.isNotEmpty && r.url.isNotEmpty)
          .toList();

  // Làm sạch chương bóc từ WebView (headless hoặc fallback thủ công):
  // áp textCleanup theo adapter và bỏ đoạn rỗng.
  static ChapterContent cleanChapter(ChapterContent c, SourceAdapter a) =>
      ChapterContent(
        url: c.url,
        title: a.cleanTitle(c.title),
        paragraphs: c.paragraphs
            .map(a.clean)
            .where((p) => p.isNotEmpty)
            .toList(),
        nextUrl: c.nextUrl,
        prevUrl: c.prevUrl,
      );

  /// Kiểm tra link [nextUrl] có phải trang tiếp theo của cùng chương [currentUrl]
  /// hay không (dạng `下一页` hoặc `/123-2.html`, `/123_2.html`).
  static bool isContinuationPage(
    String currentUrl,
    String? nextUrl, {
    String? nextText,
  }) {
    if (nextUrl == null || nextUrl.isEmpty) return false;
    final t = (nextText ?? '').trim();
    if (t.contains('下一页') || t.contains('下一頁')) return true;
    final curPath = Uri.tryParse(currentUrl)?.path ?? '';
    final nextPath = Uri.tryParse(nextUrl)?.path ?? '';
    final baseMatch = RegExp(r'^(.+?)(?:[-_]\d+)?(\.[^./]+)?$')
        .firstMatch(curPath);
    final nextMatch = RegExp(r'^(.+?)[-_](\d+)(\.[^./]+)?$')
        .firstMatch(nextPath);
    if (baseMatch != null && nextMatch != null) {
      return baseMatch.group(1) == nextMatch.group(1);
    }
    return false;
  }

  /// [maxTries] là số lần đọc lại DOM khi trang chưa ra nội dung (trang render
  /// bằng JS cần chờ). Dò nhận diện trang (Khám phá/dán link) dùng số nhỏ để
  /// không bắt người dùng đợi cả chục giây trên trang không có nội dung.
  Future<ChapterContent> fetchChapter(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    final api = adapter.api;
    if (api != null) {
      try {
        final c = await _fetchChapterJsonApi(url, api);
        if (c != null) return cleanChapter(c, adapter);
      } on ComicChapterException {
        rethrow;
      } catch (e) {
        // API hỏng/chặn: rơi về đọc DOM trong WebView như cũ.
        debugPrint('API chương lỗi, đọc bằng WebView $url: $e');
      }
    }
    final firstMap = await _fetch(url, chapterJs(adapter), maxTries: maxTries);
    var first = cleanChapter(ChapterContent.fromJson(firstMap), adapter);
    if (!adapter.mergeNextPage) return first;

    var curUrl = first.url;
    var nextUrl = first.nextUrl;
    var nextText = firstMap['nextText'] as String?;
    final mergedParagraphs = <String>[...first.paragraphs];
    final visited = <String>{normalizeChapterUrl(curUrl)};

    for (var page = 0; page < 10; page++) {
      if (!isContinuationPage(curUrl, nextUrl, nextText: nextText)) break;
      final normNext = normalizeChapterUrl(nextUrl!);
      if (!visited.add(normNext)) break;
      try {
        final map = await _fetch(
          nextUrl,
          chapterJs(adapter),
          maxTries: maxTries,
        );
        final nextPart = cleanChapter(ChapterContent.fromJson(map), adapter);
        final paras = nextPart.paragraphs;
        if (paras.isNotEmpty) {
          // Bỏ dòng tiêu đề lặp ở đầu trang phụ nếu trùng tiêu đề trang đầu.
          final skipFirst =
              first.title.isNotEmpty &&
              paras.first.trim() == first.title.trim();
          mergedParagraphs.addAll(skipFirst ? paras.skip(1) : paras);
        }
        curUrl = nextPart.url;
        nextUrl = nextPart.nextUrl;
        nextText = map['nextText'] as String?;
      } catch (e) {
        debugPrint('Gộp trang phụ lỗi $nextUrl: $e');
        break;
      }
    }

    return ChapterContent(
      url: first.url,
      title: first.title,
      paragraphs: mergedParagraphs,
      nextUrl: nextUrl,
      prevUrl: first.prevUrl,
    );
  }

  Future<NovelInfo> fetchStory(
    String url,
    SourceAdapter adapter, {
    int maxTries = 8,
  }) async {
    final api = adapter.api;
    if (api != null) {
      try {
        final info = await _fetchStoryJsonApi(url, api);
        if (info != null) return info;
      } catch (e) {
        // API hỏng/chặn bot: rơi về quét DOM như cũ.
        debugPrint('API mục lục lỗi, quét DOM $url: $e');
      }
    }
    final toc = adapter.tocApi;
    if (toc != null) {
      try {
        final info = await _fetchStoryApi(url, toc);
        if (info != null) return info;
      } catch (e) {
        // API hỏng/chặn bot: rơi về quét DOM như cũ.
        debugPrint('API mục lục (tocApi) lỗi, quét DOM $url: $e');
      }
    }
    if (adapter.tocPageUrl != null) {
      try {
        final info = await _fetchStoryHtmlPages(url, adapter);
        if (info != null) return info;
      } catch (e) {
        // Phân trang HTML hỏng: rơi về quét DOM WebView như cũ.
        debugPrint('Mục lục phân trang HTML lỗi, quét DOM $url: $e');
      }
    }
    final map = await _fetch(
      url,
      storyJs(adapter),
      // Trang đơn (wikisource) không có danh sách chương nhưng vẫn có nội dung;
      // trang giới thiệu (piaotia) có tocUrl dẫn sang trang mục lục.
      ok: (m) =>
          (m['chapters'] as List? ?? []).isNotEmpty ||
          m['hasContent'] == true ||
          (m['tocUrl'] as String? ?? '').isNotEmpty,
      maxTries: maxTries,
    );
    var info = parseStory(map, keepOrder: adapter.keepTocOrder);
    final tocUrl = map['tocUrl'] as String?;
    if (info.chapters.isEmpty &&
        tocUrl != null &&
        tocUrl.isNotEmpty &&
        !sameChapterUrl(tocUrl, url)) {
      final tocMap = await _fetch(
        tocUrl,
        storyJs(adapter),
        ok: (m) => (m['chapters'] as List? ?? []).isNotEmpty,
        maxTries: maxTries,
      );
      final tocInfo = parseStory(tocMap, keepOrder: adapter.keepTocOrder);
      if (tocInfo.chapters.isNotEmpty) {
        info = NovelInfo(
          title: info.title.isNotEmpty ? info.title : tocInfo.title,
          coverUrl: info.coverUrl ?? tocInfo.coverUrl,
          chapters: tocInfo.chapters,
          tocComplete: tocInfo.tocComplete,
        );
      }
    }
    if (info.chapters.isEmpty && adapter.selectors['tocPostUrl'] != null) {
      final posted = await _fetchTocPostViaWebView(
        url,
        adapter.selectors['tocPostUrl']!,
      );
      if (posted.isNotEmpty) {
        info = NovelInfo(
          title: info.title,
          coverUrl: info.coverUrl,
          chapters: posted,
          tocComplete: true,
        );
      }
    }
    return info;
  }

  /// Lấy danh sách chương từ API POST trong ngữ cảnh WebView (dùng cho ixdzs8.com
  /// khi mục lục tải động bằng POST /novel/clist với `bid`).
  Future<List<ChapterRef>> _fetchTocPostViaWebView(
    String storyUrl,
    String postPath,
  ) async {
    final bidMatch = RegExp(r'/read/(\d+)').firstMatch(storyUrl);
    if (bidMatch == null) return const [];
    final bid = bidMatch.group(1)!;
    final completer = Completer<List<ChapterRef>>();
    var done = false;
    HeadlessInAppWebView? wv;
    final timer = Timer(const Duration(seconds: 25), () {
      if (!done) {
        done = true;
        completer.complete(const []);
      }
    });
    wv = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(storyUrl)),
      initialSettings: settings,
      onLoadStop: (controller, _) async {
        if (done) return;
        try {
          final res = await controller.callAsyncJavaScript(
            functionBody:
                '''
              const r = await fetch('$postPath', {
                method: 'POST',
                headers: {'Content-Type': 'application/x-www-form-urlencoded'},
                body: 'bid=$bid'
              });
              return await r.text();
            ''',
          );
          final raw = res?.value?.toString() ?? '';
          final decoded = jsonDecode(raw);
          final list = (decoded is Map ? decoded['data'] : null) as List? ?? [];
          final out = <ChapterRef>[];
          for (final item in list.whereType<Map>()) {
            if ('${item['ctype'] ?? '0'}' != '0') continue;
            final order = item['ordernum']?.toString() ?? '';
            final title = (item['title']?.toString() ?? '').trim();
            if (order.isEmpty || title.isEmpty) continue;
            out.add(
              ChapterRef(
                title: title,
                url: 'https://ixdzs8.com/read/$bid/p$order.html',
              ),
            );
          }
          if (!done) {
            done = true;
            completer.complete(out);
          }
        } catch (_) {
          if (!done) {
            done = true;
            completer.complete(const []);
          }
        }
      },
    );
    try {
      await wv.run();
      return await completer.future;
    } finally {
      done = true;
      timer.cancel();
      try {
        await wv.dispose();
      } catch (_) {}
    }
  }

  /// Chỉ lấy mục lục qua API JSON (HTTP thuần, không WebView). Dùng cho tác
  /// vụ nền: WebView không đáng tin trong tiến trình chạy ngầm, nên nguồn
  /// không có `api` trả null thay vì rơi về quét DOM.
  Future<NovelInfo?> fetchStoryApiOnly(
    String url,
    SourceAdapter adapter,
  ) async {
    final api = adapter.api;
    if (api == null) return null;
    try {
      return await _fetchStoryJsonApi(url, api);
    } catch (_) {
      return null;
    }
  }

  static String slugOf(String url) {
    final segs = Uri.parse(url).pathSegments.where((s) => s.isNotEmpty);
    return segs.isEmpty ? '' : segs.last;
  }

  static String fillUrl(String tpl, Map<String, String> vars) {
    var out = tpl;
    vars.forEach((k, v) => out = out.replaceAll('{$k}', v));
    return out;
  }

  // Cookie người dùng đã đăng nhập qua WebView của nguồn (màn "Đăng nhập" ở
  // màn Nguồn) mang sang các request HTTP thuần — đường WebView tự có sẵn vì
  // cùng profile. Lỗi thì bỏ qua: nguồn không cần đăng nhập vẫn tải bình thường.
  Future<Map<String, String>> _headersFor(String url) async {
    final headers = {'User-Agent': _ua};
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(url),
      );
      final header = cookies
          .where((c) => c.name.isNotEmpty && c.value.isNotEmpty)
          .map((c) => '${c.name}=${c.value}')
          .join('; ');
      if (header.isNotEmpty) headers['Cookie'] = header;
    } catch (_) {}
    return headers;
  }

  Future<dynamic> _getJsonAny(String url) async {
    final res = await http
        .get(Uri.parse(url), headers: await _headersFor(url))
        .timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    // Luôn giải mã UTF-8: nhiều API trả application/json không kèm charset,
    // res.body khi đó đọc latin1 làm hỏng tiếng Việt.
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<Map<String, dynamic>> _getJson(String url) async {
    final data = await _getJsonAny(url);
    if (data is! Map) throw const FormatException('JSON không phải object');
    return Map<String, dynamic>.from(data);
  }

  // ----- API JSON kiểu CMS (khotruyen.site) -----
  // Tìm kiếm: mảng [{slug, title, cover, type}]. Truyện/chương: object
  // {title, cover, chapters: [{slug, num, title, mediaType, bodyText, pages}]};
  // chỉ chương đang đọc có bodyText.

  Future<List<SearchResult>> _searchJsonApi(SourceApi api, String query) async {
    final url = fillUrl(api.searchUrl!, {'query': Uri.encodeComponent(query)});
    final data = await _getJsonAny(url);
    if (data is! List) throw const FormatException('API tìm kiếm trả lỗi');
    final out = <SearchResult>[];
    for (final e in data.whereType<Map>()) {
      // App chỉ đọc truyện chữ: truyện tranh toàn ảnh mở ra không đọc được.
      final type = (e['type'] as String? ?? '').toLowerCase();
      if (type == 'manga' || type == 'comic') continue;
      final slug = (e['slug'] as String? ?? '').trim();
      final title = (e['title'] as String? ?? '').trim();
      if (slug.isEmpty || title.isEmpty) continue;
      out.add(
        SearchResult(
          title: title,
          url: fillUrl(api.storyPageUrl!, {'slug': slug}),
          coverUrl: _resolveAgainst(e['cover'] as String?, url),
        ),
      );
    }
    return out;
  }

  Future<NovelInfo?> _fetchStoryJsonApi(String url, SourceApi api) async {
    final vars = _storyVars(api, url);
    final storyTpl = api.storyUrl;
    final pageTpl = api.chapterPageUrl;
    if (vars == null || storyTpl == null || pageTpl == null) return null;
    final data = await _getJson(fillUrl(storyTpl, vars));
    final title = (data['title'] as String? ?? '').trim();
    if (title.isEmpty) return null;
    final items = _apiChapters(data);
    if (items.isEmpty) return null;
    final slug = vars['slug']!;
    return NovelInfo(
      title: title,
      coverUrl: _resolveAgainst(data['cover'] as String?, url),
      chapters: [
        for (final c in items)
          ChapterRef(
            title: c.title.isEmpty
                ? (c.num == null ? c.slug : 'Chương ${c.num}')
                : c.title,
            url: fillUrl(pageTpl, {'slug': slug, 'chapter': c.slug}),
          ),
      ],
    );
  }

  Future<ChapterContent?> _fetchChapterJsonApi(
    String url,
    SourceApi api,
  ) async {
    final vars = _chapterVars(api, url);
    final chapterTpl = api.chapterUrl;
    if (vars == null || chapterTpl == null) return null;
    final storySlug = vars['slug']!;
    final chapterSlug = vars['chapter']!;
    final data = await _getJson(
      fillUrl(chapterTpl, {'slug': storySlug, 'chapter': chapterSlug}),
    );
    Map? current;
    for (final e in (data['chapters'] as List? ?? []).whereType<Map>()) {
      if ((e['slug'] as String? ?? '').trim() == chapterSlug) {
        current = e;
        break;
      }
    }
    if (current == null) return null;
    if ((current['mediaType'] as String? ?? '') == 'image') {
      throw ComicChapterException();
    }
    final paragraphs = _paragraphs(current['bodyText'] as String?);
    if (paragraphs.isEmpty) return null;
    String? nextUrl;
    String? prevUrl;
    final pageTpl = api.chapterPageUrl;
    if (pageTpl != null) {
      final items = _apiChapters(data);
      final i = items.indexWhere((c) => c.slug == chapterSlug);
      if (i >= 0) {
        if (i + 1 < items.length) {
          nextUrl = fillUrl(pageTpl, {
            'slug': storySlug,
            'chapter': items[i + 1].slug,
          });
        }
        if (i > 0) {
          prevUrl = fillUrl(pageTpl, {
            'slug': storySlug,
            'chapter': items[i - 1].slug,
          });
        }
      }
    }
    return ChapterContent(
      url: url,
      title: (current['title'] as String? ?? '').trim(),
      paragraphs: paragraphs,
      nextUrl: nextUrl,
      prevUrl: prevUrl,
    );
  }

  static List<_ApiChapter> _apiChapters(Map<String, dynamic> data) {
    final seen = <String>{};
    final items = <_ApiChapter>[];
    for (final e in (data['chapters'] as List? ?? []).whereType<Map>()) {
      final slug = (e['slug'] as String? ?? '').trim();
      if (slug.isEmpty || !seen.add(slug)) continue;
      items.add(
        _ApiChapter(
          slug,
          (e['num'] as num?)?.toInt(),
          (e['title'] as String? ?? '').trim(),
        ),
      );
    }
    final numbered = items.where((c) => c.num != null).length;
    if (numbered == items.length && items.isNotEmpty) {
      items.sort((a, b) => a.num!.compareTo(b.num!));
    } else if (numbered == 0) {
      // API trả chương mới nhất trước; không có số thứ tự thì đảo lại.
      return items.reversed.toList();
    }
    return items;
  }

  static List<String> _paragraphs(String? text) {
    if (text == null || text.trim().isEmpty) return const [];
    return text
        .replaceAll('\r\n', '\n')
        .split(RegExp(r'\n\s*\n'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
  }

  static String? _resolveAgainst(String? path, String baseUrl) {
    final p = path?.trim();
    if (p == null || p.isEmpty) return null;
    final u = Uri.tryParse(p);
    if (u == null) return null;
    if (u.hasScheme) return p;
    return Uri.tryParse(baseUrl)?.resolveUri(u).toString() ?? p;
  }

  /// Lấy các biến {slug}/{chapter} từ URL trang web theo template; null khi
  /// sai host hoặc sai hình dạng đường dẫn.
  static Map<String, String>? templateVars(String? tpl, String url) {
    final t = tpl == null ? null : Uri.tryParse(tpl);
    final u = Uri.tryParse(url);
    if (t == null || u == null) return null;
    if (t.host.isNotEmpty && _hostOf(t) != _hostOf(u)) return null;
    // Uri.path giữ nguyên %7B/%7D của {slug}: giải mã để template còn placeholder.
    final tplPath = Uri.decodeComponent(t.path);
    final names = <String>[];
    final pattern = StringBuffer('^');
    var last = 0;
    for (final m in RegExp(r'\{(\w+)\}').allMatches(tplPath)) {
      pattern.write(RegExp.escape(tplPath.substring(last, m.start)));
      pattern.write('([^/]+)');
      names.add(m.group(1)!);
      last = m.end;
    }
    pattern.write(RegExp.escape(tplPath.substring(last)));
    pattern.write(r'$');
    final match = RegExp(pattern.toString())
        .firstMatch(_stripSlash(Uri.decodeComponent(u.path)));
    if (match == null) return null;
    final out = <String, String>{};
    for (var i = 0; i < names.length; i++) {
      out[names[i]] = match.group(i + 1) ?? '';
    }
    return out;
  }

  static String _stripSlash(String path) =>
      path.length > 1 && path.endsWith('/')
      ? path.substring(0, path.length - 1)
      : path;

  static String _hostOf(Uri u) =>
      u.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

  static Map<String, String>? _storyVars(SourceApi api, String url) {
    final viaStory = templateVars(api.storyPageUrl, url);
    if (viaStory?['slug'] != null) return viaStory;
    final viaChapter = templateVars(api.chapterPageUrl, url);
    if (viaChapter?['slug'] != null) return {'slug': viaChapter!['slug']!};
    final slug = slugOf(url);
    return slug.isEmpty ? null : {'slug': slug};
  }

  static Map<String, String>? _chapterVars(SourceApi api, String url) {
    final vars = templateVars(api.chapterPageUrl, url);
    if (vars != null && vars['slug'] != null && vars['chapter'] != null) {
      return vars;
    }
    final segs =
        Uri.tryParse(url)?.pathSegments.where((s) => s.isNotEmpty).toList() ??
        const <String>[];
    for (var i = 1; i + 1 < segs.length; i++) {
      final k = segs[i].toLowerCase();
      if (k == 'chuong' || k == 'chapter') {
        return {'slug': segs[i - 1], 'chapter': segs[i + 1]};
      }
    }
    return null;
  }

  Future<NovelInfo?> _fetchStoryApi(String url, TocApi api) async {
    final slug = slugOf(url);
    if (slug.isEmpty) return null;
    final vars = {'slug': slug};
    final novel = await _getJson(fillUrl(api.novelUrl, vars));
    final pages = <Map<String, dynamic>>[];
    var page = 1;
    var total = 0;
    var got = 0;
    do {
      final m = await _getJson(
        fillUrl(api.listUrl, {...vars, 'page': '$page'}),
      );
      pages.add(m);
      total = (m['total'] as num?)?.toInt() ?? 0;
      final n = (m['items'] as List? ?? []).length;
      got += n;
      if (n == 0) break;
      page++;
    } while (got < total && page <= 500);
    final chapters = chaptersFromApi(pages, api.chapterUrl, slug);
    if (chapters.isEmpty) return null;
    final info = novelFromApi(
      novel,
      chapters,
      Uri.parse(fillUrl(api.novelUrl, vars)),
    );
    if (info == null) return null;
    // total = 0: API không nói tổng, không chặn lưu. got < total: dừng giữa
    // chừng (hết trang trống hoặc chạm trần 500) — không được coi là đủ.
    final complete = total <= 0 || got >= total;
    return NovelInfo(
      title: info.title,
      coverUrl: info.coverUrl,
      chapters: info.chapters,
      tocComplete: complete,
    );
  }

  static List<ChapterRef> chaptersFromApi(
    List<Map<String, dynamic>> pages,
    String chapterUrlTpl,
    String slug,
  ) {
    final byNumber = <int, ChapterRef>{};
    for (final m in pages) {
      for (final e in (m['items'] as List? ?? [])) {
        final item = Map<String, dynamic>.from(e as Map);
        final n = (item['chapter_number'] as num?)?.toInt();
        if (n == null || byNumber.containsKey(n)) continue;
        final title = (item['title'] as String? ?? '').trim();
        byNumber[n] = ChapterRef(
          title: title.isEmpty ? 'Chương $n' : title,
          url: fillUrl(chapterUrlTpl, {'slug': slug, 'number': '$n'}),
        );
      }
    }
    final nums = byNumber.keys.toList()..sort();
    return [for (final n in nums) byNumber[n]!];
  }

  static String? _safeResolve(
    Uri base,
    String? raw, {
    bool stripFragment = false,
  }) {
    final t = raw?.trim();
    if (t == null || t.isEmpty) return null;
    try {
      var u = base.resolve(t);
      if (stripFragment) u = u.removeFragment();
      return u.toString();
    } catch (_) {
      return null;
    }
  }

  static NovelInfo? novelFromApi(
    Map<String, dynamic> novel,
    List<ChapterRef> chapters,
    Uri base,
  ) {
    final title = (novel['title'] as String? ?? '').trim();
    if (title.isEmpty) return null;
    final cover = novel['image_url'] as String?;
    return NovelInfo(
      title: title,
      coverUrl: _safeResolve(base, cover),
      chapters: chapters,
    );
  }

  Future<html_dom.Document> _getHtml(String url) async {
    final res = await http
        .get(Uri.parse(url), headers: await _headersFor(url))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    // Nhiều trang trả text/html không kèm charset: res.body khi đó giải mã
    // latin1 làm vỡ dấu tiếng Việt, nên đọc thẳng UTF-8.
    final bytes = res.bodyBytes;
    final htmlStr = utf8.decode(bytes, allowMalformed: true);
    if (htmlStr.length > 50 * 1024) {
      return Isolate.run(() => html_parser.parse(htmlStr));
    }
    return html_parser.parse(htmlStr);
  }

  // Mục lục phân trang HTML (SSR): tải song song qua HTTP, không cần WebView.
  Future<NovelInfo?> _fetchStoryHtmlPages(String url, SourceAdapter a) async {
    final tpl = a.tocPageUrl!;
    final slug = slugOf(url);
    final listSel = a.selectors['chapterList'];
    if (slug.isEmpty || listSel == null) return null;
    final base = Uri.parse(url);
    final doc = await _getHtml(url);
    final chapters = _chaptersFromDoc(doc, listSel, base);
    if (chapters.isEmpty) return null;
    final titleSel = a.selectors['storyTitle'];
    final titleEl = titleSel == null ? null : doc.querySelector(titleSel);
    final titleText = titleEl?.text.trim() ?? '';
    final title = titleText.isNotEmpty
        ? titleText
        : (doc.querySelector('title')?.text.split('|').first.trim() ?? slug);
    final coverSel = a.selectors['cover'];
    final coverEl = coverSel == null ? null : doc.querySelector(coverSel);
    final coverSrc = coverEl?.attributes['src'];
    final cover = _safeResolve(base, coverSrc);
    final maxPage = maxTocPage(doc, tpl, slug, base);
    final all = <ChapterRef>[...chapters];
    var complete = true;
    if (maxPage > 1) {
      const concurrency = 6;
      final pages = [for (var p = 2; p <= maxPage; p++) p];
      for (var i = 0; i < pages.length; i += concurrency) {
        final batch = pages.skip(i).take(concurrency).toList();
        final results = await Future.wait(
          batch.map(
            (p) => _pageChapters(
              fillUrl(tpl, {'slug': slug, 'page': '$p'}),
              listSel,
              base,
            ),
          ),
        );
        for (final r in results) {
          // null = trang lỗi sau khi thử lại. Không được coi là trang trống:
          // ghi đè mục lục cũ bằng danh sách thiếu làm mất chương.
          if (r == null) {
            complete = false;
          } else {
            all.addAll(r);
          }
        }
      }
    }
    final seen = <String>{};
    final unique = <ChapterRef>[];
    for (final c in all) {
      if (seen.add(c.url)) unique.add(c);
    }
    return NovelInfo(
      title: title,
      coverUrl: cover,
      chapters: sortChapters(unique),
      tocComplete: complete,
    );
  }

  /// null = trang không tải được sau khi thử lại. Danh sách rỗng = trang mở
  /// được nhưng không có link chương (không phải lỗi mạng).
  Future<List<ChapterRef>?> _pageChapters(
    String url,
    String sel,
    Uri base,
  ) async {
    // Thử tối đa 2 lần: mạng vặt hay lỗi nửa chừng, lần 2 thường ăn ngay.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        return _chaptersFromDoc(await _getHtml(url), sel, base);
      } catch (_) {}
    }
    return null;
  }

  static List<ChapterRef> _chaptersFromDoc(
    html_dom.Document doc,
    String sel,
    Uri base,
  ) {
    final out = <ChapterRef>[];
    final seen = <String>{};
    for (final el in doc.querySelectorAll(sel)) {
      final u = _safeResolve(base, el.attributes['href']);
      if (u == null || !seen.add(u)) continue;
      final title = el.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      out.add(ChapterRef(title: title, url: u));
    }
    return out;
  }

  // Số trang cuối = số lớn nhất trong các link phân trang khớp template.
  // Link trên một số site có gắn #fragment (vd ?trang=50#danh-sach-chuong):
  // bỏ fragment trước khi khớp để không làm hỏng phần số trang.
  static int maxTocPage(
    html_dom.Document doc,
    String tpl,
    String slug,
    Uri base,
  ) {
    final parts = tpl.split('{page}');
    final prefix = parts.first.replaceAll('{slug}', slug);
    final suffix = parts.length > 1 ? parts.last : '';
    var max = 1;
    for (final el in doc.querySelectorAll('a[href]')) {
      final abs = _safeResolve(
        base,
        el.attributes['href'],
        stripFragment: true,
      );
      if (abs == null) continue;
      if (!abs.startsWith(prefix) || !abs.endsWith(suffix)) continue;
      if (abs.length <= prefix.length + suffix.length) continue;
      final n = int.tryParse(
        abs.substring(prefix.length, abs.length - suffix.length),
      );
      if (n != null && n > max) max = n;
    }
    return max > 500 ? 500 : max;
  }

  static NovelInfo parseStory(
    Map<String, dynamic> map, {
    bool keepOrder = false,
  }) {
    final info = NovelInfo.fromJson(map);
    return NovelInfo(
      title: info.title,
      coverUrl: info.coverUrl,
      chapters: keepOrder ? info.chapters : sortChapters(info.chapters),
    );
  }

  // Chỉ sort khi mọi URL đều có số đuôi; site không đánh số thì giữ thứ tự trang
  // (List.sort của Dart không ổn định, comparator trả 0 sẽ xáo trộn thứ tự).
  static List<ChapterRef> sortChapters(List<ChapterRef> chapters) {
    final nums = chapters.map((c) => trailingNumber(c.url)).toList();
    if (nums.any((n) => n == null)) return chapters;
    final out = [...chapters];
    out.sort(
      (x, y) => trailingNumber(x.url)!.compareTo(trailingNumber(y.url)!),
    );
    return out;
  }

  static int? trailingNumber(String url) {
    final raw = url.trim();
    final u = Uri.tryParse(raw);
    // Bỏ query và fragment: ?t=20241123 không được thắng số chương trong đường dẫn.
    final path = (u == null || u.host.isEmpty)
        ? raw.split('?').first.split('#').first
        : u.path;
    final ms = RegExp(r'\d+').allMatches(path);
    return ms.isEmpty ? null : int.tryParse(ms.last.group(0)!);
  }

  Future<Map<String, dynamic>> _fetch(
    String url,
    String js, {
    bool Function(Map<String, dynamic>)? ok,
    int maxTries = 8,
  }) async {
    final accept = ok ?? (m) => (m['paragraphs'] as List? ?? []).isNotEmpty;
    final completer = Completer<Map<String, dynamic>>();
    var done = false;
    Timer? timeout;
    HeadlessInAppWebView? wv;

    void finish(Map<String, dynamic>? data, [Object? err]) {
      if (done) return;
      done = true;
      timeout?.cancel();
      if (completer.isCompleted) return;
      if (data != null) {
        completer.complete(data);
      } else {
        completer.completeError(err ?? ChallengeException());
      }
    }

    wv = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: settings,
      onLoadStop: (controller, u) async {
        for (var i = 0; i < maxTries && !done; i++) {
          await Future.delayed(Duration(milliseconds: i == 0 ? 700 : 1500));
          if (done) break;
          try {
            final r = await controller.evaluateJavascript(source: js);
            if (r is String && r.isNotEmpty) {
              final map = jsonDecode(r) as Map<String, dynamic>;
              if (accept(map)) {
                finish(map);
                break;
              }
            }
          } catch (_) {}
        }
        if (!done) {
          var isChallenge = true;
          try {
            final probe = await controller.evaluateJavascript(
              source: '''
(function(){
  const t = (document.title || '').toLowerCase();
  const h = (document.body ? document.body.innerHTML : '').toLowerCase();
  if (t.includes('just a moment') || t.includes('attention required') ||
      t.includes('verify') || t.includes('security check') ||
      h.includes('cf-browser-verification') || h.includes('cf-turnstile') ||
      h.includes('g-recaptcha') || h.includes('hcaptcha')) {
    return 'challenge';
  }
  return 'empty';
})()
''',
            );
            if (probe == 'empty') isChallenge = false;
          } catch (_) {}
          finish(
            null,
            isChallenge ? ChallengeException() : EmptyExtractException(),
          );
        }
      },
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame == true) {
          finish(null, Exception('Lỗi mạng: ${error.description}'));
        }
      },
    );
    timeout = Timer(
      const Duration(seconds: 45),
      () => finish(null, TimeoutException('Quá thời gian tải trang')),
    );
    try {
      await wv.run();
      return await completer.future;
    } finally {
      // run() ném lỗi (máy yếu, engine WebView lỗi thoáng qua) cũng phải dọn:
      // không dispose là leak, còn Timer 45s sau đó completeError lên
      // completer không ai nghe thì thành lỗi ngầm unhandled.
      done = true;
      timeout.cancel();
      try {
        await wv.dispose();
      } catch (_) {}
    }
  }
}

class _ApiChapter {
  final String slug;
  final int? num;
  final String title;
  const _ApiChapter(this.slug, this.num, this.title);
}
