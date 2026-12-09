import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../core/providers.dart';
import '../data/app_db.dart';
import '../discover/discover_opener.dart';
import '../local/book_importer.dart';
import '../reader/reader_screen.dart';
import '../reader/toc_screen.dart';
import '../sources/sources_screen.dart';

/// Link web đủ để mở chương: có scheme và tên miền. Link sách trong máy
/// (`book:`) đi đường khác.
bool isWebChapterLink(String raw) {
  final u = raw.trim();
  if (u.isEmpty || u.startsWith('book:')) return false;
  final uri = Uri.tryParse(u);
  return uri != null && uri.hasScheme && uri.host.contains('.');
}

/// Người dùng hay dán link thiếu `https://` — tự thêm thay vì bắt sửa tay.
String normalizeWebLink(String raw) {
  final u = raw.trim();
  if (u.isEmpty || u.startsWith('book:') || u.contains('://')) return u;
  return 'https://$u';
}

class _ProbeDialog extends StatelessWidget {
  final VoidCallback onCancel;
  const _ProbeDialog({required this.onCancel});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: const Row(
        children: [
          CircularProgressIndicator(),
          SizedBox(width: 16),
          Expanded(child: Text('Đang nhận diện trang…')),
        ],
      ),
      actions: [TextButton(onPressed: onCancel, child: const Text('Huỷ'))],
    );
  }
}

/// Dán link từ hộp thoại: nhận cả link chương lẫn link trang truyện. Link
/// chương mở thẳng màn đọc; link truyện mở mục lục để chọn chương. Nếu chưa cài
/// nguồn mà người dùng bấm sang màn Nguồn truyện cài xong thì tự mở tiếp link
/// vừa dán, không bắt dán lại từ đầu.
Future<void> openPastedLink(BuildContext context, String raw) async {
  final url = normalizeWebLink(raw);
  if (url.startsWith('book:')) {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ReaderScreen(url: url)),
    );
    return;
  }
  if (!isWebChapterLink(url)) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Link không hợp lệ, dán link truyện hoặc chương đầy đủ (https://...)',
        ),
      ),
    );
    return;
  }
  final container = ProviderScope.containerOf(context, listen: false);
  final repo = container.read(adapterRepoProvider);
  if (repo.forUrl(url) == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Trang này chưa cài nguồn trong app'),
        action: SnackBarAction(
          label: 'Cài nguồn',
          onPressed: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SourcesScreen()),
            );
            if (context.mounted && repo.forUrl(url) != null) {
              await openPastedLink(context, url);
            }
          },
        ),
      ),
    );
    return;
  }
  var cancelled = false;
  var dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dlgCtx) => _ProbeDialog(
      onCancel: () {
        cancelled = true;
        dialogOpen = false;
        Navigator.of(dlgCtx).pop();
      },
    ),
  ).then((_) {
    cancelled = true;
    dialogOpen = false;
  });
  DiscoverPage page;
  try {
    page = await DiscoverOpener(
      fetcher: container.read(webFetcherProvider),
      repo: repo,
    ).open(url);
  } catch (e) {
    page = DiscoverPage.failed(url, friendlyError(e));
  }
  if (!context.mounted || cancelled) return;
  if (dialogOpen) {
    dialogOpen = false;
    Navigator.of(context, rootNavigator: true).pop();
  }
  final chapter = page.chapter;
  if (chapter != null) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ReaderScreen(url: chapter.url.isEmpty ? url : chapter.url),
      ),
    );
    return;
  }
  if (page.story != null) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TocScreen(
          storyUrl: url,
          storyTitle: page.story!.title,
          fromOutsideReader: true,
        ),
      ),
    );
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(page.error ?? 'Không mở được trang này')),
  );
}

/// Mở link đã biết là chương (thẻ "Đọc tiếp", mục lục): vào thẳng màn đọc,
/// không dò lại trang.
Future<void> openWebLink(
  BuildContext context,
  String raw, {
  String? storyUrl,
  String? storyTitle,
}) async {
  final u = normalizeWebLink(raw);
  if (u.startsWith('book:')) {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            ReaderScreen(url: u, storyUrl: storyUrl, storyTitle: storyTitle),
      ),
    );
    return;
  }
  if (!isWebChapterLink(u)) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Link không hợp lệ, dán link chương đầy đủ (https://...)',
        ),
      ),
    );
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) =>
          ReaderScreen(url: u, storyUrl: storyUrl, storyTitle: storyTitle),
    ),
  );
}

Future<void> showPasteLinkDialog(BuildContext context) async {
  final url = await showDialog<String>(
    context: context,
    builder: (_) => const _PasteLinkDialog(),
  );
  if (url == null || !context.mounted) return;
  await openPastedLink(context, url);
}

class _PasteLinkDialog extends StatefulWidget {
  const _PasteLinkDialog();

  @override
  State<_PasteLinkDialog> createState() => _PasteLinkDialogState();
}

class _PasteLinkDialogState extends State<_PasteLinkDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Dán link truyện hoặc chương'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(
          hintText: 'https://...',
          helperText: 'Link chương mở luôn; link trang truyện mở mục lục.',
          suffixIcon: IconButton(
            tooltip: 'Dán',
            icon: const Icon(Icons.content_paste),
            onPressed: () async {
              final data = await Clipboard.getData(Clipboard.kTextPlain);
              if (data?.text != null && mounted) _ctrl.text = data!.text!;
            },
          ),
        ),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Huỷ'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text),
          child: const Text('Mở'),
        ),
      ],
    );
  }
}

/// Chọn file EPUB/MOBI/FB2/TXT, nhập vào máy, rồi mở chương đầu.
Future<void> pickAndImportBook(BuildContext context, AppDb db) async {
  PlatformFile? picked;
  try {
    picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['epub', 'mobi', 'azw', 'azw3', 'fb2', 'txt'],
    );
  } catch (_) {
    // Một số trình quản lý file Android cũ không hỗ trợ lọc đuôi tuỳ chỉnh:
    // rơi về chọn mọi loại file để không kẹt người dùng.
    try {
      picked = await FilePicker.pickFile(type: FileType.any);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Không mở được trình chọn file: ${friendlyError(e)}'),
          ),
        );
      }
      return;
    }
  }
  final path = picked?.path;
  if (path == null || !context.mounted) return;
  var cancelled = false;
  var dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dlgCtx) => AlertDialog(
      content: const Row(
        children: [
          CircularProgressIndicator(),
          SizedBox(width: 16),
          Expanded(child: Text('Đang nhập sách...')),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            cancelled = true;
            dialogOpen = false;
            Navigator.of(dlgCtx).pop();
          },
          child: const Text('Ẩn'),
        ),
      ],
    ),
  ).then((_) => dialogOpen = false);
  try {
    final result = await BookImporter(db).importFile(path);
    if (context.mounted && dialogOpen) {
      dialogOpen = false;
      Navigator.of(context, rootNavigator: true).pop();
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã nhập "${result.title}" (${result.chapters} chương)'),
      ),
    );
    if (cancelled) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          url: '${result.storyUrl}:0',
          storyUrl: result.storyUrl,
          storyTitle: result.title,
        ),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      if (dialogOpen) {
        dialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nhập sách lỗi: ${friendlyError(e)}')),
      );
    }
  }
}
