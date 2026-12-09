import '../sources/registry.dart';

/// 3 nguồn truyện chữ tiếng Trung tích hợp sẵn cho thể loại kiếm hiệp/tiên hiệp:
/// - `www.sudugu520.com` (速读谷)
/// - `www.piaotia.com` (飘天文学)
/// - `ixdzs8.com` (爱下电子书)
class BuiltinChineseSources {
  static const schemePrefix = 'builtin:';

  static final List<SourceEntry> entries = [
    SourceEntry(
      id: 'cn-sudugu520',
      name: '速读谷 (Sudugu520 · CN)',
      domain: 'www.sudugu520.com',
      version: 1,
      minAppVersion: '1.0.0',
      url: '${schemePrefix}cn-sudugu520',
    ),
    SourceEntry(
      id: 'cn-piaotia',
      name: '飘天文学 (Piaotia · CN)',
      domain: 'www.piaotia.com',
      version: 1,
      minAppVersion: '1.0.0',
      url: '${schemePrefix}cn-piaotia',
    ),
    SourceEntry(
      id: 'cn-ixdzs8',
      name: '爱下电子书 (Ixdzs8 · CN)',
      domain: 'ixdzs8.com',
      version: 1,
      minAppVersion: '1.0.0',
      url: '${schemePrefix}cn-ixdzs8',
    ),
  ];

  static final Map<String, Map<String, dynamic>> _adaptersById = {
    'cn-sudugu520': {
      'domain': 'www.sudugu520.com',
      'version': 1,
      'keepTocOrder': true,
      'mergeNextPage': true,
      'searchUrl': 'https://www.sudugu520.com/i/sor.aspx?key={query}',
      'selectors': {
        'searchList': '.container .item',
        'searchTitle': '.itemtxt h3 a',
        'storyTitle': '.itemtxt h1 a',
        'cover': '.item img',
        'chapterList': '#list ul li a',
        'chapterTitle': '.submenu h1',
        'content': '.con',
        'prevLink': '.prenext span:first-child a',
        'nextLink': '.prenext span:last-child a',
      },
      'removeSelectors': ['script', 'style'],
      'titleCleanup': [
        {'pattern': r'^[^>]*>\s*', 'replacement': ''},
      ],
      'textCleanup': const <Map<String, String>>[],
    },
    'cn-piaotia': {
      'domain': 'www.piaotia.com',
      'version': 1,
      'keepTocOrder': true,
      'paragraphBreak': 'line',
      'selectors': {
        'storyTitle': '.title h1, #content h1, h1',
        'cover': "img[src*='files/article/image'], #content img",
        'tocLink': "a[href*='/html/']",
        'chapterList': '.centent ul li a',
        'chapterTitle': 'h1',
        'content': '#content',
        'prevLink': '.bottomlink a:first-child',
        'nextLink': '.bottomlink a:last-child',
      },
      'removeSelectors': [
        '#guild',
        '#shop',
        'h1',
        '.toplink',
        '.bottomlink',
        'table',
        'script',
        'center',
        '#Commenddiv',
        '#feit2',
        'style',
      ],
      'titleCleanup': const <Map<String, String>>[],
      'textCleanup': [
        {'pattern': r'\(《》\)', 'replacement': ''},
        {'pattern': r'飘天文学.*$', 'replacement': ''},
        {'pattern': r'www\.piaotia\.(?:com|net)', 'replacement': ''},
      ],
    },
    'cn-ixdzs8': {
      'domain': 'ixdzs8.com',
      'version': 1,
      'keepTocOrder': true,
      'searchUrl': 'https://ixdzs8.com/bsearch?q={query}',
      'selectors': {
        'searchList': '.u-list li',
        'searchTitle': '.bname',
        'storyTitle': '.n-text h1, h1',
        'cover': '.n-img img',
        'tocLink': "a[href*='/read/']",
        'chapterList': '.u-chapter li a, .chapter-list a, #chapter-list a',
        'chapterTitle': 'h1, .page-h1',
        'content': 'article section, section.content, section, .page-content',
        'prevLink': 'a.pre, .page-pre a',
        'nextLink': 'a.next, .page-next a',
        'tocPostUrl': 'https://ixdzs8.com/novel/clist',
      },
      'removeSelectors': ['script', 'style', '.abg', '.ad'],
      'titleCleanup': const <Map<String, String>>[],
      'textCleanup': const <Map<String, String>>[],
    },
  };

  static Map<String, dynamic>? jsonById(String id) => _adaptersById[id];

  static bool isChineseSourceDomain(String domain) =>
      entries.any((e) => e.domain == domain);
}
