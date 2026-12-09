import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import 'cjk_utils.dart';
import 'glossary.dart';
import 'glossary_screen.dart';
import 'translation_settings_screen.dart';
import 'translation_service.dart';

enum ReaderTranslateAction { reloadTranslation, retranslateAi, toggleBilingual }

/// BottomSheet điều khiển dịch ngay trong Màn đọc.
Future<ReaderTranslateAction?> showReaderTranslateSheet(
  BuildContext context, {
  required WidgetRef ref,
  required String storyUrl,
  required String? storyTitle,
  required ChapterContent? originalChinese,
  required String engineUsed,
  required String? aiModel,
  required bool bilingual,
}) async {
  final svc = ref.read(translationServiceProvider);
  final db = ref.read(appDbProvider);
  var override = await svc.getStoryModeOverride(storyUrl);
  final settings = await svc.loadSettings();
  var bilingualState = bilingual;
  var extracting = false;

  if (!context.mounted) return null;

  return showModalBottomSheet<ReaderTranslateAction>(
    context: context,
    isScrollControlled: true,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final engineLabel = switch (engineUsed) {
          'ai' => 'Bản dịch AI${aiModel == null ? '' : ' ($aiModel)'}',
          'convert' => 'Bản Convert Offline',
          _ => 'Bản gốc (không dịch)',
        };
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Dịch truyện (Trung → Việt)',
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Đang hiển thị: $engineLabel',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Text(
                  'Chế độ cho truyện này',
                  style: Theme.of(ctx).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('Mặc định'),
                      selected: override == null,
                      onSelected: (_) async {
                        await svc.setStoryModeOverride(storyUrl, null);
                        if (ctx.mounted) {
                          Navigator.pop(
                            ctx,
                            ReaderTranslateAction.reloadTranslation,
                          );
                        }
                      },
                    ),
                    for (final m in TranslationMode.values)
                      ChoiceChip(
                        label: Text(TranslationService.modeLabel(m)),
                        selected: override == m,
                        onSelected: (_) async {
                          await svc.setStoryModeOverride(storyUrl, m);
                          if (ctx.mounted) {
                            Navigator.pop(
                              ctx,
                              ReaderTranslateAction.reloadTranslation,
                            );
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Xem song ngữ (Trung – Việt)'),
                  subtitle: const Text(
                    'Hiện câu gốc tiếng Trung phía trên đoạn dịch',
                  ),
                  value: bilingualState,
                  onChanged: (v) async {
                    setSheet(() => bilingualState = v);
                    await db.setSetting(
                      TranslationService.keyBilingual,
                      v ? '1' : '0',
                    );
                    if (ctx.mounted) {
                      Navigator.pop(ctx, ReaderTranslateAction.toggleBilingual);
                    }
                  },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.auto_awesome),
                  title: const Text('Dịch lại chương bằng AI'),
                  subtitle: Text(
                    settings.aiConfig.hasKey
                        ? 'Dùng khi vừa cập nhật tên riêng hoặc muốn dịch mượt lại'
                        : 'Chưa nhập API Key trong Cài đặt dịch',
                  ),
                  onTap: !settings.aiConfig.hasKey
                      ? null
                      : () => Navigator.pop(
                          ctx,
                          ReaderTranslateAction.retranslateAi,
                        ),
                ),
                if (originalChinese != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: extracting
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.manage_search),
                    title: const Text('AI trích xuất tên riêng từ chương này'),
                    subtitle: const Text(
                      'Tự tìm tên nhân vật, tông môn, địa danh để lưu Glossary',
                    ),
                    onTap: extracting || !settings.aiConfig.hasKey
                        ? null
                        : () async {
                            setSheet(() => extracting = true);
                            try {
                              final items = await svc.ai.extractGlossary(
                                originalChinese,
                                config: settings.aiConfig,
                                storyUrl: storyUrl,
                              );
                              if (!ctx.mounted) return;
                              setSheet(() => extracting = false);
                              final added = await _pickExtractedGlossary(
                                ctx,
                                db,
                                items,
                              );
                              if (added > 0 && ctx.mounted) {
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Đã lưu $added tên riêng vào từ điển',
                                    ),
                                  ),
                                );
                              }
                            } catch (e) {
                              if (!ctx.mounted) return;
                              setSheet(() => extracting = false);
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Trích xuất lỗi: ${friendlyError(e)}',
                                  ),
                                ),
                              );
                            }
                          },
                  ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.menu_book_outlined),
                  title: const Text('Từ điển tên riêng truyện này'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.push(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => GlossaryScreen(
                          storyUrl: storyUrl,
                          storyTitle: storyTitle,
                        ),
                      ),
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.tune),
                  title: const Text('Cài đặt AI & VietPhrase'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.push(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => const TranslationSettingsScreen(),
                      ),
                    );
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

