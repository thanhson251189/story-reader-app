import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../core/providers.dart';
import 'batch_story_translator.dart';
import 'cjk_utils.dart';
import 'glossary.dart';
import 'glossary_screen.dart';
import 'local_mt_models.dart';
import 'translation_settings_screen.dart';
import 'translation_service.dart';
import 'vietphrase_engine.dart';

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
  String? currentChapterUrl,
}) async {
  final svc = ref.read(translationServiceProvider);
  final db = ref.read(appDbProvider);
  await svc.dict.ensureLoaded();
  var override = await svc.getStoryModeOverride(storyUrl);
  final pronounOverride = await svc.getStoryPronounOverride(storyUrl);
  var settings = await svc.loadSettings();
  var installedPack = await svc.resolveInstalledLocalPack(settings);
  var bilingualState = bilingual;
  var translateAhead = settings.translateAheadCount;
  var extracting = false;
  var needsReload = false;

  if (!context.mounted) return null;

  final res = await showModalBottomSheet<ReaderTranslateAction>(
    context: context,
    isScrollControlled: true,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final hasPreferredAi =
            settings.aiConfig.hasKey || installedPack != null;
        final engineLabel = switch (engineUsed) {
          'ai' =>
            'Bản dịch AI trực tuyến${aiModel == null ? '' : ' ($aiModel)'}',
          'local_mt' =>
            'Bản dịch AI trên máy (${LocalMtPack.byIdKey(aiModel).shortName})',
          'convert' => 'Bản dịch nhanh (Từ điển)',
          _ => 'Bản gốc (không dịch)',
        };
        final activeAiSubtitle = settings.aiConfig.hasKey
            ? 'Bằng AI trực tuyến (${settings.aiConfig.model})'
            : (installedPack != null
                  ? 'Bằng AI trên máy (${installedPack!.shortName})'
                  : 'Chưa nhập mã khoá AI hoặc tải gói AI trên máy');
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
                if (engineUsed == 'convert' &&
                    !hasPreferredAi &&
                    !svc.dict.status.hasFullVietPhrase) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 18,
                          color: Theme.of(ctx).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Mẹo: Tải gói AI trên máy (HachimiMT / MoxhiMT) hoặc Từ điển đầy đủ trong Cài đặt dịch để câu văn mượt và sát nghĩa hơn.',
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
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
                const SizedBox(height: 12),
                Text(
                  'Xưng hô Convert (truyện này)',
                  style: Theme.of(ctx).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('Mặc định'),
                      selected: pronounOverride == null,
                      onSelected: (_) async {
                        await svc.setStoryPronounOverride(storyUrl, null);
                        if (ctx.mounted) {
                          Navigator.pop(
                            ctx,
                            ReaderTranslateAction.reloadTranslation,
                          );
                        }
                      },
                    ),
                    ChoiceChip(
                      label: const Text('Cổ trang'),
                      selected: pronounOverride == PronounProfile.classic,
                      onSelected: (_) async {
                        await svc.setStoryPronounOverride(
                          storyUrl,
                          PronounProfile.classic,
                        );
                        if (ctx.mounted) {
                          Navigator.pop(
                            ctx,
                            ReaderTranslateAction.reloadTranslation,
                          );
                        }
                      },
                    ),
                    ChoiceChip(
                      label: const Text('Hiện đại'),
                      selected: pronounOverride == PronounProfile.modern,
                      onSelected: (_) async {
                        await svc.setStoryPronounOverride(
                          storyUrl,
                          PronounProfile.modern,
                        );
                        if (ctx.mounted) {
                          Navigator.pop(
                            ctx,
                            ReaderTranslateAction.reloadTranslation,
                          );
                        }
                      },
                    ),
                    ChoiceChip(
                      label: const Text('Tắt'),
                      selected: pronounOverride == PronounProfile.off,
                      onSelected: (_) async {
                        await svc.setStoryPronounOverride(
                          storyUrl,
                          PronounProfile.off,
                        );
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
                const SizedBox(height: 12),
                Text(
                  'Tự động dịch trước (chương kế tiếp)',
                  style: Theme.of(ctx).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final n in const [0, 1, 3, 5, 10])
                      ChoiceChip(
                        label: Text(n == 0 ? 'Tắt' : '$n ch.'),
                        selected: translateAhead == n,
                        onSelected: (_) async {
                          setSheet(() => translateAhead = n);
                          needsReload = true;
                          await db.setSetting(
                            TranslationService.keyTranslateAheadCount,
                            '$n',
                          );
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
                  title: const Text('Dịch lại chương đang đọc'),
                  subtitle: Text(activeAiSubtitle),
                  onTap: !hasPreferredAi
                      ? null
                      : () => Navigator.pop(
                          ctx,
                          ReaderTranslateAction.retranslateAi,
                        ),
                ),
                if (originalChinese != null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.playlist_play_outlined),
                    title: const Text('Dịch hàng loạt truyện này'),
                    subtitle: Text(
                      hasPreferredAi
                          ? 'Dịch trước 5, 10, 20 chương kế tiếp hoặc toàn bộ truyện'
                          : 'Cần tải gói AI Offline hoặc nhập API Key Cloud',
                    ),
                    onTap: !hasPreferredAi
                        ? null
                        : () async {
                            final ok = await _runBatchTranslateFlow(
                              ctx,
                              ref: ref,
                              storyUrl: storyUrl,
                              currentChapterUrl:
                                  currentChapterUrl ?? originalChinese.url,
                            );
                            if (ok) needsReload = true;
                          },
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
                              if (added > 0) {
                                needsReload = true;
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Đã lưu $added tên riêng vào từ điển',
                                      ),
                                    ),
                                  );
                                }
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
                    needsReload = true;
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
                  title: const Text('Cài đặt dịch'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    needsReload = true;
                    await Navigator.push(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => const TranslationSettingsScreen(),
                      ),
                    );
                    final nextSettings = await svc.loadSettings();
                    final nextPack = await svc.resolveInstalledLocalPack(
                      nextSettings,
                    );
                    if (ctx.mounted) {
                      setSheet(() {
                        settings = nextSettings;
                        installedPack = nextPack;
                        translateAhead = nextSettings.translateAheadCount;
                      });
                    }
                  },
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  return res ?? (needsReload ? ReaderTranslateAction.reloadTranslation : null);
}

