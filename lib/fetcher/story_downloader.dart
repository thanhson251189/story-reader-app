import 'dart:async';

import 'package:flutter/foundation.dart';

import '../adapters/adapter_repository.dart';
import '../core/errors.dart';
import '../core/models.dart';
import '../data/app_db.dart';
import '../translate/translation_service.dart';
import 'web_fetcher.dart';

/// Trạng thái một lượt tải cả truyện. `message` khác null nghĩa là lượt đã
/// kết thúc (xong/huỷ/lỗi) — UI hiện dòng kết quả rồi cho ẩn đi.
class StoryDownloadState {
  final String storyUrl;
  final String title;
  final int done;
  final int total;
  final String? message;

  const StoryDownloadState({
    required this.storyUrl,
    required this.title,
    required this.done,
    required this.total,
    this.message,
  });

  bool get running => message == null;

  StoryDownloadState copyWith({int? done, String? message}) =>
      StoryDownloadState(
        storyUrl: storyUrl,
        title: title,
        done: done ?? this.done,
        total: total,
        message: message,
      );
}

/// Tải lần lượt các chương còn lại của một truyện vào cache và ghim lại.
/// Chạy một lượt tại một thời điểm (trang truyện chặn khi tải dồn), có mốc
/// resume theo truyện, và luôn nghỉ giữa các lần tải thật.
class StoryDownloader {
  static final ValueNotifier<StoryDownloadState?> state = ValueNotifier(null);
  static bool _cancel = false;
  static bool _starting = false;

  static bool get running => _starting || state.value?.running == true;

  static void cancel() => _cancel = true;

  static void dismiss() => state.value = null;

  static String resumeKey(String storyUrl) => 'storyDlResume:$storyUrl';

  @visibleForTesting
  static Duration defaultGap = const Duration(seconds: 5);

