import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../translate/local_mt_models.dart';

/// Màn quản lý bộ nhớ & dữ liệu tải về: chương web lưu tạm, mô hình AI trên
/// máy và gói từ điển tải thêm.
class StorageScreen extends ConsumerStatefulWidget {
  const StorageScreen({super.key});

  @override
  ConsumerState<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends ConsumerState<StorageScreen> {
  bool _loading = true;
  bool _busy = false;
  int _cacheCount = 0;
  int _pinnedCount = 0;
  int _dictBytes = 0;
  final Map<LocalMtModelId, int> _localMtBytes = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final db = ref.read(appDbProvider);
    final svc = ref.read(translationServiceProvider);
    var cacheCount = 0;
    var pinnedCount = 0;
    try {
      cacheCount = await db.webCacheCount();
      pinnedCount = await db.pinnedWebCount();
    } catch (_) {}
    final dictBytes = await svc.dict.downloadedBytes();
    final mtBytes = <LocalMtModelId, int>{};
    for (final pack in LocalMtPack.all) {
      mtBytes[pack.modelId] = await svc.localMtManager.installedBytes(pack);
    }
    if (!mounted) return;
    setState(() {
      _cacheCount = cacheCount;
      _pinnedCount = pinnedCount;
      _dictBytes = dictBytes;
      _localMtBytes
        ..clear()
        ..addAll(mtBytes);
      _loading = false;
    });
  }

  String _formatMb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  Future<void> _clearCache() async {
    final removable = _cacheCount - _pinnedCount;
    if (removable <= 0 || _busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dlg) => AlertDialog(
        title: const Text('Xoá chương web lưu tạm?'),
        content: Text(
          'Xoá $removable chương web lưu tạm. Chương đã tải trước (ghim) và '
          'sách nhập từ file không bị đụng tới.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlg, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dlg, true),
            child: const Text('Xoá'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(appDbProvider).clearWebCache();
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Đã xoá chương lưu tạm'
            '${_pinnedCount > 0 ? ', giữ $_pinnedCount chương đã ghim' : ''}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deletePack(LocalMtPack pack) async {
    if (_busy) return;
    final bytes = _localMtBytes[pack.modelId] ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dlg) => AlertDialog(
        title: Text('Xoá ${pack.shortName}?'),
        content: Text(
          'Giải phóng ${_formatMb(bytes)} bộ nhớ. Bạn có thể tải lại bất cứ lúc nào trong Cài đặt dịch.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlg, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dlg, true),
            child: const Text('Xoá'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final svc = ref.read(translationServiceProvider);
      await svc.localMt.unload().catchError((_) {});
      await svc.localMtManager.deletePack(pack);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Đã xoá ${pack.shortName}')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteDict() async {
    if (_busy || _dictBytes <= 0) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dlg) => AlertDialog(
        title: const Text('Xoá gói từ điển tải thêm?'),
        content: Text(
          'Giải phóng ${_formatMb(_dictBytes)}. Ứng dụng vẫn giữ từ điển gọn có sẵn.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dlg, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dlg, true),
            child: const Text('Xoá'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(translationServiceProvider)
          .dict
          .removeDownloadedVietPhrase();
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Đã xoá gói từ điển tải thêm')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final removable = _cacheCount - _pinnedCount;
    return Scaffold(
      appBar: AppBar(title: const Text('Bộ nhớ & dữ liệu tải về')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: Text(
                      'Chương web lưu tạm: $_cacheCount chương'
                      '${_pinnedCount > 0 ? ' ($_pinnedCount đã ghim)' : ''}',
                    ),
                    subtitle: const Text(
                      'Bản lưu tạm để mở lại nhanh (tối đa 500 chương). '
                      'Chương đã tải trước và sách trong máy không bị xoá.',
                    ),
                    trailing: TextButton(
                      onPressed: removable <= 0 || _busy ? null : _clearCache,
                      child: const Text('Xoá tạm'),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < LocalMtPack.all.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        Builder(
                          builder: (_) {
                            final pack = LocalMtPack.all[i];
                            final bytes = _localMtBytes[pack.modelId] ?? 0;
                            final installed = bytes > 0;
                            return ListTile(
                              leading: const Icon(Icons.memory_outlined),
                              title: Text(pack.shortName),
                              subtitle: Text(
                                installed
                                    ? 'Đã tải (${_formatMb(bytes)})'
                                    : 'Chưa tải (${pack.sizeLabel})',
                              ),
                              trailing: installed
                                  ? TextButton(
                                      onPressed: _busy
                                          ? null
                                          : () => _deletePack(pack),
                                      child: const Text('Xoá'),
                                    )
                                  : null,
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.menu_book_outlined),
                    title: const Text('Gói từ điển dịch nhanh tải thêm'),
                    subtitle: Text(
                      _dictBytes > 0
                          ? 'Đang dùng ${_formatMb(_dictBytes)}'
                          : 'Chưa tải thêm (đang dùng bản gọn có sẵn)',
                    ),
                    trailing: _dictBytes > 0
                        ? TextButton(
                            onPressed: _busy ? null : _deleteDict,
                            child: const Text('Xoá'),
                          )
                        : null,
                  ),
                ),
              ],
            ),
    );
  }
}
