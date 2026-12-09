import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../adapters/adapter_repository.dart';
import '../data/app_db.dart';
import '../fetcher/chapter_prefetcher.dart';
import '../fetcher/web_fetcher.dart';
import '../translate/translation_service.dart';
import '../tts/tts_player.dart';

final adapterRepoProvider = Provider<AdapterRepository>(
  (ref) => throw UnimplementedError(),
);
final appDbProvider = Provider<AppDb>((ref) => throw UnimplementedError());
final webFetcherProvider = Provider<WebFetcher>(
  (ref) => throw UnimplementedError(),
);
final chapterPrefetcherProvider = Provider<ChapterPrefetcher>(
  (ref) => throw UnimplementedError(),
);
final ttsPlayerProvider = Provider<TtsPlayer>(
  (ref) => throw UnimplementedError(),
);
final translationServiceProvider = Provider<TranslationService>(
  (ref) => TranslationService(db: ref.watch(appDbProvider)),
);

/// Chế độ giao diện toàn app: 'system' (mặc định), 'light', 'dark'.
final appThemeModeNotifier = ValueNotifier<ThemeMode>(ThemeMode.system);

ThemeMode parseAppThemeMode(String? raw) => switch (raw) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

String appThemeModeKey(ThemeMode mode) => switch (mode) {
  ThemeMode.light => 'light',
  ThemeMode.dark => 'dark',
  ThemeMode.system => 'system',
};

/// Nhảy thẳng sang tab Khám phá ở đúng [domain] (từ màn Nguồn truyện mở ở
/// Cài đặt / Thư viện / Tìm kiếm). HomeScreen nghe và tiêu thụ giá trị này.
final jumpToDiscoverDomain = ValueNotifier<String?>(null);

final routeObserver = RouteObserver<ModalRoute<void>>();