  /// Trả false khi đang tải truyện khác hoặc chưa có mục lục để tải.
  /// [maxCount] != null: chỉ tải N chương tính từ [fromChapterUrl] (hoặc từ đầu
  /// mục lục nếu chưa biết chương hiện tại) thay vì tải cả truyện; vẫn chạy nền
  /// không chết khi người dùng rời màn Mục lục.
  static Future<bool> start({
    required AppDb db,
    required WebFetcher fetcher,
    required AdapterRepository adapters,
    required String storyUrl,
    String? fromChapterUrl,
    int? maxCount,
    Duration? gap,
    VoidCallback? onStarted,
    TranslationService? translator,
    bool translateWithAi = false,
  }) async {
    if (running) return false;
    _starting = true;
    late final List<ChapterRef> toc;
    late final String title;
    late final int startIdx;
    late final int endIdx;
    late final int totalCount;
    late final bool isPartial;
    try {
      toc = await db.getToc(storyUrl);
      if (toc.isEmpty) {
        state.value = StoryDownloadState(
          storyUrl: storyUrl,
          title: '',
          done: 0,
          total: 0,
          message: 'Chưa có mục lục. Mở mục lục một lần rồi tải lại.',
        );
        return false;
      }
      var foundTitle = '';
      try {
        final lib = await db.getLibrary();
        for (final row in lib) {
          if (sameChapterUrl(row['story_url'] as String?, storyUrl)) {
            foundTitle = (row['title'] as String? ?? '').trim();
            break;
          }
        }
      } catch (_) {}
      title = foundTitle;

      isPartial = maxCount != null && maxCount > 0;
      var sIdx = 0;
      if (isPartial) {
        if (fromChapterUrl != null) {
          final cur = normalizeChapterUrl(fromChapterUrl);
          final found = toc.indexWhere(
            (c) => normalizeChapterUrl(c.url) == cur,
          );
          if (found >= 0) sIdx = found;
        }
      } else {
        final resume =
            int.tryParse(await db.getSetting(resumeKey(storyUrl)) ?? '') ?? 0;
        sIdx = (resume >= 0 && resume < toc.length) ? resume : 0;
      }
      startIdx = sIdx;
      endIdx = isPartial
          ? (startIdx + maxCount).clamp(0, toc.length)
          : toc.length;
      totalCount = isPartial ? (endIdx - startIdx) : toc.length;

      _cancel = false;
      state.value = StoryDownloadState(
        storyUrl: storyUrl,
        title: title,
        done: isPartial ? 0 : startIdx,
        total: totalCount,
      );
    } finally {
      _starting = false;
    }
    onStarted?.call();

    var i = startIdx;
    var covered = 0;
    var fetched = 0;
    var already = 0;
    var fail = 0;
    var streak = 0;
    var challenges = 0;
    var pace = gap ?? defaultGap;
    var aiFail = 0;
    String? lastErr;
    String? lastAiErr;

    while (i < endIdx && !_cancel) {
      final url = toc[i].url;
      try {
        var cached = await db.getCachedChapter(url);
        if (cached == null) {
          final adapter = adapters.forUrl(url);
          if (adapter == null) {
            lastErr = 'chưa cài nguồn cho trang này';
            break;
          }
          if (fetched > 0 && !await _pause(pace)) break;
          final c = await fetcher.fetchChapter(url, adapter);
          cached = await db.fillNav(c);
          await db.cacheChapter(cached);
          fetched++;
        } else {
          already++;
        }
        await db.pinChapter(url);
        if (translateWithAi && translator != null) {
          final aiErr = await translator.prefetchAiIfNeeded(
            cached,
            storyUrl: storyUrl,
            ignoreAheadLimit: true,
          );
          if (aiErr != null) {
            aiFail++;
            lastAiErr = aiErr;
          }
          if (!_cancel) await _pause(const Duration(milliseconds: 600));
        }
        streak = 0;
        i++;
        covered++;
        if (!isPartial) {
          await db.setSetting(resumeKey(storyUrl), '$i');
        }
        state.value = state.value?.copyWith(done: isPartial ? covered : i);
      } on ChallengeException {
        challenges++;
        lastErr = 'trang chặn truy cập tự động';
        if (challenges >= 8) break;
        pace = Duration(seconds: (pace.inSeconds + 2).clamp(5, 15).toInt());
        if (!await _pause(const Duration(seconds: 60))) break;
      } catch (e) {
        fail++;
        lastErr = friendlyError(e);
        if (++streak >= 3) break;
        i++;
        covered++;
        if (!isPartial) {
          await db.setSetting(resumeKey(storyUrl), '$i');
        }
        if (!await _pause(pace)) break;
      }
    }

    final stop = _cancel;
    _cancel = false;
    final done = state.value?.done ?? (isPartial ? covered : i);
    final aiWarn = aiFail > 0
        ? ' ($aiFail chương chưa dịch AI được: ${lastAiErr ?? 'lỗi kết nối'})'
        : '';
    final String msg;
    if (isPartial) {
      final err = fail > 0 ? ', $fail lỗi: ${lastErr ?? ''}' : '';
      if (stop) {
        msg = fetched > 0
            ? 'Đã huỷ, tải được $fetched chương$err$aiWarn'
            : 'Đã huỷ$err$aiWarn';
      } else if (fetched == 0 && already > 0 && fail == 0) {
        msg = 'Đã có đủ $already chương trong máy$aiWarn';
      } else if (already > 0 && fetched > 0) {
        msg = 'Đã xong $covered chương, tải mới $fetched$err$aiWarn';
      } else {
        msg = 'Đã tải $fetched chương$err$aiWarn';
      }
    } else if (stop) {
      msg = 'Đã dừng ở chương $done/${toc.length}$aiWarn';
    } else if (i >= toc.length) {
      await db.setSetting(resumeKey(storyUrl), '');
      msg = fail > 0
          ? 'Đã tải $done/${toc.length} chương, $fail lỗi: ${lastErr ?? ''}$aiWarn'
          : 'Đã tải xong $done/${toc.length} chương$aiWarn';
    } else {
      msg = done > 0
          ? 'Tạm dừng ở $done/${toc.length}: ${lastErr ?? 'lỗi mạng'}$aiWarn'
          : 'Không tải được: ${lastErr ?? 'lỗi mạng'}$aiWarn';
    }
    state.value = state.value?.copyWith(message: msg);
    return true;
  }

  static Future<bool> _pause(Duration gap) async {
    const step = Duration(milliseconds: 250);
    var left = gap;
    while (left > Duration.zero) {
      if (_cancel) return false;
      final slice = left < step ? left : step;
      await Future<void>.delayed(slice);
      left -= slice;
    }
    return !_cancel;
  }
}
