import 'dart:async';

import 'package:flutter/foundation.dart';

import '../adapters/adapter_repository.dart';
import '../core/models.dart';
import '../data/app_db.dart';
import '../translate/translation_service.dart';
import 'web_fetcher.dart';

/// Tải trước các chương kế tiếp vào cache, dùng chung cho màn đọc và TTS.
/// Tải tuần tự và nghỉ giữa các lần để mạng yếu vẫn theo kịp và nguồn
/// không chặn vì dồn request; chuỗi cũ tự huỷ khi có lệnh prefetch mới.
class ChapterPrefetcher {
  final AppDb db;
  final WebFetcher fetcher;
  final AdapterRepository adapters;
  final TranslationService? translator;

  static const defaultCount = 3;
  static const maxCount = 5;

  final Duration gap;
  int _gen = 0;

  ChapterPrefetcher({
    required this.db,
    required this.fetcher,
    required this.adapters,
    this.gap = const Duration(seconds: 5),
    this.translator,
  });

  Future<void> prefetch(String? startUrl) async {
    final gen = ++_gen;
    final raw = int.tryParse(await db.getSetting('prefetchCount') ?? '');
    final count = (raw ?? defaultCount).clamp(1, maxCount);
    final rawAhead = translator == null
        ? 0
        : int.tryParse(
            await db.getSetting(TranslationService.keyTranslateAheadCount) ??
                '',
          );
    final translateCount = translator == null
        ? 0
        : (rawAhead ?? TranslationService.defaultTranslateAhead).clamp(
            0,
            TranslationService.maxTranslateAhead,
          );
    final totalSteps = count > translateCount ? count : translateCount;
    var url = startUrl;
    var fetched = 0;
    for (var i = 0; i < totalSteps && url != null && gen == _gen; i++) {
      try {
        final cached = await db.getCachedChapter(url);
        if (gen != _gen) return;
        if (cached != null) {
          if (i < translateCount) {
            await translator?.prefetchAiIfNeeded(
              cached,
              storyUrl: storyUrlFromChapter(cached.url),
            );
          }
          if (gen != _gen) return;
          url = cached.nextUrl;
          continue;
        }
        if (url.startsWith('book:')) return;
        final adapter = adapters.forUrl(url);
        if (adapter == null) return;
        if (fetched > 0) {
          await Future<void>.delayed(gap);
          if (gen != _gen) return;
        }
        final c = await fetcher.fetchChapter(url, adapter);
        if (gen != _gen) return;
        // Ghi cache kèm chương trước/sau suy từ mục lục: nghe đọc tự sang
        // chương kế phụ thuộc nextUrl trong cache.
        final full = await db.fillNav(c);
        await db.cacheChapter(full);
        debugPrint('Prefetch xong: ${full.title}');
        if (i < translateCount) {
          await translator?.prefetchAiIfNeeded(
            full,
            storyUrl: storyUrlFromChapter(full.url),
          );
        }
        fetched++;
        url = full.nextUrl;
      } catch (e) {
        debugPrint('Prefetch dừng ở $url: $e');
        return;
      }
    }
  }
}
