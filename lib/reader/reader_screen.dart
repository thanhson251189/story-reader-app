import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../data/app_db.dart';
import '../fetcher/web_fetcher.dart';
import '../fetcher/webview_fallback_screen.dart';
import '../settings/word_fix_screen.dart';
import '../sources/source_login_screen.dart';
import '../sources/source_switch_screen.dart';
import '../sources/sources_screen.dart';
import '../translate/cjk_utils.dart';
import '../translate/reader_translate_sheet.dart';
import '../translate/translation_service.dart';
import '../tts/tts_player.dart';
import 'reader_fonts.dart';
import 'toc_screen.dart';

class ReaderScreen extends ConsumerStatefulWidget {
  final String url;
  final String? storyUrl;

  /// Tên truyện nếu nơi mở đã biết. Lưu thư viện và thẻ "Đọc tiếp" dùng tên
  /// này, không phải đường link.
  final String? storyTitle;

  /// Mở màn là nhảy thẳng tới đoạn này (từ danh sách đánh dấu đoạn).
  final int? initialParagraph;
  const ReaderScreen({
    super.key,
    required this.url,
    this.storyUrl,
    this.storyTitle,
    this.initialParagraph,
  });

  /// Đang ở chương cuối: ưu tiên vị trí trong mục lục đã lưu; chưa có mục
  /// lục thì dựa vào việc trang chương có nút chương sau hay không.
  static bool atTocEnd({
    required int? tocIndex,
    required int? tocTotal,
    required bool hasNext,
  }) {
    if (tocIndex != null && tocTotal != null) return tocIndex == tocTotal - 1;
    return !hasNext;
  }

  // "Chương 1234: Tên" / "Hồi 3 - ..." — nhóm 1 là số chương, khớp tới hết
  // dấu phân cách để lấy phần tên chương còn lại.
  static final _chapterHead = RegExp(
    r'^\s*(?:chương|chapter|hồi|tiết|quyển|phần)\s*(\d+(?:[.,]\d+)?)'
    r'\s*[:\-–—.]?\s*',
    caseSensitive: false,
  );

  /// Số chương đọc từ đầu tiêu đề ("Chương 12: ..." → 12), null nếu tiêu đề
  /// không mang số.
  static int? chapterNumberFromTitle(String title) {
    final m = _chapterHead.firstMatch(title);
    if (m != null) {
      return double.tryParse(m[1]!.replaceAll(',', '.'))?.floor();
    }
    final cn = RegExp(
      r'^\s*第\s*([0-9零〇一壹二贰两兩三叁四肆五伍六陆七柒八捌九玖十拾百佰千仟万萬]+)\s*[章回节節卷集部篇]',
    ).firstMatch(title);
    if (cn != null) return CjkUtils.parseChineseNumber(cn[1]!);
    return null;
  }

  /// Tên chương sau phần số ("Chương 12: Tên" → "Tên"); dòng số chương đã
  /// hiện riêng nên không lặp lại ở đây. Tiêu đề không có số thì giữ nguyên.
  static String chapterRest(String title) {
    final m = _chapterHead.firstMatch(title);
    return m == null ? title.trim() : title.substring(m.end).trim();
  }

  /// Chương kế tiếp sau [currentUrl] trong [toc], không nhảy cóc qua chương
  /// mới khác. Khớp URL đã chuẩn hóa trước; lệch URL (trang đổi link chương)
  /// thì theo số chương: chương gần nhất có số lớn hơn chương đang đọc.
  /// Không xác định được thì trả null — nơi gọi mở mục lục, không đoán bừa
  /// rồi mở chương mới nhất và bỏ qua các chương mới ở giữa.
  static ChapterRef? nextChapterAfter(String currentUrl, List<ChapterRef> toc) {
    final cur = normalizeChapterUrl(currentUrl);
    final i = toc.indexWhere((c) => normalizeChapterUrl(c.url) == cur);
    if (i >= 0) return i + 1 < toc.length ? toc[i + 1] : null;
    final n = WebFetcher.trailingNumber(currentUrl);
    if (n == null) return null;
    ChapterRef? best;
    int? bestN;
    for (final c in toc) {
      final m = WebFetcher.trailingNumber(c.url);
      if (m == null || m <= n) continue;
      if (bestN == null || m < bestN) {
        best = c;
        bestN = m;
      }
    }
    return best;
  }

  /// Bản web mới ngắn hơn nhiều so với bản đã lưu: thường là trang đăng nhập,
  /// trang chặn, hoặc trang chưa tải hết chữ. Không ghi đè bản đầy đủ.
  /// Chương vốn đã ngắn (dưới 400 chữ) thì nhận bản mới — không có gì để giữ.
  static bool shorterThanCached(ChapterContent cached, ChapterContent fresh) {
    int len(ChapterContent c) =>
        c.paragraphs.fold<int>(0, (n, p) => n + p.length);
    final oldLen = len(cached);
    if (oldLen < 400) return false;
    return len(fresh) * 2 < oldLen;
  }

  /// Đoạn đánh dấu: ưu tiên đoạn người dùng đang chạm, không phải lần đầu câu
  /// đó xuất hiện trong chương. [pressedIndex] null thì mới tìm từ đầu.
  static int? bookmarkParagraphIndex(
    List<String> paragraphs,
    String selectedText, {
    int? pressedIndex,
  }) {
    final probe = selectedText.trim().split('\n').first.trim();
    if (probe.isEmpty) return null;
    bool has(int i) =>
        i >= 0 && i < paragraphs.length && paragraphs[i].contains(probe);
    if (pressedIndex != null && has(pressedIndex)) return pressedIndex;
    final start = pressedIndex == null || pressedIndex < 0 ? 0 : pressedIndex;
    for (var i = start; i < paragraphs.length; i++) {
      if (has(i)) return i;
    }
    for (var i = 0; i < start; i++) {
      if (has(i)) return i;
    }
    return null;
  }

  /// Đoạn văn có chứa từ khoá (không phân biệt hoa thường, dấu tiếng Việt).
  /// Khoảng trắng trong từ khoá — kể cả xuống dòng của selection nhiều dòng —
  /// được dẹp như nội dung chương. Từ khoá bắt đầu hoặc kết thúc bằng chữ/số
  /// phải khớp trọn token: "Ngũ" (fold thành "ngu") không được khớp trong "người".
  static bool paragraphMatches(String text, String query) {
    final q = flattenForProbe(query).trim();
    if (q.isEmpty) return false;
    final fQuery = TocScreen.fold(q);
    if (fQuery.isEmpty) return false;
    return _nextBoundedHit(TocScreen.fold(text), fQuery, 0) >= 0;
  }

  /// plainText của selection nhiều dòng join bằng '\n', còn nội dung chương
  /// đã chuẩn hoá \s+→' ' nên KHÔNG chứa '\n' — dẹp về một hàng trước khi
  /// khớp để probe tìm đoạn chứa phần đầu/cuối selection không thất bại với
  /// selection bôi đen cả đoạn nhiều dòng (khớp đúng vì wrap luôn xảy ra tại
  /// khoảng trắng nên bản dẹp vẫn trùng với bản gốc tại vị trí nối dòng).
  static String flattenForProbe(String s) => s.replaceAll(RegExp(r'\s+'), ' ');

  static bool _isSearchTokenChar(int unit) =>
      (unit >= 0x30 && unit <= 0x39) || (unit >= 0x61 && unit <= 0x7A);

  /// [at] là chỗ [foldedQuery] nằm trong [foldedText]. Nếu từ khoá bắt đầu hoặc
  /// kết thúc bằng chữ/số thì ký tự kề phải không phải chữ/số — nếu không,
  /// "ngu" khớp nhầm bên trong "nguoi".
  static bool _hitIsBounded(String foldedText, String foldedQuery, int at) {
    final end = at + foldedQuery.length;
    if (_isSearchTokenChar(foldedQuery.codeUnitAt(0)) &&
        at > 0 &&
        _isSearchTokenChar(foldedText.codeUnitAt(at - 1))) {
      return false;
    }
    if (_isSearchTokenChar(foldedQuery.codeUnitAt(foldedQuery.length - 1)) &&
        end < foldedText.length &&
        _isSearchTokenChar(foldedText.codeUnitAt(end))) {
      return false;
    }
    return true;
  }

  static int _nextBoundedHit(String foldedText, String foldedQuery, int from) {
    var at = foldedText.indexOf(foldedQuery, from);
    while (at >= 0) {
      if (_hitIsBounded(foldedText, foldedQuery, at)) return at;
      at = foldedText.indexOf(foldedQuery, at + 1);
    }
    return -1;
  }