Future<int> _pickExtractedGlossary(
  BuildContext context,
  dynamic db,
  List<GlossaryEntry> items,
) async {
  if (items.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Không tìm thấy tên riêng mới.')),
    );
    return 0;
  }
  final selected = List<bool>.filled(items.length, true);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text('Chọn tên riêng để lưu (${items.length})'),
        content: SizedBox(
          width: double.maxFinite,
          height: 320,
          child: ListView.builder(
            itemCount: items.length,
            itemBuilder: (_, i) => CheckboxListTile(
              dense: true,
              value: selected[i],
              onChanged: (v) => setState(() => selected[i] = v == true),
              title: Text('${items[i].source}  →  ${items[i].target}'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Huỷ'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Lưu đã chọn'),
          ),
        ],
      ),
    ),
  );
  if (ok != true) return 0;
  final toSave = [
    for (var i = 0; i < items.length; i++)
      if (selected[i]) items[i],
  ];
  if (toSave.isNotEmpty) {
    await db.upsertGlossaryBatch(toSave);
  }
  return toSave.length;
}

/// Sheet dịch nhanh đoạn chữ Hán bôi đen trong màn đọc (kèm Hán-Việt và nút thêm Glossary).
/// Trả về true nếu người dùng có thêm từ mới vào Glossary.
Future<bool> showQuickTranslateSheet(
  BuildContext context, {
  required WidgetRef ref,
  required String selectedText,
  required String storyUrl,
  required String? storyTitle,
}) async {
  final svc = ref.read(translationServiceProvider);
  final db = ref.read(appDbProvider);
  await svc.dict.ensureLoaded();
  final glossary = await db.getGlossary(storyUrl: storyUrl);
  final storyNames = <String, String>{};
  final globalNames = <String, String>{};
  for (final g in glossary) {
    if (g.isGlobal) {
      globalNames[g.source] = g.target;
    } else {
      storyNames[g.source] = g.target;
    }
  }
  final converted = svc.converter.convertText(
    selectedText,
    storyNames: storyNames,
    globalNames: globalNames,
  );
  final alternatives = svc.converter.alternativeMeanings(
    selectedText,
    storyNames: storyNames,
    globalNames: globalNames,
  );
  final hanViet = svc.converter.hanVietBreakdown(selectedText);
  if (!context.mounted) return false;

  var addedGlossary = false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Dịch nhanh', style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 8),
            SelectableText(
              selectedText,
              style: Theme.of(ctx).textTheme.bodyMedium
                  ?.copyWith(color: Theme.of(ctx).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            SelectableText(
              converted,
              style: Theme.of(ctx).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            if (hanViet.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Hán-Việt: $hanViet',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
            if (alternatives.length > 1) ...[
              const SizedBox(height: 12),
              Text(
                'Chọn nghĩa khác (chạm để lưu cho truyện này):',
                style: Theme.of(ctx).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final alt in alternatives.take(8))
                    ActionChip(
                      label: Text(alt),
                      onPressed: () async {
                        await db.upsertGlossary(
                          GlossaryEntry(
                            source: selectedText.trim(),
                            target: alt,
                            storyUrl: storyUrl,
                          ),
                        );
                        addedGlossary = true;
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (CjkUtils.isChineseShort(selectedText))
                  FilledButton.tonalIcon(
                    onPressed: () async {
                      final ok = await showGlossaryEditor(
                        ctx,
                        db,
                        initialSource: selectedText,
                        initialTarget: converted,
                        storyChoice: storyUrl,
                        storyTitle: storyTitle,
                      );
                      if (ok) {
                        addedGlossary = true;
                        if (ctx.mounted) Navigator.pop(ctx);
                      }
                    },
                    icon: const Icon(Icons.bookmark_add_outlined),
                    label: const Text('Lưu vào Từ điển tên riêng'),
                  ),
                OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await launchUrl(
                      Uri.parse(
                        'https://translate.google.com/'
                        '?text=${Uri.encodeQueryComponent(selectedText)}&op=translate',
                      ),
                      mode: LaunchMode.externalApplication,
                    );
                  },
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Mở Google Dịch'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return addedGlossary;
}
