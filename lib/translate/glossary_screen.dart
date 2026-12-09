import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import '../update/app_updater.dart';
import 'glossary.dart';

/// Màn quản lý Từ điển tên riêng / thuật ngữ (Glossary / Names) cho công cụ dịch.
/// Mở từ màn đọc có thể truyền [storyUrl] để lọc và thêm nhanh cho truyện đó.
class GlossaryScreen extends ConsumerStatefulWidget {
  final String? storyUrl;
  final String? storyTitle;

  const GlossaryScreen({super.key, this.storyUrl, this.storyTitle});

  @override
  ConsumerState<GlossaryScreen> createState() => _GlossaryScreenState();
}

class _GlossaryScreenState extends ConsumerState<GlossaryScreen> {
  List<GlossaryEntry> _entries = const [];
  Map<String, String> _titles = const {};
  bool _loading = true;
  bool _onlyThisStory = false;
  String _query = '';
  final _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _onlyThisStory = widget.storyUrl != null;
    unawaited(_load());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final db = ref.read(appDbProvider);
    final list = await db.getGlossary(
      storyUrl: _onlyThisStory ? widget.storyUrl : null,
      includeGlobal: !_onlyThisStory,
    );
    final lib = await db.getLibrary();
    if (!mounted) return;
    setState(() {
      _entries = list;
      _titles = {
        for (final r in lib)
          if (r['story_url'] is String && r['title'] is String)
            normalizeChapterUrl(r['story_url'] as String): r['title'] as String,
      };
      _loading = false;
    });
  }

  List<GlossaryEntry> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _entries;
    return [
      for (final e in _entries)
        if (e.source.toLowerCase().contains(q) ||
            e.target.toLowerCase().contains(q))
          e,
    ];
  }

  String _scopeLabel(GlossaryEntry e) {
    if (e.isGlobal) return 'Mọi truyện';
    final key = normalizeChapterUrl(e.storyUrl!);
    return _titles[key] ??
        (widget.storyUrl != null && e.sameScope(widget.storyUrl)
            ? (widget.storyTitle ?? 'Truyện hiện tại')
            : 'Chỉ một truyện');
  }

  Future<void> _openEditor({GlossaryEntry? existing}) async {
    final ok = await showGlossaryEditor(
      context,
      ref.read(appDbProvider),
      initialSource: existing?.source,
      initialTarget: existing?.target,
      storyChoice: existing == null ? widget.storyUrl : existing.storyUrl,
      storyTitle: widget.storyTitle,
    );
    if (ok) await _load();
  }

  Future<void> _importNames() async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.any);
      final path = picked?.path;
      if (path == null || !mounted) return;
      final raw = await File(path).readAsString();
      String? targetScope;
      if (widget.storyUrl != null && mounted) {
        targetScope = await showDialog<String?>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Phạm vi nhập từ điển'),
            content: const Text(
              'Bạn muốn áp dụng danh sách vừa chọn cho truyện đang đọc hay mọi truyện?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, '__global__'),
                child: const Text('Mọi truyện'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, widget.storyUrl),
                child: const Text('Chỉ truyện này'),
              ),
            ],
          ),
        );
        if (targetScope == null || !mounted) return;
      }
      final scope = (targetScope == '__global__') ? null : targetScope;
      final parsed = parseNamesTxt(raw, storyUrl: scope);
      if (parsed.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Không đọc được mục nào (cần định dạng ChữHán=NghĩaViệt).',
            ),
          ),
        );
        return;
      }
      await ref.read(appDbProvider).upsertGlossaryBatch(parsed);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Đã nhập ${parsed.length} mục từ điển')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Nhập lỗi: ${friendlyError(e)}')));
    }
  }

  Future<void> _exportNames() async {
    if (_filtered.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Chưa có mục nào để xuất')));
      return;
    }
    try {
      final dir = Directory(
        p.join((await getTemporaryDirectory()).path, 'backup'),
      );
      await dir.create(recursive: true);
      final file = File(p.join(dir.path, 'Names.txt'));
      await file.writeAsString(exportNamesTxt(_filtered));
      await AppUpdater.shareFile(file.path);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Xuất lỗi: ${friendlyError(e)}')));
    }
  }

  Future<void> _deleteEntry(GlossaryEntry e) async {
    if (e.id == null) return;
    await ref.read(appDbProvider).deleteGlossary(e.id!);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filtered;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Từ điển tên riêng (Glossary)'),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'import') unawaited(_importNames());
              if (v == 'export') unawaited(_exportNames());
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'import',
                child: Text('Nhập file Names.txt'),
              ),
              PopupMenuItem(
                value: 'export',
                child: Text('Xuất & Chia sẻ Names.txt'),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _openEditor(),
        tooltip: 'Thêm tên riêng',
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: 'Tìm chữ Hán hoặc tên tiếng Việt',
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _searchCtrl.clear();
                          _query = '';
                        }),
                      ),
              ),
            ),
          ),
          if (widget.storyUrl != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  FilterChip(
                    label: const Text('Chỉ truyện này'),
                    selected: _onlyThisStory,
                    onSelected: (v) {
                      setState(() {
                        _onlyThisStory = v;
                        _loading = true;
                      });
                      unawaited(_load());
                    },
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Tất cả'),
                    selected: !_onlyThisStory,
                    onSelected: (v) {
                      setState(() {
                        _onlyThisStory = !v;
                        _loading = true;
                      });
                      unawaited(_load());
                    },
                  ),
                ],
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : visible.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Chưa có tên riêng nào.\n'
                        'Bấm + để thêm hoặc dùng "Nhập file Names.txt" từ menu góc phải.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: visible.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final e = visible[i];
                      return ListTile(
                        title: Text('${e.source}  →  ${e.target}'),
                        subtitle: Text(_scopeLabel(e)),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Xoá',
                          onPressed: () => _deleteEntry(e),
                        ),
                        onTap: () => _openEditor(existing: e),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/// Hộp thoại thêm/sửa một cặp tên riêng trong Glossary.