  /// Tách [text] thành các TextSpan, chỗ khớp [query] (so sánh KHÔNG DẤU qua
  /// fold, trọn token như [paragraphMatches]) mang [matchStyle], phần còn lại
  /// mang [baseStyle]. fold giữ nguyên độ dài từng ký tự nên vị trí khớp trong
  /// bản fold khớp 1-1 với bản gốc.
  static List<TextSpan> highlightSpans(
    String text,
    String query,
    TextStyle base,
    TextStyle match,
  ) {
    final q = flattenForProbe(query).trim();
    if (q.isEmpty) return [TextSpan(text: text, style: base)];
    final fText = TocScreen.fold(text);
    final fQuery = TocScreen.fold(q);
    if (fQuery.isEmpty) return [TextSpan(text: text, style: base)];
    final spans = <TextSpan>[];
    var start = 0;
    var at = _nextBoundedHit(fText, fQuery, 0);
    while (at >= 0) {
      if (at > start) {
        spans.add(TextSpan(text: text.substring(start, at), style: base));
      }
      spans.add(
        TextSpan(text: text.substring(at, at + fQuery.length), style: match),
      );
      start = at + fQuery.length;
      at = _nextBoundedHit(fText, fQuery, start);
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start), style: base));
    }
    return spans;
  }

  @override
  ConsumerState<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends ConsumerState<ReaderScreen>
    with RouteAware, WidgetsBindingObserver {
  final _scroll = ScrollController();
  Timer? _saveTimer;
  ChapterContent? _content;
  // Bản gốc TRƯỚC khi áp sửa từ: thêm cụm từ mới lúc đang đọc (bôi đen →
  // "Đổi từ") cần áp lại từ bản gốc, không phải chồng sửa lên bản đã sửa.
  ChapterContent? _contentRaw;
  // Bản tiếng Trung gốc trước khi dịch (phục vụ song ngữ, dịch lại AI & Glossary).
  ChapterContent? _originalChinese;
  String _translateEngine = 'none';
  String? _aiModel;
  bool _aiTranslating = false;
  ChapterContent? _pendingAiUpgrade;
  String? _pendingAiEngine;
  bool _bilingual = false;
  bool _isChineseSource = false;
  // Text đang bôi đen (onSelectionChanged của SelectionArea báo về). Menu
  // Copy/Đổi từ/Dịch/Đánh dấu của app tự vẽ trong ROOT OVERLAY theo trạng
  // thái này thay vì dùng toolbar tự động của SDK — trên máy thật selection
  // thành công nhưng toolbar của SDK có lúc không hiện, còn callback này
  // luôn chạy. Menu trong overlay đè lên được cả núm kéo selection.
  final GlobalKey<SelectionAreaState> _selectionAreaKey = GlobalKey();
  final GlobalKey _bodyStackKey = GlobalKey();
  OverlayEntry? _selectionMenuEntry;
  String? _selectedText;
  // Điểm chạm xuống (tọa độ trong body) — neo menu sát vùng chữ bôi đen.
  Offset? _pointerDownLocal;
  DateTime? _pointerDownAt;
  // Chạm vào nút (Chương sau) không được tính là chạm để ẩn thanh.
  bool _ateTap = false;
  // Thanh trên và thanh nghe. Ẩn khi đang đọc chữ; nghe thì thanh nghe giữ lại.
  bool _chromeVisible = true;
  bool _inLibrary = false;
  // Đã nhắc "truyện chưa có trong Thư viện" lần nào chưa (mỗi phiên đọc một lần).
  bool _nudgedSave = false;
  static bool _askedNotif = false;
  // Offset cuộn lúc mở menu. Menu nằm ở root overlay, không đi theo
  // SingleChildScrollView — trừ delta này thì menu đứng yên đè chữ khác khi cuộn.
  double? _menuScrollAnchor;
  // Đoạn cần nhảy tới ngay khi mở màn (từ danh sách đánh dấu đoạn).
  int? _pendingInitialPara;

  void _showSelectionMenu() {
    // onSelectionChanged gọi lại khi selection đổi (kéo núm). Giữ mốc cuộn nếu
    // menu đang mở, kẻo một callback giữa lúc cuộn reset menu về điểm chạm cũ.
    final keepAnchor = _selectionMenuEntry != null;
    _hideSelectionMenu();
    if (!keepAnchor) {
      _menuScrollAnchor = _scroll.hasClients ? _scroll.offset : 0;
    }
    _selectionMenuEntry = OverlayEntry(builder: (_) => _selectionMenuBubble());
    Overlay.of(context, rootOverlay: true).insert(_selectionMenuEntry!);
  }

  void _hideSelectionMenu() {
    _selectionMenuEntry?.remove();
    _selectionMenuEntry = null;
  }

  /// Gỡ toàn bộ trạng thái bôi đen (menu overlay + text chọn + điểm neo).
  /// Menu nằm trong ROOT OVERLAY nên KHÔNG tự gỡ theo widget tree:
  /// onSelectionChanged chỉ fire khi selection ĐỔI — route mới đẩy lên hay
  /// SelectionArea bị unmount (chương đổi) đều không fire, menu cũ treo lơ
  /// lửng trên nội dung không còn tồn tại (bug xác nhận bằng test). Nơi gọi:
  /// rời route (didPushNext), nạp chương mới, TTS tự sang chương kế.
  void _dismissSelection() {
    // Clear trước: selection vẫn còn mounted thì callback tự gỡ menu + xoá
    // text; mấy dòng sau là lưới an toàn cho trường hợp không fire được.
    _clearSelection();
    _hideSelectionMenu();
    _selectedText = null;
    _pointerDownLocal = null;
    _menuScrollAnchor = null;
  }

  bool _loading = true;
  int _loadGen = 0;
  int _chapterAnimDir = 0;
  static const double _bottomBarHeight = 64;
  String? _error;
  String? _failedUrl;
  double _fontSize = 20;
  double _lineHeight = 1.8;
  String _fontId = ReaderFonts.systemId;
  String _theme = 'light';
  int _prefetchCount = 3;
  // Tắt mặc định để không bất ngờ chiếm phím chỉnh âm lượng điện thoại của
  // người mới mở app; người thích dùng phím cứng tự bật trong Cài đặt đọc.
  bool _volPage = false;
  static const _volChannel = MethodChannel('story_reader/volume_keys');
  bool _volKeysEnabled = false;

  // Màn đọc đang mở xếp chồng lên nhau (mở chương khác qua mục lục là đè
  // thêm một màn đọc nữa). Phím âm lượng phục vụ màn đọc TRÊN CÙNG: handler
  // cấp lớp gắn một lần rồi điều phối qua đỉnh ngăn xếp, không lệ thuộc thứ
  // tự dispose giữa các màn đọc — trước đây màn đọc trên xoá handler chung
  // lúc dispose làm phím âm lượng chết hẳn ở màn đọc dưới khi quay về.
  static final List<_ReaderScreenState> _openReaders = [];

  static Future<dynamic> _onVolumeKey(MethodCall call) async {
    if (_openReaders.isEmpty) return null;
    return _openReaders.last._onNativeKey(call);
  }

  bool _isTopRoute = true;
  List<GlobalKey> _paraKeys = [];

  // Widget đoạn văn dùng lại giữa các lần rebuild: TtsPlayer phát sự kiện
  // liên tục, nếu mỗi lần dựng lại 300 Text thì giật khi chương dài. Widget
  // dùng lại đúng object nên Flutter bỏ qua cả cây con; chỉ đoạn đang đọc
  // (hoặc đoạn nháy sáng) được dựng lại.
  List<Widget>? _paraBaseCache;
  ChapterContent? _paraBaseContent;
  String _paraBaseStyle = '';
  int _lastSpokenPara = -1;
  String? _shownError;
  // Chương đang đọc nằm ở đâu trong mục lục đã lưu: biết đang ở chương cuối
  // để hiện nút kiểm tra chương mới ngay cuối nội dung.
  int? _tocIndex;
  int? _tocTotal;
  bool _checkingNew = false;
  // Tìm trong chương: từ khoá giữ nguyên giữa các lần mở sheet; đoạn khớp khi
  // bấm kết quả được nháy sáng 2.5s để mắt bám theo chỗ cuộn tới.
  final TextEditingController _searchCtrl = TextEditingController();
  int _flashPara = -1;
  Timer? _flashTimer;
  String? _lastAutoAiError;
  late final TtsPlayer _player;

  static const _themes = {
    'light': (Color(0xFFFAF7F2), Color(0xFF2B2B2B)),
    'dark': (Color(0xFF121212), Color(0xFFDADADA)),
    'sepia': (Color(0xFFF4ECD8), Color(0xFF5B4636)),
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _player = ref.read(ttsPlayerProvider);
    _player.addListener(_onPlayer);
    _scroll.addListener(_onScroll);
    _pendingInitialPara = widget.initialParagraph;
    _openReaders.add(this);
    if (_openReaders.length == 1) {
      _volChannel.setMethodCallHandler(_onVolumeKey);
    }
    _init();
  }

  @override
  void didChangeMetrics() {
    // Xoay màn hình / bàn phím bật tắt: menu bôi đen neo theo toạ độ cũ sẽ
    // sai chỗ — dựng lại theo toạ độ mới của body.
    _selectionMenuEntry?.markNeedsBuild();
  }

  Future<void> _init() async {
    final db = ref.read(appDbProvider);
    _fontSize = double.tryParse(await db.getSetting('fontSize') ?? '') ?? 20;
    _lineHeight =
        double.tryParse(await db.getSetting('lineHeight') ?? '') ?? 1.8;
    _fontId = ReaderFonts.byId(await db.getSetting(ReaderFonts.settingKey)).id;
    _theme = await db.getSetting('readerTheme') ?? 'light';
    _prefetchCount =
        (int.tryParse(await db.getSetting('prefetchCount') ?? '') ?? 3).clamp(
          1,
          5,
        );
    _volPage = (await db.getSetting('volPageTurn') ?? '0') == '1';
    _bilingual =
        (await db.getSetting(TranslationService.keyBilingual) ?? '0') == '1';
    if (mounted) setState(() {});
    _syncVolKeys();
    await _load(widget.url);
  }

  void _syncVolKeys() {
    final on = _isTopRoute && _volPage && !_player.playing;
    if (on != _volKeysEnabled) {
      _volKeysEnabled = on;
      _volChannel.invokeMethod('setEnabled', on);
    }
  }

  Future<dynamic> _onNativeKey(MethodCall call) async {
    if (call.method == 'volumeKey') {
      _scrollPage(call.arguments == 'down');
    }
    return null;
  }

  void _scrollPage(bool down) {
    if (_content == null || !_scroll.hasClients) return;
    final page = _scroll.position.viewportDimension * 0.9;
    _scroll.animateTo(
      (_scroll.offset + (down ? page : -page)).clamp(
        0.0,
        _scroll.position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    routeObserver.subscribe(this, ModalRoute.of(context)!);
    _syncVolKeys();
  }

  @override
  void didPushNext() {
    _isTopRoute = false;
    // Menu bôi đen nằm trong root overlay: không gỡ thì nó đè lên màn mới
    // (mục lục, hẹn giờ, cài đặt đọc, màn đọc mở từ bookmark chương khác).
    _dismissSelection();
    _syncVolKeys();
  }

  @override
  void didPopNext() {
    _isTopRoute = true;
    _syncVolKeys();
  }

  void _onPlayer() {
    if (!mounted) return;
    _syncVolKeys();
    final err = _player.lastError;
    if (err != null && err != _shownError) {
      _shownError = err;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
    final pc = _player.chapter;
    // Chỉ đi theo chương TTS khi đang phát CÙNG truyện; lúc pause hoặc đang
    // đọc truyện khác, không được kéo màn đọc sang truyện của trình nghe.
    final currentStory = _content != null
        ? _storyUrlOf(_content!.url)
        : (widget.storyUrl ?? storyUrlFromChapter(widget.url));
    final playerStory = pc == null
        ? null
        : (_player.readingStoryUrl ?? storyUrlFromChapter(pc.url));
    final sameStory = pc != null && sameChapterUrl(currentStory, playerStory);
    if (_player.playing &&
        pc != null &&
        sameStory &&
        pc.url != _content?.url &&
        !_loading) {
      final old = _content;
      // Chương đổi dưới chân menu bôi đen: gỡ ngay, không để menu cũ neo vào
      // text của chương vừa kết thúc.
      _dismissSelection();
      _saveTimer?.cancel();
      if (old != null && _scroll.hasClients) {
        ref.read(appDbProvider).savePosition(old.url, _scroll.offset);
      }
      setState(() {
        _content = pc;
        _contentRaw = _player.rawChapter ?? pc;
        _paraKeys = List.generate(pc.paragraphs.length, (_) => GlobalKey());
        _flashPara = -1;
        _lastSpokenPara = -1;
      });
      unawaited(_updateProgress(pc.url));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
      return;
    }
    setState(() {});
    // Theo đoạn văn cả khi đã dừng: tua câu lúc pause phải cuộn tới đúng chỗ
    // để bấm phát trong app cũng đọc từ đó. Chỉ theo khi cùng chương — không
    // bao giờ kéo reader lùi về chương TTS khác.
    final idx = _player.currentParaIndex;
    if (_player.chapter?.url == _content?.url &&
        idx >= 0 &&
        idx != _lastSpokenPara &&
        idx < _paraKeys.length) {
      _lastSpokenPara = idx;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _paraKeys[idx].currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 300),
            alignment: 0.15,
          );
        }
      });
    }
  }

  void _onScroll() {
    _selectionMenuEntry?.markNeedsBuild();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), () {
      final c = _content;
      if (_scroll.hasClients && c != null) {
        ref.read(appDbProvider).savePosition(c.url, _scroll.offset);
      }
    });
  }

  // Nơi mở đã biết URL truyện (search/library/toc) thì truyền vào; trang đơn
  // như wikisource không suy được URL truyện từ URL chương bằng cách bỏ segment.
  String _storyUrlOf(String chapterUrl) =>
      widget.storyUrl ?? storyUrlFromChapter(chapterUrl);

  Future<void> _load(String url, {bool useCache = true}) async {
    final loadGen = ++_loadGen;
    if (_content == null) {
      _chapterAnimDir = 0;
    } else if (_content!.nextUrl != null &&
        sameChapterUrl(_content!.nextUrl, url)) {
      _chapterAnimDir = 1;
    } else if (_content!.prevUrl != null &&
        sameChapterUrl(_content!.prevUrl, url)) {
      _chapterAnimDir = -1;
    } else {
      _chapterAnimDir = 0;
    }
    // Chương sắp đổi: gỡ menu bôi đen trước — selection cũ neo vào text cũ,
    // không gỡ thì menu treo trên chương mới (SelectionArea unmount không
    // fire onSelectionChanged).
    _dismissSelection();
    if (_content != null && _scroll.hasClients) {
      await ref.read(appDbProvider).savePosition(_content!.url, _scroll.offset);
      if (!mounted || loadGen != _loadGen) return;
    }
    // Mở chương khác khi đang nghe thì dừng nghe luôn — không tự động nghe
    // hộ chương vừa mở (muốn nghe chương này thì bấm Play). Mở lại đúng
    // chương đang nghe thì giữ phiên nghe tiếp tục. TTS tự sang chương kế
    // khi nghe hết chương không đi qua đây nên không bị ảnh hưởng.
    if (_player.playing && _player.chapter?.url != url) {
      await _player.stop();
      if (!mounted || loadGen != _loadGen) return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _failedUrl = url;
    });
    try {
      final db = ref.read(appDbProvider);
      ChapterContent? c;
      var keptShorter = false;
      // true khi đã gọi web (kể cả web trả bản cụt hoặc lỗi). Mở lại bản đã
      // lưu thì false — không làm mới ngày tải, kẻo chương đọc hàng tuần không
      // bao giờ được tải lại.
      var attemptedRefresh = false;
      if (useCache) c = await db.getCachedChapter(url);
      if (c != null && !url.startsWith('book:')) {
        // Cache lâu hơn staleCacheDays coi là nội dung cũ: thử tải bản mới
        // từ web; lỗi mạng/chặn thì vẫn đọc bản cũ — đọc được chương cũ vẫn
        // tốt hơn là báo lỗi đứng hình. Bản mới ngắn hơn nhiều thì cũng giữ
        // bản cũ: trang chặn/đăng nhập vẫn có vài đoạn chữ, không được ghi đè.
        try {
          final at = await db.chapterFetchedAt(url);
          final stale =
              at == null ||
              DateTime.now().millisecondsSinceEpoch - at >
                  AppDb.staleCacheDays * Duration.millisecondsPerDay;
          if (stale) {
            final adapter = ref.read(adapterRepoProvider).forUrl(url);
            if (adapter != null) {
              attemptedRefresh = true;
              try {
                final fresh = await ref
                    .read(webFetcherProvider)
                    .fetchChapter(url, adapter);
                if (ReaderScreen.shorterThanCached(c, fresh)) {
                  keptShorter = true;
                } else {
                  c = fresh;
                }
              } catch (e) {
                debugPrint('Làm mới chương lỗi, giữ bản cũ $url: $e');
              }
            }
          }
        } catch (e) {
          debugPrint('Đọc chương/vị trí lỗi $url: $e');
        }
      }
      if (c == null) {
        if (url.startsWith('book:')) {
          throw Exception('Chương này không còn trong máy. Hãy nhập lại sách.');
        }
        final adapter = ref.read(adapterRepoProvider).forUrl(url);
        if (adapter == null) {
          throw Exception(
            'Chưa có adapter cho trang này. Vào Nguồn để thêm registry.',
          );
        }
        c = await ref.read(webFetcherProvider).fetchChapter(url, adapter);
        attemptedRefresh = true;
      }
      final cc = await db.fillNav(c);
      await db.cacheChapter(cc, touchFetchedAt: attemptedRefresh);
      final storyUrl = _storyUrlOf(url);
      final translated = await _applyChapterTranslation(cc, storyUrl, loadGen);
      if (translated == null || !mounted || loadGen != _loadGen) return;
      await db.setSetting('lastUrl', url);
      await db.setSetting('lastStoryUrl', storyUrl);
      final storyName = widget.storyTitle?.trim();
      final label = (storyName != null && storyName.isNotEmpty)
          ? storyName
          : translated.shown.title;
      if (label.isNotEmpty) await db.setSetting('lastTitle', label);
      await db.touchLibrary(storyUrl, url);
      unawaited(ref.read(chapterPrefetcherProvider).prefetch(cc.nextUrl));
      final saved = await db.getPosition(url);
      final ttsPara = (saved == null || saved <= 0)
          ? await db.getTtsPara(url)
          : 0;
      if (!mounted || loadGen != _loadGen) return;
      setState(() {
        _originalChinese = cc;
        _content = translated.shown;
        _contentRaw = translated.raw;
        _translateEngine = translated.engine;
        _aiModel = translated.aiModel;
        _isChineseSource = translated.isChineseSource;
        _aiTranslating = translated.aiPending;
        _pendingAiUpgrade = null;
        _paraKeys = List.generate(
          translated.shown.paragraphs.length,
          (_) => GlobalKey(),
        );
        _flashPara = -1;
        _loading = false;
      });
      if (translated.aiPending) {
        unawaited(_runBackgroundAi(cc, storyUrl, loadGen));
      }
      unawaited(_refreshSaved());
      unawaited(_nudgeSaveIfNeeded());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Mở từ danh sách đánh dấu: nhảy thẳng tới đoạn đã đánh dấu thay vì
        // vị trí đọc cũ. Ưu tiên cao hơn vị trí đã lưu.
        final para = _pendingInitialPara;
        _pendingInitialPara = null;
        if (para != null && para < _paraKeys.length) {
          _gotoParagraph(para);
          return;
        }
        if ((saved == null || saved <= 0) &&
            ttsPara > 0 &&
            ttsPara < _paraKeys.length) {
          _gotoParagraph(ttsPara);
          return;
        }
        if (_scroll.hasClients) {
          _scroll.jumpTo(
            (saved ?? 0)
                .clamp(0.0, _scroll.position.maxScrollExtent)
                .toDouble(),
          );
        }
      });
      unawaited(_updateProgress(url));
      if (keptShorter && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Trang trả về ít chữ hơn nhiều so với bản đã lưu. Giữ bản trong máy.',
            ),
            action: SnackBarAction(
              label: 'Tải lại',
              onPressed: () => _load(url, useCache: false),
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted || loadGen != _loadGen) return;
      setState(() {
        _loading = false;
        _error = friendlyError(e, interactive: true);
      });
    }
  }

  // Vị trí chương trong mục lục đã lưu; không có mục lục thì ẩn phần "/tổng".
  Future<void> _updateProgress(String chapterUrl) async {
    void clear() {
      if (mounted) {
        setState(() {
          _tocIndex = null;
          _tocTotal = null;
        });
      }
    }

    try {
      final toc = await ref.read(appDbProvider).getToc(_storyUrlOf(chapterUrl));
      if (toc.isEmpty) {
        clear();
        return;
      }
      final i = toc.indexWhere(
        (c) => TocScreen.normUrl(c.url) == TocScreen.normUrl(chapterUrl),
      );
      if (!mounted) return;
      setState(() {
        _tocIndex = i < 0 ? null : i;
        _tocTotal = toc.length;
      });
    } catch (_) {
      clear();
    }
  }

  /// Số chương đang đọc, đánh số như mục lục: số cuối đường dẫn (nguồn web
  /// nhét số chương vào URL), sách trong máy lấy chỉ số, cùng lắm thì đọc số
  /// ở đầu tiêu đề hoặc vị trí trong mục lục.
  int? _chapterNumber(ChapterContent c) {
    final book = BookUrl.chapterOf(c.url);
    if (book != null) return book + 1;
    return WebFetcher.trailingNumber(c.url) ??
        ReaderScreen.chapterNumberFromTitle(c.title) ??
        (_tocIndex == null ? null : _tocIndex! + 1);
  }

  /// Dòng đầu trên thanh tiêu đề màn đọc: kèm tên truyện (nếu biết) và chữ
  /// "Chương 1234/1350" rõ nghĩa thay vì chỉ con số trơ trọi.
  String? _chapterLine(ChapterContent c) {
    final n = _chapterNumber(c);
    final total = _tocTotal;
    final numPart = n == null
        ? null
        : (total != null && n <= total ? 'Chương $n/$total' : 'Chương $n');
    final story = widget.storyTitle?.trim() ?? '';
    if (story.isNotEmpty && numPart != null) return '$story · $numPart';
    if (numPart != null) return numPart;
    if (story.isNotEmpty) return story;
    return null;
  }

  bool get _atTocEnd {
    final c = _content;
    if (c == null) return false;
    return ReaderScreen.atTocEnd(
      tocIndex: _tocIndex,
      tocTotal: _tocTotal,
      hasNext: c.nextUrl != null,
    );
  }

  /// Kiểm tra chương mới ngay tại chương cuối: tải lại mục lục, có chương sau
  /// chương đang đọc thì mở luôn. Không đụng mốc 6 giờ của lần kiểm tra cả
  /// thư viện — lần đó quét mọi truyện nên mới được tính.
  Future<void> _checkNewChapter() async {
    final c = _content;
    if (c == null || _checkingNew) return;
    final storyUrl = _storyUrlOf(c.url);
    final adapter = ref.read(adapterRepoProvider).forUrl(storyUrl);
    if (adapter == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Chưa cài nguồn cho truyện này — vào Nguồn truyện để thêm',
          ),
        ),
      );
      return;
    }
    setState(() => _checkingNew = true);
    final db = ref.read(appDbProvider);
    try {
      final info = await ref
          .read(webFetcherProvider)
          .fetchStory(storyUrl, adapter);
      if (info.chapters.isEmpty) throw Exception('Không lấy được mục lục');
      // Bản thiếu page không được xoá mục lục đang có (quy tắc chung của app).
      final saved = await db.saveTocUnlessShorter(storyUrl, info);
      if (!saved) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Mục lục tải chưa đủ vài trang — giữ danh sách chương cũ',
            ),
          ),
        );
        return;
      }
      final last = info.chapters.last;
      await db.setLatestChapter(storyUrl, last.url, last.title);
      final toc = await db.getToc(storyUrl);
      final matched = toc.indexWhere(
        (ch) => normalizeChapterUrl(ch.url) == normalizeChapterUrl(c.url),
      );
      final next = ReaderScreen.nextChapterAfter(c.url, toc);
      final curN = WebFetcher.trailingNumber(c.url);
      final lastN = WebFetcher.trailingNumber(last.url);
      // Link lệch domain vẫn là cùng chương khi số chương trùng.
      final sameChapter = curN != null && lastN != null && curN == lastN;
      if (!mounted) return;
      if (next == null) {
        if (matched >= 0 || sameChapter) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('Chưa có chương mới')));
        } else {
          // Trang đổi link chương hoặc mục lục đổi dạng: không đoán chương
          // để khỏi mở chương mới nhất và bỏ qua các chương mới ở giữa.
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text(
                'Đã cập nhật mục lục nhưng chưa xác định được chương kế tiếp',
              ),
              action: SnackBarAction(label: 'Mở mục lục', onPressed: _openToc),
            ),
          );
        }
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Có chương mới: ${next.title}')));
      await _load(next.url);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Kiểm tra chương mới lỗi: ${friendlyError(e)}'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingNew = false);
    }
  }

  void _openToc() {
    final c = _content;
    if (c == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TocScreen(
          storyUrl: _storyUrlOf(c.url),
          currentChapterUrl: c.url,
          storyTitle: widget.storyTitle,
        ),
      ),
    );
  }

  bool _addingToLib = false;

  /// Dò truyện đang đọc trên nguồn khác rồi thay màn đọc hiện tại bằng chương
  /// đã ghép. Không đẩy thêm một màn đọc mới lên chồng: quay lại là về thư
  /// viện chứ không về bản đọc của nguồn cũ đã chết.
  Future<void> _openSourceSwitch() async {
    final c = _content;
    if (c == null || c.url.startsWith('book:')) return;
    final storyUrl = _storyUrlOf(c.url);
    var title = widget.storyTitle?.trim() ?? '';
    if (title.isEmpty) {
      try {
        final lib = await ref.read(appDbProvider).getLibrary();
        for (final r in lib) {
          if (sameChapterUrl(r['story_url'] as String?, storyUrl)) {
            title = (r['title'] as String? ?? '').trim();
            break;
          }
        }
      } catch (_) {}
    }
    if (!mounted) return;
    final result = await Navigator.push<SourceSwitchResult>(
      context,
      MaterialPageRoute(
        builder: (_) => SourceSwitchScreen(
          storyTitle: title,
          storyUrl: storyUrl,
          chapterUrl: c.url,
          chapterTitle: c.title,
        ),
      ),
    );
    if (result == null || !mounted) return;
    // Phiên nghe của truyện cũ không được tiếp tục dưới nguồn mới.
    final sessionStory = _player.readingStoryUrl;
    if (sessionStory != null && sameChapterUrl(sessionStory, storyUrl)) {
      await _player.closeSession();
      if (!mounted) return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          url: result.chapterUrl,
          storyUrl: result.storyUrl,
          storyTitle: result.title,
        ),
      ),
    );
  }

  Future<void> _refreshSaved() async {
    final c = _content;
    if (c == null || c.url.startsWith('book:')) return;
    final saved = await ref.read(appDbProvider).isInLibrary(_storyUrlOf(c.url));
    if (mounted) setState(() => _inLibrary = saved);
  }

  /// Mở truyện từ Tìm kiếm/Khám phá mà không bấm Lưu: đọc xong quay lại
  /// thư viện không thấy truyện, tưởng mất. Nhắc một lần kèm nút Lưu ngay
  /// trong màn đọc; không tự thêm để tôn trọng ý "xem thử" của người dùng.
  Future<void> _nudgeSaveIfNeeded() async {
    if (_nudgedSave || !mounted) return;
    final c = _content;
    if (c == null || c.url.startsWith('book:')) return;
    final saved = await ref.read(appDbProvider).isInLibrary(_storyUrlOf(c.url));
    if (!mounted || saved) return;
    _nudgedSave = true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Truyện chưa có trong Thư viện'),
        action: SnackBarAction(
          label: 'Lưu',
          onPressed: () => unawaited(_addToLibrary()),
        ),
      ),
    );
  }

  Future<void> _addToLibrary() async {
    final c = _content;
    if (c == null || _addingToLib) return;
    if (_inLibrary) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Đã nằm trong thư viện')));
      return;
    }
    setState(() => _addingToLib = true);
    final db = ref.read(appDbProvider);
    final storyUrl = _storyUrlOf(c.url);
    final known = widget.storyTitle?.trim();
    try {
      if (known != null && known.isNotEmpty) {
        await db.upsertLibrary(
          storyUrl: storyUrl,
          title: known,
          lastChapterUrl: c.url,
        );
        if (!mounted) return;
        setState(() => _inLibrary = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Đã thêm "$known" vào thư viện')),
        );
        return;
      }
      final adapter = ref.read(adapterRepoProvider).forUrl(storyUrl);
      if (adapter == null) throw Exception('Chưa có adapter cho trang này');
      try {
        final info = await ref
            .read(webFetcherProvider)
            .fetchStory(storyUrl, adapter);
        await db.saveStoryInfo(storyUrl, info, lastChapterUrl: c.url);
        if (!mounted) return;
        setState(() => _inLibrary = true);
        final extra = info.tocComplete
            ? ''
            : ' Mục lục chưa tải đủ, vẫn giữ được truyện.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Đã thêm "${info.title}" vào thư viện.$extra'),
          ),
        );
      } catch (e) {
        await db.upsertLibrary(
          storyUrl: storyUrl,
          title: c.title,
          lastChapterUrl: c.url,
        );
        if (!mounted) return;
        setState(() => _inLibrary = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Đã lưu theo tên chương. ${friendlyError(e)}'),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (mounted) setState(() => _addingToLib = false);
    }
  }

  Future<void> _openFallback() async {
    final url = _failedUrl;
    if (url == null) return;
    final adapter = ref.read(adapterRepoProvider).forUrl(url);
    if (adapter == null) return;
    final map = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) => WebViewFallbackScreen(
          url: url,
          extractJs: WebFetcher.chapterJs(adapter),
        ),
      ),
    );
    if (map == null || !mounted) return;
    final cleaned = WebFetcher.cleanChapter(
      ChapterContent.fromJson(map),
      adapter,
    );
    if (cleaned.paragraphs.isEmpty) {
      setState(
        () => _error =
            'WebView chưa lấy được nội dung, thử lại sau khi trang tải xong',
      );
      return;
    }
    final db = ref.read(appDbProvider);
    final filled = await db.fillNav(cleaned);
    await db.cacheChapter(filled);
    final storyUrl = _storyUrlOf(filled.url);
    final tr = await _applyChapterTranslation(filled, storyUrl, _loadGen);
    if (tr == null || !mounted) return;
    await db.setSetting('lastUrl', filled.url);
    await db.setSetting('lastStoryUrl', storyUrl);
    await db.touchLibrary(storyUrl, filled.url);
    // Mở chương khác qua WebView khi đang nghe cũng dừng nghe như đường
    // _load — không giữ phiên nghe chương cũ sau khi đã xem chương mới.
    if (_player.playing && _player.chapter?.url != filled.url) {
      await _player.stop();
    }
    if (!mounted) return;
    setState(() {
      _originalChinese = filled;
      _content = tr.shown;
      _contentRaw = tr.raw;
      _translateEngine = tr.engine;
      _aiModel = tr.aiModel;
      _isChineseSource = tr.isChineseSource;
      _aiTranslating = tr.aiPending;
      _pendingAiUpgrade = null;
      _paraKeys = List.generate(tr.shown.paragraphs.length, (_) => GlobalKey());
      _flashPara = -1;
      _error = null;
      _loading = false;
    });
    if (tr.aiPending) {
      unawaited(_runBackgroundAi(filled, storyUrl, _loadGen));
    }
    // Hai việc _load có mà trước đây đường WebView thiếu: nhãn "Chương x/y"
    // bị stale, và không tải trước chương kế sau khi vượt chặn thủ công.
    unawaited(_updateProgress(filled.url));
    unawaited(ref.read(chapterPrefetcherProvider).prefetch(filled.nextUrl));
    unawaited(_refreshSaved());
    unawaited(_nudgeSaveIfNeeded());
  }

  Future<
    ({
      ChapterContent raw,
      ChapterContent shown,
      String engine,
      String? aiModel,
      bool aiPending,
      bool isChineseSource,
    })?
  >
  _applyChapterTranslation(
    ChapterContent cc,
    String storyUrl,
    int loadGen,
  ) async {
    final db = ref.read(appDbProvider);
    final svc = ref.read(translationServiceProvider);
    final res = await svc.translateForReader(cc, storyUrl: storyUrl);
    if (!mounted || loadGen != _loadGen) return null;
    final shown = await db.fixWords(res.chapter, storyUrl: storyUrl);
    if (!mounted || loadGen != _loadGen) return null;
    return (
      raw: res.chapter,
      shown: shown,
      engine: res.engineUsed,
      aiModel: res.aiModel,
      aiPending: res.aiPending,
      isChineseSource: res.isChineseSource,
    );
  }

  Future<void> _runBackgroundAi(
    ChapterContent cc,
    String storyUrl,
    int loadGen, {
    bool force = false,
  }) async {
    final svc = ref.read(translationServiceProvider);
    final db = ref.read(appDbProvider);
    try {
      final res = await svc.translateWithPreferredAi(
        cc,
        storyUrl: storyUrl,
        force: force,
      );
      final aiRaw = res.chapter;
      if (!mounted || loadGen != _loadGen) return;
      final aiShown = await db.fixWords(aiRaw, storyUrl: storyUrl);
      if (!mounted || loadGen != _loadGen) return;
      final canSwapImmediately =
          force ||
          ((!_scroll.hasClients || _scroll.offset < 150) &&
              !(_player.playing && _player.chapter?.url == cc.url));
      setState(() {
        _aiTranslating = false;
        _lastAutoAiError = null;
        if (canSwapImmediately) {
          _content = aiShown;
          _contentRaw = aiRaw;
          _translateEngine = res.engine;
          _aiModel = res.model;
          _pendingAiUpgrade = null;
          _pendingAiEngine = null;
          _paraKeys = List.generate(
            aiShown.paragraphs.length,
            (_) => GlobalKey(),
          );
        } else {
          _pendingAiUpgrade = aiRaw;
          _pendingAiEngine = res.engine;
          _aiModel = res.model;
        }
      });
    } catch (e) {
      if (!mounted || loadGen != _loadGen) return;
      setState(() => _aiTranslating = false);
      final errText = friendlyError(e);
      if (force) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Dịch AI lỗi: $errText')));
      } else if (_lastAutoAiError != errText) {
        _lastAutoAiError = errText;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Chưa dịch AI được ($errText) — tạm hiển thị bản dịch nhanh.',
            ),
            action: SnackBarAction(
              label: 'Cài đặt',
              onPressed: _openTranslateSheet,
            ),
          ),
        );
      }
    }
  }

  Future<void> _applyPendingAi() async {
    final raw = _pendingAiUpgrade;
    if (raw == null) return;
    final db = ref.read(appDbProvider);
    final shown = await db.fixWords(raw, storyUrl: _storyUrlOf(raw.url));
    if (!mounted) return;
    setState(() {
      _content = shown;
      _contentRaw = raw;
      _translateEngine = _pendingAiEngine ?? 'ai';
      _pendingAiUpgrade = null;
      _pendingAiEngine = null;
      _paraKeys = List.generate(shown.paragraphs.length, (_) => GlobalKey());
    });
  }

  Future<void> _reapplyTranslation() async {
    final orig = _originalChinese;
    if (orig == null) return;
    final loadGen = _loadGen;
    final storyUrl = _storyUrlOf(orig.url);
    _bilingual =
        (await ref
                .read(appDbProvider)
                .getSetting(TranslationService.keyBilingual) ??
            '0') ==
        '1';
    final tr = await _applyChapterTranslation(orig, storyUrl, loadGen);
    if (tr == null || !mounted || loadGen != _loadGen) return;
    setState(() {
      _content = tr.shown;
      _contentRaw = tr.raw;
      _translateEngine = tr.engine;
      _aiModel = tr.aiModel;
      _aiTranslating = tr.aiPending;
      _pendingAiUpgrade = null;
      _pendingAiEngine = null;
      _paraKeys = List.generate(tr.shown.paragraphs.length, (_) => GlobalKey());
    });
    if (tr.aiPending) {
      unawaited(_runBackgroundAi(orig, storyUrl, loadGen));
    }
    if (orig.nextUrl != null) {
      unawaited(ref.read(chapterPrefetcherProvider).prefetch(orig.nextUrl));
    }
  }

  Future<void> _openTranslateSheet() async {
    final c = _content;
    if (c == null) return;
    final orig = _originalChinese;
    final storyUrl = _storyUrlOf(c.url);
    final action = await showReaderTranslateSheet(
      context,
      ref: ref,
      storyUrl: storyUrl,
      storyTitle: widget.storyTitle,
      originalChinese: orig,
      engineUsed: _translateEngine,
      aiModel: _aiModel,
      bilingual: _bilingual,
      currentChapterUrl: c.url,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case ReaderTranslateAction.reloadTranslation:
      case ReaderTranslateAction.toggleBilingual:
        await _reapplyTranslation();
      case ReaderTranslateAction.retranslateAi:
        if (orig == null) return;
        setState(() => _aiTranslating = true);
        unawaited(_runBackgroundAi(orig, storyUrl, _loadGen, force: true));
    }
  }

  // Nguồn yêu cầu tài khoản (adapter khai báo loginUrl): hiện nút đăng nhập
  // cạnh các nút xử lý lỗi để người dùng mở WebView đăng nhập rồi thử lại.
  List<Widget>? _loginButton() {
    final url = _failedUrl ?? widget.url;
    final adapter = ref.read(adapterRepoProvider).forUrl(url);
    final loginUrl = adapter?.loginUrl;
    if (adapter == null || loginUrl == null) return null;
    return [
      FilledButton.tonal(
        onPressed: () async {
          final names = await loadAdapterNames(ref.read(appDbProvider));
          if (!mounted) return;
          await openSourceLogin(
            context,
            adapter,
            names[adapter.domain] ?? adapter.domain,
          );
          if (mounted) _load(url, useCache: false);
        },
        child: const Text('Đăng nhập nguồn'),
      ),
    ];
  }

  int _visibleParaIndex() {
    if (!_scroll.hasClients) return 0;
    final offset = _scroll.offset;
    for (var i = 0; i < _paraKeys.length; i++) {
      final rb = _paraKeys[i].currentContext?.findRenderObject();
      if (rb is! RenderBox) continue;
      final viewport = RenderAbstractViewport.of(rb);
      final top = viewport.getOffsetToReveal(rb, 0.0).offset;
      if (top + rb.size.height > offset) return i;
    }
    return 0;
  }

  // Nút tua câu chỉ bấm được khi có phiên nghe (đang phát hoặc nghe dở) và
  // không đang chuyển chương.
  bool get _skipEnabled =>
      !_loading &&
      !_player.loading &&
      _player.chapter != null &&
      _player.chunks.isNotEmpty;

  Future<void> _askNotificationOnce() async {
    if (_askedNotif) return;
    _askedNotif = true;
    try {
      final status = await Permission.notification.status;
      if (status.isGranted) return;
      final next = await Permission.notification.request();
      if (!next.isGranted && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Chưa có quyền thông báo. Nghe vẫn chạy, nhưng nút tạm dừng trên màn khóa có thể không hiện.',
            ),
            action: SnackBarAction(
              label: 'Mở cài đặt',
              onPressed: () {
                openAppSettings();
              },
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Không xin được quyền thông báo: ${friendlyError(e)}',
            ),
          ),
        );
      }
    }
  }

  void _togglePlay() {
    final c = _content;
    if (c == null) return;
    if (_player.chapter?.url == c.url && _player.playing) {
      _player.pause();
      return;
    }
    final para = _visibleParaIndex();
    final story = _storyUrlOf(c.url);
    unawaited(() async {
      await _askNotificationOnce();
      if (!mounted) return;
      if (_player.voiceWarning != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_player.voiceWarning!)));
      }
      // Luôn phát từ đầu đoạn văn đang hiển thị; nghe dở rồi dừng thì đọc lại
      // từ đầu đoạn đó (resume() cũng theo semantics này cho nút media/headset).
      _player.start(
        c,
        raw: _contentRaw,
        paraIndex: para,
        storyUrl: story,
        storyTitle: widget.storyTitle,
      );
    }());
  }

  void _sleepTimerMenu() {
    showModalBottomSheet(
      context: context,
      builder: (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Hẹn giờ tắt tiếng đọc',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            ListTile(
              leading: Icon(
                _player.sleepAfterChapter
                    ? Icons.check_circle_outline
                    : Icons.menu_book_outlined,
              ),
              title: const Text('Hết chương này'),
              subtitle: const Text('Đọc trọn chương hiện tại rồi tự dừng'),
              onTap: () {
                _player.setSleepAfterChapter();
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Sẽ tạm dừng khi hết chương hiện tại'),
                  ),
                );
              },
            ),
            for (final m in [15, 30, 60])
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text('$m phút'),
                onTap: () {
                  _player.setSleepTimer(m);
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Sẽ tạm dừng sau $m phút')),
                  );
                },
              ),
            if (_player.hasSleepTimer)
              ListTile(
                leading: const Icon(Icons.timer_off),
                title: Text(
                  _player.sleepAfterChapter
                      ? 'Huỷ hẹn giờ (hết chương này)'
                      : 'Huỷ hẹn giờ (còn ${_player.remainingSleepMinutes} phút)',
                ),
                onTap: () {
                  _player.cancelSleepTimer();
                  Navigator.pop(context);
                },
              ),
          ],
        ),
      ),
    );
  }

  // Tìm từ khoá trong chương đang đọc: sheet liệt kê các đoạn khớp, bấm thì
  // cuộn tới và nháy sáng đoạn đó. Tìm không dấu (dùng fold chung với mục lục).
  void _openSearch() {
    final c = _content;
    if (c == null) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final q = _searchCtrl.text;
          final hits = [
            for (var i = 0; i < c.paragraphs.length; i++)
              if (ReaderScreen.paragraphMatches(c.paragraphs[i], q)) i,
          ];
          // Kết quả tìm dùng cùng font chương: không thì đoạn khớp (style
          // riêng, không kế thừa) nhảy về font máy giữa câu.
          final readFamily = ReaderFonts.familyOf(_fontId);
          final hitBase =
              (Theme.of(ctx).textTheme.bodyLarge ?? const TextStyle()).copyWith(
                fontFamily: readFamily,
              );
          final hitMatch = TextStyle(
            backgroundColor: const Color(0x66FFB74D),
            fontWeight: FontWeight.w600,
            fontFamily: readFamily,
          );
          // Nhích sheet lên TRÊN bàn phím: không có dòng này thì sheet nằm
          // dưới keyboard — lúc mới mở sheet chỉ có ô nhập (chưa có kết quả
          // nên gập gọn) là bị bàn phím trùm hết, nhìn như không hiện gì;
          // gõ chữ có kết quả thì sheet giãn cao mới ló ra (bug đã gặp).
          final insets = MediaQuery.of(ctx).viewInsets.bottom;
          return Padding(
            padding: EdgeInsets.only(bottom: insets),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.of(ctx).size.height * 0.8 - insets)
                    .clamp(220.0, MediaQuery.of(ctx).size.height * 0.8),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: TextField(
                      controller: _searchCtrl,
                      autofocus: true,
                      onChanged: (_) => setSheet(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 20),
                        hintText: 'Tìm trong chương',
                        suffixIcon: q.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 18),
                                tooltip: 'Xoá từ khoá',
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setSheet(() {});
                                },
                              ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        q.trim().isEmpty
                            ? 'Nhập từ khoá để tìm trong chương'
                            : '${hits.length} đoạn khớp',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ),
                  ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: EdgeInsets.only(
                        bottom: 12 + MediaQuery.of(ctx).padding.bottom,
                      ),
                      children: [
                        if (q.trim().isNotEmpty && hits.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text('Không tìm thấy "$q" trong chương'),
                          ),
                        for (final i in hits)
                          ListTile(
                            dense: true,
                            // Tô nền phần khớp từ khoá để mắt bắt ngay chỗ
                            // giống nhau giữa các kết quả.
                            title: Text.rich(
                              TextSpan(
                                children: ReaderScreen.highlightSpans(
                                  c.paragraphs[i],
                                  q,
                                  hitBase,
                                  hitMatch,
                                ),
                              ),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text('Đoạn ${i + 1}'),
                            onTap: () {
                              Navigator.pop(ctx);
                              // Kết quả tính trên chương lúc mở sheet: nếu
                              // nghe đọc đã tự sang chương kế trong lúc sheet
                              // mở thì index cũ áp vào chương mới là nhảy
                              // sai đoạn — chỉ nhảy khi còn đúng chương.
                              if (_content?.url == c.url) _gotoParagraph(i);
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _gotoParagraph(int i) {
    if (!mounted) return;
    setState(() => _flashPara = i);
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _flashPara = -1);
    });
    final ctx = i < _paraKeys.length ? _paraKeys[i].currentContext : null;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 300),
        alignment: 0.0,
      );
    }
  }

  String _voiceTitle(Map<String, String> v) {
    if (!TtsPlayer.isViVoice(v)) return v['locale'] ?? (v['name'] ?? '');
    final net = v['network_required'];
    final tag = net == '1'
        ? ' · giọng mạng'
        : (net == '0' ? ' · ngoại tuyến' : '');
    return 'Tiếng Việt (${v['locale']})$tag';
  }

  String _voiceSubtitle(Map<String, String> v) {
    const q = {
      'very high': 'rất cao',
      'high': 'cao',
      'normal': 'thường',
      'low': 'thấp',
      'very low': 'rất thấp',
    };
    final quality = q[v['quality']] ?? v['quality'] ?? '';
    final net = v['network_required'] == '1'
        ? ' · cần Internet khi tạo âm thanh'
        : '';
    return '${v['name']}$net${quality.isEmpty ? '' : ' · chất lượng $quality'}';
  }

  String _currentVoiceLabel() {
    final v = _player.currentVoice;
    return v == null ? 'Mặc định của máy' : _voiceTitle(v);
  }

  void _openVoicePicker(VoidCallback onChange) {
    String? busy;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setV) {
          final vi = _player.viVoices;
          final list = vi.isNotEmpty ? vi : _player.voices;
          bool selected(Map<String, String> v) =>
              _player.currentVoice?['name'] == v['name'] &&
              _player.currentVoice?['locale'] == v['locale'];
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.85,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(
                    'Giọng đọc',
                    style: Theme.of(ctx).textTheme.titleMedium,
                  ),
                  subtitle: Text(
                    vi.isNotEmpty
                        ? '${vi.length} giọng tiếng Việt trên máy'
                        : (list.isEmpty
                              ? 'Máy chưa trả về danh sách giọng'
                              : 'Máy chưa có giọng tiếng Việt — tạm hiện ${list.length} giọng khác'),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'Tải lại danh sách',
                    onPressed: () async {
                      await _player.reloadVoices();
                      // Sheet có thể đã đóng trong lúc chờ engine trả giọng.
                      if (!ctx.mounted) return;
                      setV(() {});
                      onChange();
                    },
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.only(
                      bottom: 12 + MediaQuery.of(ctx).padding.bottom,
                    ),
                    children: [
                      ListTile(
                        leading: Icon(
                          _player.currentVoice == null
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                        ),
                        title: const Text('Mặc định của máy'),
                        subtitle: const Text(
                          'Máy tự chọn giọng tiếng Việt tốt nhất',
                        ),
                        onTap: () async {
                          await _player.useDefaultVoice();
                          onChange();
                          if (ctx.mounted) Navigator.pop(ctx);
                        },
                      ),
                      for (final v in list)
                        ListTile(
                          leading: Icon(
                            selected(v)
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                          ),
                          title: Text(_voiceTitle(v)),
                          subtitle: Text(_voiceSubtitle(v)),
                          trailing: busy == v['name']
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.play_circle_outline),
                          onTap: busy != null
                              ? null
                              : () async {
                                  setV(() => busy = v['name']);
                                  try {
                                    final ok = await _player.selectVoice(v);
                                    onChange();
                                    if (!ok) {
                                      if (mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                              const SnackBar(
                                                content: Text(
                                                  'Không đổi được giọng này',
                                                ),
                                              ),
                                            );
                                      }
                                      return;
                                    }
                                    final file = await _player.previewVoice();
                                    if (file == null && mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Không tạo được âm thanh thử',
                                              ),
                                            ),
                                          );
                                    }
                                  } finally {
                                    // Sheet có thể đã đóng trong lúc chờ engine.
                                    if (ctx.mounted) setV(() => busy = null);
                                  }
                                },
                        ),
                    ],
                  ),
                ),
                if (vi.length == 1)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      8,
                      20,
                      12 + MediaQuery.of(ctx).padding.bottom,
                    ),
                    child: Text(
                      'Máy chỉ có 1 giọng tiếng Việt. Dùng Cao độ (trầm ↔ cao) để đổi chất giọng, '
                      'hoặc tải thêm giọng trong Cài đặt hệ thống → Ngôn ngữ & giọng nói → '
                      'Chuyển văn bản thành giọng nói.',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openAudioSettings() {
    var previewing = false;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final titleStyle = Theme.of(ctx).textTheme.titleMedium;
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.85,
            ),
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                20,
                16,
                20,
                20 + MediaQuery.of(ctx).padding.bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Cài đặt nghe & giọng đọc', style: titleStyle),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.record_voice_over_outlined),
                    title: Text('Giọng đọc: ${_currentVoiceLabel()}'),
                    subtitle: Text(
                      _player.viVoices.isEmpty
                          ? 'Chưa lấy được danh sách giọng'
                          : '${_player.viVoices.length} giọng tiếng Việt trên máy',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _openVoicePicker(() => setSheet(() {})),
                  ),
                  Text(
                    'Tốc độ đọc: ${_player.rate.toStringAsFixed(2)}x',
                    style: titleStyle,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final r in const [0.8, 1.0, 1.2, 1.5, 1.8])
                        ChoiceChip(
                          label: Text('${r.toStringAsFixed(1)}x'),
                          selected: (_player.rate - r).abs() < 0.05,
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) {
                            setSheet(() {});
                            _player.setRate(r);
                          },
                        ),
                    ],
                  ),
                  Slider(
                    value: _player.rate.clamp(0.3, 2.0),
                    min: 0.3,
                    max: 2.0,
                    divisions: 17,
                    label: '${_player.rate.toStringAsFixed(2)}x',
                    onChanged: (v) {
                      setSheet(() {});
                      _player.setRate(v);
                    },
                  ),
                  Text(
                    'Cao độ: ${_player.pitch.toStringAsFixed(1)} (trầm ↔ cao)',
                    style: titleStyle,
                  ),
                  Slider(
                    value: _player.pitch.clamp(0.5, 2.0),
                    min: 0.5,
                    max: 2.0,
                    divisions: 15,
                    label: _player.pitch.toStringAsFixed(1),
                    onChanged: (v) {
                      setSheet(() {});
                      _player.setPitch(v);
                    },
                  ),
                  FilledButton.tonalIcon(
                    onPressed: previewing
                        ? null
                        : () async {
                            setSheet(() => previewing = true);
                            String? file;
                            try {
                              file = await _player.previewVoice();
                            } finally {
                              // Synth mất vài giây: sheet có thể đã đóng giữa
                              // chừng — setSheet trên StatefulBuilder đã dispose
                              // là lỗi (giống bug dialog đã sửa ở 1.0.35).
                              if (ctx.mounted) {
                                setSheet(() => previewing = false);
                              }
                            }
                            if (!ctx.mounted) return;
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(
                                content: Text(
                                  file == null
                                      ? 'Không tạo được âm thanh thử'
                                      : 'Đang phát thử giọng hiện tại',
                                ),
                              ),
                            );
                          },
                    icon: previewing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.volume_up),
                    label: const Text('Nghe thử'),
                  ),
                  const SizedBox(height: 16),
                  Text('Hẹn giờ tắt', style: titleStyle),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('Tắt'),
                        selected: !_player.hasSleepTimer,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          _player.cancelSleepTimer();
                          setSheet(() {});
                        },
                      ),
                      ChoiceChip(
                        label: const Text('Hết chương'),
                        selected: _player.sleepAfterChapter,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          _player.setSleepAfterChapter();
                          setSheet(() {});
                        },
                      ),
                      for (final m in const [15, 30, 60])
                        ChoiceChip(
                          label: Text('$m phút'),
                          selected:
                              !_player.sleepAfterChapter &&
                              _player.sleepAt != null &&
                              (_player.remainingSleepMinutes - m).abs() <= 1,
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) {
                            _player.setSleepTimer(m);
                            setSheet(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.brightness_high),
                    title: const Text('Giữ màn hình sáng khi nghe đọc'),
                    subtitle: const Text(
                      'Tắt để tiết kiệm pin — âm thanh vẫn chạy nền như nghe nhạc.',
                    ),
                    value: _player.keepScreenOn,
                    onChanged: (v) {
                      setSheet(() {});
                      _player.setKeepScreenOn(v);
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openSettings() {
    final db = ref.read(appDbProvider);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final titleStyle = Theme.of(ctx).textTheme.titleMedium;
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.85,
            ),
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                20,
                16,
                20,
                20 + MediaQuery.of(ctx).padding.bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ReaderFontPicker(
                    fontId: _fontId,
                    onSelected: (font) {
                      setSheet(() {});
                      setState(() => _fontId = font.id);
                      db.setSetting(ReaderFonts.settingKey, font.id);
                    },
                  ),
                  const SizedBox(height: 16),
                  Text('Cỡ chữ: ${_fontSize.round()}', style: titleStyle),
                  Slider(
                    value: _fontSize,
                    min: 14,
                    max: 32,
                    divisions: 18,
                    label: '${_fontSize.round()}',
                    onChanged: (v) {
                      setSheet(() {});
                      setState(() => _fontSize = v);
                      db.setSetting('fontSize', v.toString());
                    },
                  ),
                  Text(
                    'Giãn dòng: ${_lineHeight.toStringAsFixed(1)}',
                    style: titleStyle,
                  ),
                  Slider(
                    value: _lineHeight,
                    min: 1.2,
                    max: 2.4,
                    divisions: 12,
                    label: _lineHeight.toStringAsFixed(1),
                    onChanged: (v) {
                      setSheet(() {});
                      setState(() => _lineHeight = v);
                      db.setSetting('lineHeight', v.toString());
                    },
                  ),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'light',
                        label: Text('Sáng'),
                        icon: Icon(Icons.light_mode),
                      ),
                      ButtonSegment(
                        value: 'dark',
                        label: Text('Tối'),
                        icon: Icon(Icons.dark_mode),
                      ),
                      ButtonSegment(
                        value: 'sepia',
                        label: Text('Vàng'),
                        icon: Icon(Icons.menu_book),
                      ),
                    ],
                    selected: {_theme},
                    onSelectionChanged: (s) {
                      setSheet(() {});
                      setState(() => _theme = s.first);
                      db.setSetting('readerTheme', s.first);
                    },
                  ),
                  const SizedBox(height: 16),
                  Text('Tải trước: $_prefetchCount chương', style: titleStyle),
                  Slider(
                    value: _prefetchCount.toDouble(),
                    min: 1,
                    max: 5,
                    divisions: 4,
                    label: '$_prefetchCount',
                    onChanged: (v) {
                      setSheet(() {});
                      setState(() => _prefetchCount = v.round());
                      db.setSetting('prefetchCount', '${v.round()}');
                    },
                  ),
                  Text(
                    'Tải nền chương kế để đọc liền mạch. Nghỉ 5s giữa các lần tải để tránh bị chặn.',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.swap_vert),
                    title: const Text('Phím âm lượng lật trang'),
                    subtitle: const Text(
                      'Đang nghe đọc thì phím âm lượng chỉnh tiếng như thường.',
                    ),
                    value: _volPage,
                    onChanged: (v) {
                      setSheet(() {});
                      setState(() => _volPage = v);
                      db.setSetting('volPageTurn', v ? '1' : '0');
                      _syncVolKeys();
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hideSelectionMenu();
    routeObserver.unsubscribe(this);
    _openReaders.remove(this);
    if (_openReaders.isEmpty) {
      _volChannel.setMethodCallHandler(null);
      _volChannel.invokeMethod('setEnabled', false);
    } else {
      // Màn đọc trên vừa bị gỡ: màn đọc dưới thành màn trên cùng — đồng bộ
      // lại cờ phím âm lượng theo trạng thái của nó (didPopNext có thể đã
      // chạy trước hoặc sau dispose, thứ tự nào cũng đúng).
      _openReaders.last._syncVolKeys();
    }
    _player.removeListener(_onPlayer);
    _saveTimer?.cancel();
    _flashTimer?.cancel();
    _searchCtrl.dispose();
    final c = _content;
    if (c != null && _scroll.hasClients) {
      ref.read(appDbProvider).savePosition(c.url, _scroll.offset);
    }
    _scroll.dispose();
    super.dispose();
  }

  // Vuốt ngang để sang chương trước/sau như các app đọc truyện thông dụng.
  // Cuộn dọc không đụng độ: SingleChildScrollView chỉ nhận cử chỉ dọc.
  void _onHorizontalDragEnd(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final c = _content;
    if (c == null || _loading) return;
    if (v < -500) {
      if (c.nextUrl != null) _load(c.nextUrl!);
    } else if (v > 500) {
      if (c.prevUrl != null) _load(c.prevUrl!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = _themes[_theme] ?? _themes['light']!;
    final isLightBg =
        ThemeData.estimateBrightnessForColor(bg) == Brightness.light;
    // Chỉ đặt các thuộc tính thanh trạng thái (tránh SystemUiOverlayStyle.dark/light
    // vì hai hằng đó ép systemNavigationBarColor thành màu đen trên Android < 15).
    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isLightBg ? Brightness.dark : Brightness.light,
      statusBarBrightness: isLightBg ? Brightness.light : Brightness.dark,
    );
    final c = _content;
    final chapterLine = c == null ? null : _chapterLine(c);
    final chapterName = c == null ? '' : ReaderScreen.chapterRest(c.title);
    final isPlayingThis = _player.playing && _player.chapter?.url == c?.url;
    final showBottom = c != null && (_chromeVisible || isPlayingThis);
    final mediaPad = MediaQuery.of(context).padding;
    // Giữ cố định vùng đệm trên/dưới cho nội dung đọc: thanh công cụ phủ nổi
    // lên trên chứ không đẩy/co lại khung chữ khi ẩn/hiện.
    final contentTopPad = mediaPad.top + kToolbarHeight + 12;
    final contentBottomPad = mediaPad.bottom + _bottomBarHeight + 20;
    // Giữ kiểu biểu tượng thanh trạng thái khớp nền đọc cả khi ẩn thanh trên.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: bg,
        body: AnimatedContainer(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeInOut,
          color: bg,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Stack(
                fit: StackFit.expand,
                key: _bodyStackKey,
                children: [
                  // Listener bị động: ghi điểm chạm để neo menu bôi đen, và nhận
                  // chạm ngắn (không phải giữ để chọn chữ, không phải vuốt) để ẩn
                  // thanh trên / thanh nghe.
                  Listener(
                    onPointerDown: (e) {
                      _pointerDownLocal = e.localPosition;
                      _pointerDownAt = DateTime.now();
                    },
                    onPointerUp: (e) {
                      final down = _pointerDownLocal;
                      final at = _pointerDownAt;
                      if (down == null || at == null || _content == null) {
                        return;
                      }
                      final moved = (e.localPosition - down).distance;
                      final held = DateTime.now().difference(at);
                      if (moved > 24 ||
                          held > const Duration(milliseconds: 350)) {
                        return;
                      }
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted ||
                            _ateTap ||
                            _selectedText != null ||
                            _selectionMenuEntry != null) {
                          _ateTap = false;
                          return;
                        }
                        setState(() => _chromeVisible = !_chromeVisible);
                      });
                    },
                    child: _buildBody(bg, fg, contentTopPad, contentBottomPad),
                  ),
                ],
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: !_chromeVisible,
                  child: AnimatedSlide(
                    offset: _chromeVisible ? Offset.zero : const Offset(0, -1),
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: _chromeVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Material(
                        color: bg,
                        elevation: _chromeVisible ? 2 : 0,
                        shadowColor: Colors.black26,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: fg.withValues(alpha: 0.08),
                              ),
                            ),
                          ),
                          child: AppBar(
                            primary: true,
                            backgroundColor: Colors.transparent,
                            elevation: 0,
                            scrolledUnderElevation: 0,
                            foregroundColor: fg,
                            titleSpacing: 0,
                            // AppBar nền trong suốt mặc định suy ra Brightness.dark
                            // và ép icon trắng; truyền lại style theo nền đọc.
                            systemOverlayStyle: overlayStyle,
                            // Hai dòng: số chương đứng trước để không bị cắt mất, tên
                            // chương theo sau. Chặn cỡ chữ ở mức 1.6 cho vừa chiều cao
                            // thanh tiêu đề cố định.
                            title: c == null
                                ? Text(
                                    _error != null
                                        ? 'Không mở được chương'
                                        : 'Đang tải...',
                                  )
                                : MediaQuery.withClampedTextScaling(
                                    maxScaleFactor: 1.6,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (chapterLine != null)
                                          Text(
                                            chapterLine,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        Text(
                                          chapterName.isEmpty
                                              ? c.title
                                              : chapterName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ],
                                    ),
                                  ),
                            actions: [
                              if (c != null &&
                                  (_isChineseSource ||
                                      _translateEngine != 'none'))
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: 34,
                                    minHeight: 40,
                                  ),
                                  icon: _aiTranslating
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.translate),
                                  onPressed: _loading
                                      ? null
                                      : _openTranslateSheet,
                                  tooltip: 'Dịch truyện',
                                ),
                              if (c != null)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: 34,
                                    minHeight: 40,
                                  ),
                                  icon: const Icon(Icons.search),
                                  onPressed: _loading ? null : _openSearch,
                                  tooltip: 'Tìm trong chương',
                                ),
                              if (c != null)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: 34,
                                    minHeight: 40,
                                  ),
                                  icon: const Icon(Icons.text_fields),
                                  onPressed: _openSettings,
                                  tooltip: 'Cỡ chữ & giao diện',
                                ),
                              if (c != null)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: 34,
                                    minHeight: 40,
                                  ),
                                  icon: const Icon(Icons.list),
                                  onPressed: _openToc,
                                  tooltip: 'Mục lục',
                                ),
                              if (c != null && !c.url.startsWith('book:'))
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: 34,
                                    minHeight: 40,
                                  ),
                                  icon: _addingToLib
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : Icon(
                                          _inLibrary
                                              ? Icons.library_add_check
                                              : Icons.library_add_outlined,
                                        ),
                                  onPressed: _addingToLib
                                      ? null
                                      : _addToLibrary,
                                  tooltip: _inLibrary
                                      ? 'Đã trong thư viện'
                                      : 'Thêm vào thư viện',
                                ),
                              PopupMenuButton<String>(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                tooltip: _player.hasSleepTimer
                                    ? 'Hẹn giờ đang chạy'
                                    : 'Tuỳ chọn',
                                icon: Icon(
                                  _player.hasSleepTimer
                                      ? Icons.timer
                                      : Icons.more_vert,
                                ),
                                onSelected: (v) {
                                  if (v == 'translate') _openTranslateSheet();
                                  if (v == 'marks') _openBookmarks();
                                  if (v == 'timer') _sleepTimerMenu();
                                  if (v == 'audio') _openAudioSettings();
                                  if (v == 'settings') _openSettings();
                                  if (v == 'switch') {
                                    unawaited(_openSourceSwitch());
                                  }
                                },
                                itemBuilder: (_) => [
                                  if (c != null)
                                    const PopupMenuItem(
                                      value: 'translate',
                                      child: Text('Dịch truyện (Trung → Việt)'),
                                    ),
                                  if (c != null)
                                    const PopupMenuItem(
                                      value: 'marks',
                                      child: Text('Đoạn đã đánh dấu'),
                                    ),
                                  if (c != null && !c.url.startsWith('book:'))
                                    const PopupMenuItem(
                                      value: 'switch',
                                      child: Text('Tìm truyện ở nguồn khác'),
                                    ),
                                  PopupMenuItem(
                                    value: 'timer',
                                    child: Text(
                                      _player.hasSleepTimer
                                          ? 'Hẹn giờ tắt (đang chạy)'
                                          : 'Hẹn giờ tắt',
                                    ),
                                  ),
                                  const PopupMenuItem(
                                    value: 'audio',
                                    child: Text('Cài đặt giọng đọc'),
                                  ),
                                  const PopupMenuItem(
                                    value: 'settings',
                                    child: Text('Cài đặt đọc'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // Che vùng status bar bằng nền đặc để chữ cuộn lên không đè icon
              // đồng hồ/thông báo khi thanh trên ẩn hoặc đang trượt.
              if (mediaPad.top > 0)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: mediaPad.top,
                  child: IgnorePointer(
                    child: AnimatedContainer(
                      key: const Key('reader_status_bar_bg'),
                      duration: const Duration(milliseconds: 260),
                      curve: Curves.easeInOut,
                      color: bg,
                    ),
                  ),
                ),
              if (c != null)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: !showBottom,
                    child: AnimatedSlide(
                      offset: showBottom ? Offset.zero : const Offset(0, 1),
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      child: AnimatedOpacity(
                        opacity: showBottom ? 1 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: Material(
                          color: bg.withValues(alpha: 0.96),
                          elevation: showBottom ? 4 : 0,
                          shadowColor: Colors.black26,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border(
                                top: BorderSide(
                                  color: fg.withValues(alpha: 0.08),
                                ),
                              ),
                            ),
                            child: SafeArea(
                              top: false,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                // Chỉ nút điều khiển: số chương + tên đã ở thanh trên, không
                                // lặp lại ở đây (cỡ chữ 1,6 hai thanh hiện cùng lúc).
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  children: [
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.chevron_left),
                                      color: fg,
                                      iconSize: 28,
                                      onPressed: c.prevUrl == null || _loading
                                          ? null
                                          : () => _load(c.prevUrl!),
                                      tooltip: 'Chương trước',
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.fast_rewind),
                                      color: _skipEnabled
                                          ? fg
                                          : fg.withValues(alpha: 0.35),
                                      iconSize: 24,
                                      onPressed: _loading
                                          ? null
                                          : () {
                                              if (_skipEnabled) {
                                                _player.skipPrev();
                                              } else {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                      const SnackBar(
                                                        content: Text(
                                                          'Bấm nút Nghe ở giữa trước để dùng tua câu.',
                                                        ),
                                                        duration: Duration(
                                                          seconds: 2,
                                                        ),
                                                      ),
                                                    );
                                              }
                                            },
                                      tooltip: 'Câu trước',
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: AnimatedSwitcher(
                                        duration: const Duration(
                                          milliseconds: 180,
                                        ),
                                        transitionBuilder: (child, anim) =>
                                            ScaleTransition(
                                              scale: anim,
                                              child: FadeTransition(
                                                opacity: anim,
                                                child: child,
                                              ),
                                            ),
                                        child:
                                            (isPlayingThis &&
                                                    _player.synthesizing) ||
                                                (_player.loading &&
                                                    _player.chapter?.url ==
                                                        c.url)
                                            ? SizedBox(
                                                key: const ValueKey(
                                                  'reader-tts-loading',
                                                ),
                                                width: 30,
                                                height: 30,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2.5,
                                                      color: fg,
                                                    ),
                                              )
                                            : Icon(
                                                isPlayingThis
                                                    ? Icons.pause_circle
                                                    : Icons.play_circle,
                                                key: ValueKey(
                                                  isPlayingThis
                                                      ? 'reader-tts-pause'
                                                      : 'reader-tts-play',
                                                ),
                                              ),
                                      ),
                                      color: fg,
                                      iconSize: 38,
                                      onPressed: _loading ? null : _togglePlay,
                                      tooltip: isPlayingThis
                                          ? (_player.synthesizing
                                                ? 'Đang tạo giọng đọc… (bấm để dừng)'
                                                : 'Tạm dừng đọc')
                                          : 'Nghe đọc',
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.fast_forward),
                                      color: _skipEnabled
                                          ? fg
                                          : fg.withValues(alpha: 0.35),
                                      iconSize: 24,
                                      onPressed: _loading
                                          ? null
                                          : () {
                                              if (_skipEnabled) {
                                                _player.skipNext();
                                              } else {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                      const SnackBar(
                                                        content: Text(
                                                          'Bấm nút Nghe ở giữa trước để dùng tua câu.',
                                                        ),
                                                        duration: Duration(
                                                          seconds: 2,
                                                        ),
                                                      ),
                                                    );
                                              }
                                            },
                                      tooltip: 'Câu sau',
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.chevron_right),
                                      color: fg,
                                      iconSize: 28,
                                      onPressed: c.nextUrl == null || _loading
                                          ? null
                                          : () => _load(c.nextUrl!),
                                      tooltip: 'Chương sau',
                                    ),
                                    IconButton(
                                      key: const ValueKey(
                                        'reader-audio-settings',
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(Icons.tune),
                                      color: fg,
                                      iconSize: 22,
                                      onPressed: _openAudioSettings,
                                      tooltip: 'Cài đặt nghe & giọng đọc',
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(Color bg, Color fg, double topPad, double bottomPad) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
        child: const Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      final failed = _failedUrl ?? widget.url;
      final adapter = ref.read(adapterRepoProvider).forUrl(failed);
      return Center(
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, topPad, 24, bottomPad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 48, color: fg),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: fg),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: () =>
                        _load(_failedUrl ?? widget.url, useCache: false),
                    child: const Text('Thử lại'),
                  ),
                  // Chưa cài nguồn cho trang này: "Mở WebView" không có gì để
                  // bóc (bấm vào im lặng), đưa thẳng sang màn cài nguồn.
                  if (adapter != null)
                    FilledButton.tonal(
                      onPressed: _openFallback,
                      child: const Text('Mở WebView'),
                    )
                  else
                    FilledButton.tonal(
                      // Cài xong nguồn ở màn đó thì quay lại thử mở luôn,
                      // khỏi bắt bấm Thử lại thêm lần nữa.
                      onPressed: () =>
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const SourcesScreen(),
                            ),
                          ).then((_) {
                            if (mounted) _load(failed, useCache: false);
                          }),
                      child: const Text('Mở Nguồn truyện'),
                    ),
                  ...?_loginButton(),
                ],
              ),
            ],
          ),
        ),
      );
    }
    final c = _content!;
    final style = TextStyle(
      fontFamily: ReaderFonts.familyOf(_fontId),
      fontSize: _fontSize,
      height: _lineHeight,
      color: fg,
    );
    final speakingThis = _player.playing && _player.chapter?.url == c.url;
    final activePara = speakingThis ? _player.currentParaIndex : -1;
    final chunkText = speakingThis ? (_player.currentChunk?.text ?? '') : '';
    return GestureDetector(
      onHorizontalDragEnd: _onHorizontalDragEnd,
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: EdgeInsets.fromLTRB(20, topPad, 20, bottomPad),
          // Bôi đen được chữ khi đọc (long-press/kéo): menu Copy, Đổi từ
          // (thêm vào danh sách sửa lỗi), Dịch (Google Translate). Chỉ có
          // kéo ngang để chuyển chương nên không giành gesture với chọn text.
          child: SelectionArea(
            key: _selectionAreaKey,
            // Tắt toolbar mặc định của SDK (menu hệ thống) — hành động chạy
            // qua menu dọc riêng của app cạnh chỗ bôi đen.
            contextMenuBuilder: (_, _) => const SizedBox.shrink(),
            onSelectionChanged: (sel) {
              _selectedText = (sel == null || sel.plainText.isEmpty)
                  ? null
                  : sel.plainText;
              if (_selectedText != null) {
                _showSelectionMenu();
              } else {
                _hideSelectionMenu();
                _menuScrollAnchor = null;
              }
            },
            child: TweenAnimationBuilder<double>(
              key: ValueKey(c.url),
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              builder: (context, v, child) => Opacity(
                opacity: v,
                child: Transform.translate(
                  offset: Offset(_chapterAnimDir * 16 * (1 - v), (1 - v) * 6),
                  child: child,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_pendingAiUpgrade != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Material(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(10),
                        child: ListTile(
                          dense: true,
                          leading: const Icon(Icons.auto_awesome, size: 20),
                          title: const Text('Đã có bản dịch AI mượt hơn'),
                          trailing: TextButton(
                            onPressed: _applyPendingAi,
                            child: const Text('Áp dụng'),
                          ),
                        ),
                      ),
                    ),
                  Text(
                    c.title,
                    style: style.copyWith(
                      fontSize: _fontSize + 4,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ..._paragraphWidgets(c, style, activePara, chunkText, fg),
                  if (c.nextUrl != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: FilledButton.icon(
                          onPressed: () {
                            _ateTap = true;
                            _load(c.nextUrl!);
                          },
                          icon: const Icon(Icons.arrow_forward),
                          label: const Text('Chương sau'),
                        ),
                      ),
                    ),
                  if (!c.url.startsWith('book:') && _atTocEnd)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Column(
                          children: [
                            Text(
                              'Đã hết chương đang có',
                              style: TextStyle(color: fg, fontSize: 12),
                            ),
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: _checkingNew
                                  ? null
                                  : () {
                                      _ateTap = true;
                                      _checkNewChapter();
                                    },
                              icon: _checkingNew
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.new_releases_outlined),
                              label: Text(
                                _checkingNew
                                    ? 'Đang kiểm tra...'
                                    : 'Kiểm tra chương mới',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- Bôi đen text khi đọc: menu dọc Copy / Đổi từ / Dịch / Đánh dấu ----

  /// Vị trí thanh lệnh: menu NGANG nằm sát HỘP của vùng chữ bôi đen (tính
  /// từ đoạn chứa dòng đầu tới đoạn chứa dòng cuối của text chọn — selection
  /// nhiều dòng thì hộp phủ hết các dòng). Chọn ở nửa trên body thì menu nằm
  /// ngay DƯỚI hộp, nửa dưới thì nằm ngay TRÊN (như các app đọc truyện mẫu).
  /// Menu nằm trong root overlay nên đè được lên núm kéo selection, không
  /// bị núm ăn cú bấm. Tra không ra hộp (selection lạ) thì dùng điểm chạm.
  ({Offset origin, bool below, double caretDx, double width})? _menuLayout() {
    const menuH = 54.0;
    final bodyBox =
        _bodyStackKey.currentContext?.findRenderObject() as RenderBox?;
    final bodyOrigin = bodyBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    final bodySize = bodyBox?.size ?? MediaQuery.of(context).size;
    final bodyBottom = bodyOrigin.dy + bodySize.height;

    // Hộp vùng chọn: selection NGẮN (1-2 dòng) thì neo quanh dòng chạm;
    // selection DÀI (>60 ký tự — phủ nhiều dòng/nhiều đoạn như bôi đen cả
    // đoạn) thì tính hộp từ đoạn chứa phần đầu tới đoạn chứa phần cuối của
    // text chọn — menu phải nằm ngoài toàn bộ hộp, không cắm giữa các dòng
    // đã bôi đen (bug user chụp màn: menu nằm giữa selection 5 dòng).
    final p = bodyOrigin + (_pointerDownLocal ?? Offset.zero);
    var selTop = p.dy - 20;
    var selBottom = p.dy + 20;
    final sel = (_selectedText ?? '').trim();
    var liveBox = false;
    if (sel.length > 60) {
      final probeStart = ReaderScreen.flattenForProbe(sel.substring(0, 40));
      final probeEnd = ReaderScreen.flattenForProbe(
        sel.substring(sel.length - 40),
      );
      int? first;
      int? last;
      final c = _content;
      if (c != null) {
        for (var i = 0; i < c.paragraphs.length; i++) {
          final para = c.paragraphs[i];
          if (first == null && para.contains(probeStart)) first = i;
          if (para.contains(probeEnd)) last = i;
        }
      }
      if (first != null && last != null && first <= last) {
        final startBox =
            _paraKeys[first].currentContext?.findRenderObject() as RenderBox?;
        final endBox =
            _paraKeys[last].currentContext?.findRenderObject() as RenderBox?;
        if (startBox != null && endBox != null) {
          selTop = startBox.localToGlobal(Offset.zero).dy;
          selBottom = endBox.localToGlobal(Offset.zero).dy + endBox.size.height;
          liveBox = true;
        }
      }
    }
    // Selection ngắn neo điểm chạm (không đổi khi cuộn). Hộp dài dùng
    // RenderBox đang sống — đã ăn offset, không trừ delta lần nữa.
    if (!liveBox && _menuScrollAnchor != null && _scroll.hasClients) {
      final delta = _scroll.offset - _menuScrollAnchor!;
      selTop -= delta;
      selBottom -= delta;
    }
    // Chữ đã ra khỏi body: không kẹp menu vào mép, kẻo đè lên đoạn khác.
    if (selBottom < bodyOrigin.dy || selTop > bodyBottom) return null;

    final menuW = (bodySize.width - 16).clamp(0.0, 356.0);
    final selMid = (selTop + selBottom) / 2;
    final below = selMid < bodyOrigin.dy + bodySize.height / 2;
    var y = below ? selBottom + 32 : selTop - menuH - 14;
    if (below && y + menuH > bodyBottom - 8) y = selTop - menuH - 14;
    if (!below && y < bodyOrigin.dy + 8) y = selBottom + 32;
    final mediaPad = MediaQuery.of(context).padding;
    final minY =
        bodyOrigin.dy +
        mediaPad.top +
        (_chromeVisible ? kToolbarHeight : 0) +
        8;
    final showBottom =
        _content != null &&
        (_chromeVisible ||
            (_player.playing && _player.chapter?.url == _content?.url));
    final maxY =
        (bodyBottom -
                mediaPad.bottom -
                (showBottom ? _bottomBarHeight : 0) -
                menuH -
                8)
            .clamp(minY, double.infinity);
    y = y.clamp(minY, maxY);
    // Ngang: căn giữa theo điểm chạm (chữ bôi đen thường quanh điểm đó).
    final pressX =
        bodyOrigin.dx + (_pointerDownLocal?.dx ?? bodySize.width / 2);
    var x = pressX - menuW / 2;
    x = x.clamp(
      bodyOrigin.dx + 8,
      (bodyOrigin.dx + bodySize.width - menuW - 8).clamp(
        bodyOrigin.dx + 8,
        double.infinity,
      ),
    );
    final caretDx = (pressX - x - 6.5).clamp(10.0, menuW - 24.0);
    return (origin: Offset(x, y), below: below, caretDx: caretDx, width: menuW);
  }

  /// Mũi tên nhỏ của menu hướng về vùng chữ đang bôi đen.
  Widget _menuCaret(double dx, bool below) {
    return Positioned(
      left: dx,
      top: below ? -5.5 : null,
      bottom: below ? null : -5.5,
      child: Transform.rotate(
        angle: math.pi / 4,
        child: Container(
          width: 13,
          height: 13,
          color: Theme.of(context).colorScheme.primaryContainer,
        ),
      ),
    );
  }

  Widget _selectionMenuBubble() {
    final layout = _menuLayout();
    if (layout == null) return const SizedBox.shrink();
    return Positioned(
      left: layout.origin.dx,
      top: layout.origin.dy,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.0, end: 1.0),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
        builder: (context, v, child) => Opacity(opacity: v, child: child),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Material(
              key: const Key('selection_menu'),
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
              elevation: 6,
              child: SizedBox(
                width: layout.width,
                child: Row(
                  children: [
                    _menuButton(Icons.copy_all, 'Copy', _copySelected),
                    _menuButton(Icons.edit_note, 'Đổi từ', _fixSelected),
                    _menuButton(Icons.search, 'Tìm kiếm', _searchSelected),
                    _menuButton(Icons.translate, 'Dịch', _translateSelected),
                    _menuButton(
                      Icons.bookmark_add_outlined,
                      'Đánh dấu',
                      _bookmarkSelected,
                    ),
                  ],
                ),
              ),
            ),
            _menuCaret(layout.caretDx, layout.below),
          ],
        ),
      ),
    );
  }

  Widget _menuButton(IconData icon, String label, VoidCallback onTap) {
    // onTapDown thay vì onTap: menu có thể bị gỡ ngay giữa cú chạm (bấm vào
    // menu cũng bị SelectionArea coi là "chạm ngoài vùng chọn" và xoá selection
    // → unmount menu) — nếu chờ tap-up thì hành động bị nuốt mất.
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => onTap(),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18),
              const SizedBox(height: 2),
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _clearSelection() =>
      _selectionAreaKey.currentState?.selectableRegion.clearSelection();

  Future<void> _copySelected() async {
    final text = (_selectedText ?? '').trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    _clearSelection();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Đã copy vào clipboard')));
  }

  /// Đổi từ: thêm vào danh sách sửa lỗi với cụm từ đang bôi đen, lưu xong áp
  /// lại bản sửa NGAY cho chương đang mở (không phải mở lại chương).
  Future<void> _fixSelected() async {
    final text = (_selectedText ?? '').trim();
    _clearSelection();
    if (text.isEmpty || !mounted) return;
    final db = ref.read(appDbProvider);
    final raw = _contentRaw;
    final storyUrl = raw == null ? null : _storyUrlOf(raw.url);
    final ok = await showWordFixEditor(
      context,
      db,
      initialWrong: text,
      storyChoice: storyUrl,
    );
    if (!ok || !mounted || raw == null || _contentRaw != raw) return;
    final fixed = await db.fixWords(raw, storyUrl: storyUrl);
    if (!mounted || _contentRaw != raw) return;
    setState(() {
      _content = fixed;
      _paraKeys = List.generate(fixed.paragraphs.length, (_) => GlobalKey());
      _flashPara = -1;
    });
  }

  /// Tìm kiếm: mở sheet tìm trong chương với từ khoá là text đang bôi đen —
  /// danh sách kết quả hiện luôn kèm phần khớp được tô màu.
  Future<void> _searchSelected() async {
    // plainText nhiều dòng join bằng '\n'; chương đã dẹp \s+ thành ' '.
    // Không dẹp thì từ khoá không khớp đoạn, và ô tìm hiện cả xuống dòng.
    final text = ReaderScreen.flattenForProbe(_selectedText ?? '').trim();
    _clearSelection();
    if (text.isEmpty || !mounted) return;
    _searchCtrl.text = text;
    _searchCtrl.selection = TextSelection.collapsed(offset: text.length);
    _openSearch();
  }

  /// Dịch: copy text đang bôi đen vào clipboard rồi mở Google Translate
  /// (trình duyệt ngoài) — text sẵn sàng dán vào bất kỳ công cụ dịch nào.
  Future<void> _translateSelected() async {
    final text = (_selectedText ?? '').trim();
    _clearSelection();
    if (text.isEmpty || !mounted) return;
    if (CjkUtils.stats(text).cjk > 0 && _content != null) {
      final changed = await showQuickTranslateSheet(
        context,
        ref: ref,
        selectedText: text,
        storyUrl: _storyUrlOf(_content!.url),
        storyTitle: widget.storyTitle,
      );
      if (changed && mounted) {
        await _reapplyTranslation();
      }
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    try {
      await launchUrl(
        Uri.parse(
          'https://translate.google.com/'
          '?text=${Uri.encodeQueryComponent(text)}&op=translate',
        ),
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Không mở được trình dịch: ${friendlyError(e)}'),
          ),
        );
      }
    }
  }

  /// Đoạn dưới ngón tay lúc bôi đen. Chọn câu trùng với đoạn trước đó thì
  /// đánh dấu đúng chỗ đang chạm, không nhảy lên lần xuất hiện đầu tiên.
  int? _pressedParagraphIndex() {
    final local = _pointerDownLocal;
    final body = _bodyStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (local == null || body == null || !body.hasSize) return null;
    final global = body.localToGlobal(local);
    for (var i = 0; i < _paraKeys.length; i++) {
      final box = _paraKeys[i].currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.inflate(8).contains(global)) return i;
    }
    return null;
  }

  /// Đánh dấu đoạn chứa text đang bôi đen (toggle: đã đánh dấu thì bỏ).
  Future<void> _bookmarkSelected() async {
    final sel = (_selectedText ?? '').trim();
    _clearSelection();
    final c = _content;
    if (sel.isEmpty || c == null || !mounted) return;
    final idx = ReaderScreen.bookmarkParagraphIndex(
      c.paragraphs,
      sel,
      pressedIndex: _pressedParagraphIndex(),
    );
    if (idx == null || !mounted) return;
    final para = c.paragraphs[idx];
    final added = await ref
        .read(appDbProvider)
        .toggleBookmark(
          storyUrl: _storyUrlOf(c.url),
          chapterUrl: c.url,
          chapterTitle: c.title,
          paraIndex: idx,
          snippet: para.length > 140 ? '${para.substring(0, 140)}…' : para,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added
              ? 'Đã đánh dấu đoạn ${idx + 1}'
              : 'Đã bỏ đánh dấu đoạn ${idx + 1}',
        ),
      ),
    );
  }

  /// Danh sách đánh dấu của truyện đang đọc: bấm dòng để nhảy tới đoạn, nút
  /// xoá để bỏ đánh dấu.
  Future<void> _openBookmarks() async {
    final c = _content;
    if (c == null || !mounted) return;
    final storyUrl = _storyUrlOf(c.url);
    final db = ref.read(appDbProvider);
    final items = await db.getBookmarks(storyUrl);
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Đoạn đã đánh dấu',
                          style: Theme.of(ctx).textTheme.titleMedium,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final idx = _visibleParaIndex().clamp(
                            0,
                            c.paragraphs.isEmpty ? 0 : c.paragraphs.length - 1,
                          );
                          if (c.paragraphs.isEmpty) return;
                          final para = c.paragraphs[idx];
                          final added = await db.toggleBookmark(
                            storyUrl: storyUrl,
                            chapterUrl: c.url,
                            chapterTitle: c.title,
                            paraIndex: idx,
                            snippet: para.length > 140
                                ? '${para.substring(0, 140)}…'
                                : para,
                          );
                          final fresh = await db.getBookmarks(storyUrl);
                          items
                            ..clear()
                            ..addAll(fresh);
                          if (ctx.mounted) setSheet(() {});
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  added
                                      ? 'Đã đánh dấu đoạn ${idx + 1}'
                                      : 'Đã bỏ đánh dấu đoạn ${idx + 1}',
                                ),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                        label: const Text('Đánh dấu chỗ đang đọc'),
                      ),
                    ],
                  ),
                ),
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Chưa có đoạn nào được đánh dấu. Bôi đen chữ khi đọc '
                      'rồi bấm "Đánh dấu" để lưu đoạn cần quay lại.',
                    ),
                  ),
                for (final b in items)
                  ListTile(
                    dense: true,
                    title: Text(
                      b['snippet'] as String? ?? '',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${b['chapter_title'] as String? ?? ''} · '
                      'Đoạn ${(b['para_index'] as int? ?? 0) + 1}',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Xoá đánh dấu',
                      onPressed: () async {
                        await db.removeBookmark(b['id'] as int);
                        items.removeWhere((x) => x['id'] == b['id']);
                        // Sheet có thể đã đóng trong lúc chờ DB — setSheet
                        // trên StatefulBuilder đã dispose là lỗi.
                        if (ctx.mounted) setSheet(() {});
                      },
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      _jumpToBookmark(b);
                    },
                  ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }

  void _jumpToBookmark(Map<String, dynamic> b) {
    final chapterUrl = b['chapter_url'] as String?;
    final para = b['para_index'] as int?;
    if (chapterUrl == null || para == null || !mounted) return;
    final c = _content;
    if (c != null && sameChapterUrl(c.url, chapterUrl)) {
      _gotoParagraph(para);
      return;
    }
    // Chương khác: mở màn đọc mới và nhảy thẳng tới đoạn.
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          url: chapterUrl,
          storyUrl: _storyUrlOf(chapterUrl),
          initialParagraph: para,
        ),
      ),
    );
  }

  /// Dựng danh sách đoạn, giữ nguyên object cho đoạn thường để Flutter bỏ qua
  /// subtree. Chỉ đoạn đang đọc/đoạn nháy sáng cần dựng mới.
  List<Widget> _paragraphWidgets(
    ChapterContent c,
    TextStyle style,
    int active,
    String chunkText,
    Color fg,
  ) {
    final showBilingual =
        _bilingual &&
        _translateEngine != 'none' &&
        _originalChinese != null &&
        _originalChinese!.paragraphs.length == c.paragraphs.length;
    final styleKey =
        '$_fontId|$_fontSize|$_lineHeight|${fg.toARGB32()}|$showBilingual';
    var base = _paraBaseCache;
    if (base == null ||
        !identical(c, _paraBaseContent) ||
        styleKey != _paraBaseStyle ||
        base.length != c.paragraphs.length) {
      base = [
        for (var i = 0; i < c.paragraphs.length; i++)
          Text(
            c.paragraphs[i],
            key: i < _paraKeys.length ? _paraKeys[i] : null,
            style: style,
          ),
      ];
      _paraBaseCache = base;
      _paraBaseContent = c;
      _paraBaseStyle = styleKey;
    }
    final pad = EdgeInsets.only(bottom: _fontSize * 0.7);
    final origStyle = showBilingual
        ? style.copyWith(
            fontSize: (_fontSize * 0.78).clamp(11.0, 22.0),
            height: 1.45,
            color: fg.withValues(alpha: 0.62),
          )
        : null;
    return [
      for (var i = 0; i < c.paragraphs.length; i++)
        Padding(
          padding: pad,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showBilingual)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    _originalChinese!.paragraphs[i],
                    style: origStyle,
                  ),
                ),
              (i == active && chunkText.isNotEmpty) || _flashPara == i
                  ? _paragraph(
                      i,
                      c.paragraphs[i],
                      style,
                      i == active,
                      chunkText,
                    )
                  : base[i],
            ],
          ),
        ),
    ];
  }

  Widget _paragraph(
    int i,
    String p,
    TextStyle style,
    bool active,
    String chunkText,
  ) {
    final key = i < _paraKeys.length ? _paraKeys[i] : null;
    if (!active || chunkText.isEmpty) {
      return Text(
        p,
        key: key,
        // Nháy sáng đoạn vừa nhảy tới từ kết quả tìm kiếm (2.5s rồi tự tắt).
        style: _flashPara == i
            ? style.copyWith(backgroundColor: const Color(0x66FFB74D))
            : style,
      );
    }
    final sentences = p.split(TtsPlayer.sentenceSplit);
    return Text.rich(
      key: key,
      TextSpan(
        children: [
          for (final s in sentences)
            TextSpan(
              text: '$s ',
              style: chunkText.contains(s)
                  ? style.copyWith(backgroundColor: const Color(0x66FFB74D))
                  : style,
            ),
        ],
      ),
    );
  }
}
