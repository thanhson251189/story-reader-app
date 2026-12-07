import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'web_fetcher.dart';

class WebViewFallbackScreen extends StatefulWidget {
  final String url;
  final String extractJs;
  const WebViewFallbackScreen({
    super.key,
    required this.url,
    required this.extractJs,
  });

  @override
  State<WebViewFallbackScreen> createState() => _WebViewFallbackScreenState();
}

class _WebViewFallbackScreenState extends State<WebViewFallbackScreen> {
  InAppWebViewController? _controller;
  bool _extracting = false;
  bool _pageLoading = true;
  int _fails = 0;

  bool _hasMeaningfulData(Map<String, dynamic> map) {
    final paras = map['paragraphs'];
    if (paras is List && paras.isNotEmpty) return true;
    final chapters = map['chapters'];
    if (chapters is List && chapters.isNotEmpty) return true;
    final results = map['results'];
    if (results is List) return true;
    if (map['hasContent'] == true) return true;
    return false;
  }

  Future<void> _extract() async {
    final c = _controller;
    if (c == null || _extracting) return;
    setState(() => _extracting = true);
    try {
      final r = await c.evaluateJavascript(source: widget.extractJs);
      if (r is String && r.isNotEmpty && mounted) {
        final decoded = jsonDecode(r) as Map<String, dynamic>;
        if (_hasMeaningfulData(decoded)) {
          Navigator.pop(context, decoded);
          return;
        }
      }
    } catch (_) {}
    if (mounted) {
      _fails++;
      setState(() => _extracting = false);
      final msg = _pageLoading
          ? 'Trang vẫn đang tải, đợi thanh tiến độ chạy xong rồi bấm lại.'
          : (_fails >= 2
                ? 'Vẫn chưa đọc được chữ trên trang này. Nguồn có thể đã đổi giao diện hoặc cần đăng nhập.'
                : 'Chưa thấy nội dung truyện. Nếu có ô xác minh/đăng nhập trên trang, hãy hoàn tất trước rồi bấm lại.');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Mở trang trực tiếp'),
        actions: [
          IconButton(
            tooltip: 'Tải lại trang',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(() => _pageLoading = true);
              _controller?.reload();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          Material(
            color: scheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 18, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Nếu trang có ô xác minh hoặc đăng nhập, hãy thực hiện ngay bên dưới. '
                      'Khi chữ truyện đã hiện ra, bấm "Lấy nội dung".',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            height: 2,
            child: _pageLoading
                ? const LinearProgressIndicator(minHeight: 2)
                : null,
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(widget.url)),
              initialSettings: WebFetcher.settings,
              onWebViewCreated: (c) => _controller = c,
              onLoadStart: (_, _) {
                if (mounted) setState(() => _pageLoading = true);
              },
              onLoadStop: (_, _) {
                if (mounted) setState(() => _pageLoading = false);
              },
              onReceivedError: (_, _, _) {
                if (mounted) setState(() => _pageLoading = false);
              },
              onReceivedHttpError: (_, _, _) {
                if (mounted) setState(() => _pageLoading = false);
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _extracting ? null : _extract,
        icon: _extracting
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.document_scanner),
        label: Text(_extracting ? 'Đang lấy...' : 'Lấy nội dung'),
      ),
    );
  }
}