Future<bool> _runBatchTranslateFlow(
  BuildContext context, {
  required WidgetRef ref,
  required String storyUrl,
  required String? currentChapterUrl,
}) async {
  final picked = await showDialog<int>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Chọn số chương muốn dịch'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 5),
          child: const Text('5 chương kế tiếp'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 10),
          child: const Text('10 chương kế tiếp'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, 20),
          child: const Text('20 chương kế tiếp'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, -1),
          child: const Text('Toàn bộ truyện đang đọc'),
        ),
      ],
    ),
  );
  if (picked == null || !context.mounted) return false;

  final db = ref.read(appDbProvider);
  final batch = BatchStoryTranslator(
    db: db,
    fetcher: ref.read(webFetcherProvider),
    adapters: ref.read(adapterRepoProvider),
    translator: ref.read(translationServiceProvider),
  );
  final cancel = BatchTranslateCancelToken();
  var progress = const BatchTranslateProgress(
    done: 0,
    total: 0,
    translated: 0,
    skipped: 0,
    failed: 0,
    currentTitle: 'Đang chuẩn bị...',
  );
  var finished = false;
  var cancelling = false;
  String? errorMsg;

  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dlgCtx) {
      var started = false;
      return StatefulBuilder(
        builder: (ctx, setDlg) {
          if (!started) {
            started = true;
            unawaited(() async {
              try {
                final res = await batch.translateStory(
                  storyUrl: storyUrl,
                  currentChapterUrl: currentChapterUrl,
                  maxChapters: picked < 0 ? null : picked,
                  cancelToken: cancel,
                  onProgress: (p) {
                    if (!ctx.mounted) return;
                    setDlg(() => progress = p);
                  },
                );
                if (!ctx.mounted) return;
                setDlg(() {
                  progress = res;
                  finished = true;
                });
              } catch (e) {
                if (!ctx.mounted) return;
                setDlg(() {
                  finished = true;
                  errorMsg = friendlyError(e);
                });
              }
            }());
          }
          final ratio = progress.total > 0
              ? (progress.done / progress.total).clamp(0.0, 1.0)
              : null;
          return AlertDialog(
            title: Text(
              finished
                  ? (cancel.isCancelled
                        ? 'Đã dừng dịch hàng loạt'
                        : 'Hoàn tất dịch hàng loạt')
                  : 'Đang dịch hàng loạt...',
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: finished ? 1.0 : ratio),
                const SizedBox(height: 12),
                Text(
                  progress.total > 0
                      ? 'Tiến độ: ${progress.done}/${progress.total} chương'
                      : 'Đang kiểm tra mục lục...',
                ),
                const SizedBox(height: 4),
                Text(
                  'Đã dịch: ${progress.translated} · Bỏ qua: ${progress.skipped} · Lỗi: ${progress.failed}',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                if (progress.currentTitle.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    progress.currentTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
                if (errorMsg != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Lỗi: $errorMsg',
                    style: TextStyle(
                      color: Theme.of(ctx).colorScheme.error,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              if (!finished)
                TextButton(
                  onPressed: cancelling
                      ? null
                      : () {
                          cancel.cancel();
                          setDlg(() => cancelling = true);
                        },
                  child: Text(cancelling ? 'Đang dừng...' : 'Huỷ'),
                )
              else
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Đóng'),
                ),
            ],
          );
        },
      );
    },
  );
  return progress.translated > 0;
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
  final settings = await svc.loadSettings();
  final pronounProfile = await svc.resolvePronounProfile(storyUrl, settings);
  final converted = svc.converter.convertText(
    selectedText,
    storyNames: storyNames,
    globalNames: globalNames,
    pronounProfile: pronounProfile,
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