Future<bool> showGlossaryEditor(
  BuildContext context,
  dynamic db, {
  String? initialSource,
  String? initialTarget,
  String? storyChoice,
  String? storyTitle,
}) async {
  final srcCtrl = TextEditingController(text: initialSource ?? '');
  final dstCtrl = TextEditingController(text: initialTarget ?? '');
  var thisStoryOnly = storyChoice != null && storyChoice.isNotEmpty;

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(
          initialSource == null
              ? 'Thêm vào từ điển tên riêng'
              : 'Sửa tên riêng',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: srcCtrl,
                decoration: const InputDecoration(
                  labelText: 'Chữ Hán gốc',
                  hintText: 'Ví dụ: 韩立',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: dstCtrl,
                autofocus: initialSource != null,
                decoration: const InputDecoration(
                  labelText: 'Tên tiếng Việt',
                  hintText: 'Ví dụ: Hàn Lập',
                ),
              ),
              if (storyChoice != null && storyChoice.isNotEmpty) ...[
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Chỉ áp dụng truyện này'),
                  subtitle: Text(
                    storyTitle?.isNotEmpty == true
                        ? storyTitle!
                        : 'Tắt để áp dụng cho mọi truyện',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  value: thisStoryOnly,
                  onChanged: (v) => setState(() => thisStoryOnly = v),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () async {
              final s = srcCtrl.text.trim();
              final d = dstCtrl.text.trim();
              if (s.isEmpty || d.isEmpty) return;
              await db.upsertGlossary(
                GlossaryEntry(
                  source: s,
                  target: d,
                  storyUrl: thisStoryOnly ? storyChoice : null,
                ),
              );
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: const Text('Lưu'),
          ),
        ],
      ),
    ),
  );
  srcCtrl.dispose();
  dstCtrl.dispose();
  return ok == true;
}
