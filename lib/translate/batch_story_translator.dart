import 'dart:async';

import '../adapters/adapter_repository.dart';
import '../core/models.dart';
import '../data/app_db.dart';
import '../fetcher/web_fetcher.dart';
import 'ai_translator.dart';
import 'cjk_utils.dart';
import 'translation_service.dart';

class BatchTranslateCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class BatchTranslateProgress {
  final int done;
  final int total;
  final int translated;
  final int skipped;
  final int failed;
  final String currentTitle;

  const BatchTranslateProgress({
    required this.done,
    required this.total,
    required this.translated,
    required this.skipped,
    required this.failed,
    required this.currentTitle,
  });
}

/// Dịch hàng loạt N chương kế tiếp hoặc toàn bộ truyện đang đọc vào cache
/// (`chapter_translations`), hỗ trợ cả AI Offline (Moxhi/Hachimi) và AI Cloud.
class BatchStoryTranslator {
  final AppDb db;
  final WebFetcher fetcher;
  final AdapterRepository adapters;
  final TranslationService translator;
  final Duration webGap;

  const BatchStoryTranslator({
    required this.db,
    required this.fetcher,
    required this.adapters,
    required this.translator,
    this.webGap = const Duration(seconds: 2),
  });

  Future<BatchTranslateProgress> translateStory({
    required String storyUrl,
    required String? currentChapterUrl,
    int? maxChapters,
    bool force = false,
    BatchTranslateCancelToken? cancelToken,
    void Function(BatchTranslateProgress p)? onProgress,
  }) async {
    final toc = await db.getToc(storyUrl);
    final urls = _selectUrls(
      toc: toc,
      currentChapterUrl: currentChapterUrl,
      maxChapters: maxChapters,
    );

    if (urls.isNotEmpty) {
      final total = maxChapters != null && toc.isEmpty
          ? maxChapters
          : urls.length;
      return _runUrlList(
        urls: urls,
        knownTotal: total,
        walkNextWhenSingle: toc.isEmpty,
        maxChapters: maxChapters,
        storyUrl: storyUrl,
        force: force,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    }

    return const BatchTranslateProgress(
      done: 0,
      total: 0,
      translated: 0,
      skipped: 0,
      failed: 0,
      currentTitle: '',
    );
  }

  List<String> _selectUrls({
    required List<ChapterRef> toc,
    required String? currentChapterUrl,
    required int? maxChapters,
  }) {
    if (toc.isEmpty) {
      return currentChapterUrl == null ? const [] : [currentChapterUrl];
    }
    if (maxChapters == null) {
      return [for (final c in toc) c.url];
    }
    var startIdx = 0;
    if (currentChapterUrl != null) {
      final normCur = normalizeChapterUrl(currentChapterUrl);
      final found = toc.indexWhere(
        (c) => normalizeChapterUrl(c.url) == normCur,
      );
      if (found >= 0) startIdx = found;
    }
    final endIdx = (startIdx + maxChapters).clamp(startIdx, toc.length);
    return [for (var i = startIdx; i < endIdx; i++) toc[i].url];
  }

  Future<BatchTranslateProgress> _runUrlList({
    required List<String> urls,
    required int knownTotal,
    required bool walkNextWhenSingle,
    required int? maxChapters,
    required String storyUrl,
    required bool force,
    required BatchTranslateCancelToken? cancelToken,
    required void Function(BatchTranslateProgress p)? onProgress,
  }) async {
    var done = 0;
    var translated = 0;
    var skipped = 0;
    var failed = 0;
    var fetchedWeb = 0;
    var lastTitle = '';

    final queue = List<String>.from(urls);
    final visited = <String>{};

    for (var i = 0; i < queue.length; i++) {
      if (cancelToken?.isCancelled == true) break;
      if (maxChapters != null && walkNextWhenSingle && done >= maxChapters) {
        break;
      }

      final url = queue[i];
      final norm = normalizeChapterUrl(url);
      if (!visited.add(norm)) continue;

      ChapterContent? ch = await db.getCachedChapter(url);
      if (cancelToken?.isCancelled == true) break;

      if (ch == null && !url.startsWith('book:')) {
        final adapter = adapters.forUrl(url);
        if (adapter != null) {
          if (fetchedWeb > 0 && webGap > Duration.zero) {
            await _pause(webGap, cancelToken);
            if (cancelToken?.isCancelled == true) break;
          }
          try {
            final fetched = await fetcher.fetchChapter(url, adapter);
            ch = await db.fillNav(fetched);
            await db.cacheChapter(ch);
            fetchedWeb++;
          } catch (_) {
            failed++;
            done++;
            onProgress?.call(
              BatchTranslateProgress(
                done: done,
                total: knownTotal < done ? done : knownTotal,
                translated: translated,
                skipped: skipped,
                failed: failed,
                currentTitle: url,
              ),
            );
            continue;
          }
        }
      }

      if (ch == null) {
        failed++;
        done++;
        onProgress?.call(
          BatchTranslateProgress(
            done: done,
            total: knownTotal < done ? done : knownTotal,
            translated: translated,
            skipped: skipped,
            failed: failed,
            currentTitle: url,
          ),
        );
        continue;
      }

      lastTitle = ch.title;
      if (walkNextWhenSingle &&
          ch.nextUrl != null &&
          (maxChapters == null || queue.length < maxChapters)) {
        queue.add(ch.nextUrl!);
      }

      if (!CjkUtils.isChineseChapter(ch)) {
        skipped++;
        done++;
        onProgress?.call(
          BatchTranslateProgress(
            done: done,
            total: walkNextWhenSingle ? knownTotal : urls.length,
            translated: translated,
            skipped: skipped,
            failed: failed,
            currentTitle: ch.title,
          ),
        );
        continue;
      }

      final resolved = await translator.resolveMode(ch, storyUrl: storyUrl);
      var target = await translator.resolvePreferredTarget(
        resolved.mode,
        resolved.settings,
      );
      if (target == null) {
        if (resolved.settings.aiConfig.hasKey) {
          target = (
            engine: 'ai',
            model: resolved.settings.aiConfig.model,
            pack: null,
          );
        } else {
          final pack = await translator.resolveInstalledLocalPack(
            resolved.settings,
          );
          if (pack != null) {
            target = (engine: 'local_mt', model: pack.id, pack: pack);
          }
        }
      }
      if (target == null) {
        throw const TranslationException(
          'Chưa nhập API Key AI Cloud hoặc tải gói AI Offline (Moxhi/Hachimi).',
        );
      }

      if (!force) {
        final cached = await db.getCachedTranslation(
          ch.url,
          engine: target.engine,
        );
        if (cached != null &&
            (target.engine != 'local_mt' || cached.model == target.model)) {
          skipped++;
          done++;
          onProgress?.call(
            BatchTranslateProgress(
              done: done,
              total: walkNextWhenSingle
                  ? (maxChapters ?? queue.length)
                  : urls.length,
              translated: translated,
              skipped: skipped,
              failed: failed,
              currentTitle: ch.title,
            ),
          );
          continue;
        }
      }

      try {
        await translator.translateWithPreferredAi(
          ch,
          storyUrl: storyUrl,
          force: force,
        );
        translated++;
      } on TranslationException {
        rethrow;
      } catch (_) {
        failed++;
      }
      done++;
      onProgress?.call(
        BatchTranslateProgress(
          done: done,
          total: walkNextWhenSingle
              ? (maxChapters ?? queue.length)
              : urls.length,
          translated: translated,
          skipped: skipped,
          failed: failed,
          currentTitle: ch.title,
        ),
      );
      if (cancelToken?.isCancelled == true) break;
    }

    return BatchTranslateProgress(
      done: done,
      total: done > knownTotal
          ? done
          : (walkNextWhenSingle ? done : urls.length),
      translated: translated,
      skipped: skipped,
      failed: failed,
      currentTitle: lastTitle,
    );
  }

  Future<void> _pause(Duration gap, BatchTranslateCancelToken? cancel) async {
    const step = Duration(milliseconds: 200);
    var left = gap;
    while (left > Duration.zero) {
      if (cancel?.isCancelled == true) return;
      final slice = left < step ? left : step;
      await Future<void>.delayed(slice);
      left -= slice;
    }
  }
}
