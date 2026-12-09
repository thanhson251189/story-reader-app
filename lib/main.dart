import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'adapters/adapter_repository.dart';
import 'background/new_chapter_worker.dart';
import 'core/providers.dart';
import 'data/app_db.dart';
import 'fetcher/chapter_prefetcher.dart';
import 'fetcher/web_fetcher.dart';
import 'home_screen.dart';
import 'sources/registry.dart';
import 'translate/translation_service.dart';
import 'tts/audio_handler.dart';
import 'tts/tts_player.dart';
import 'update/app_updater.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final repo = AdapterRepository([]);
  final db = AppDb();
  await SourceRegistry.restoreInstalled(db, repo);
  appThemeModeNotifier.value = parseAppThemeMode(
    await db.getSetting('appThemeMode'),
  );
  final fetcher = WebFetcher();
  final translator = TranslationService(db: db);
  final prefetcher = ChapterPrefetcher(
    db: db,
    fetcher: fetcher,
    adapters: repo,
    translator: translator,
  );
  final player = TtsPlayer(
    db: db,
    fetcher: fetcher,
    adapters: repo,
    prefetcher: prefetcher,
    translator: translator,
  );
  // Quyền thông báo xin lúc bấm Nghe lần đầu, không xin khi vừa mở app —
  // người dùng chưa biết quyền này để làm gì.
  await AudioService.init(
    builder: () => TtsAudioHandler(player),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.storyreader.story_reader.audio',
      androidNotificationChannelName: 'Đọc truyện',
      androidNotificationOngoing: false,
      androidStopForegroundOnPause: true,
      androidNotificationIcon: 'drawable/ic_notification',
    ),
  );
  runApp(
    ProviderScope(
      overrides: [
        adapterRepoProvider.overrideWithValue(repo),
        appDbProvider.overrideWithValue(db),
        webFetcherProvider.overrideWithValue(fetcher),
        chapterPrefetcherProvider.overrideWithValue(prefetcher),
        ttsPlayerProvider.overrideWithValue(player),
        translationServiceProvider.overrideWithValue(translator),
      ],
      child: const StoryReaderApp(),
    ),
  );
  // Xoá file APK cài đặt còn sót từ lần cập nhật trước (khoảng 60MB): cài
  // xong bản mới là file hết tác dụng, lần tải kế luôn ghi đè file mới.
  unawaited(AppUpdater.cleanupLeftoverApk());
  // Đăng ký lại lượt kiểm chương mới nền nếu người dùng đã bật. Chạy sau khi
  // UI hiện lên để không làm chậm lần mở app.
  unawaited(NewChapterScheduler.sync(db).catchError((_) {}));
  // Khởi tạo giọng nói SAU khi app đã hiện lên: engine TTS của một số máy có
  // thể đứng im không hồi đáp — chờ nó trước runApp là màn hình đen mãi.
  // Lỗi bỏ qua: phần đọc vẫn dùng được, phần nghe dùng cấu hình mặc định
  // rồi tự nạp cài đặt đã lưu khi engine trả lời.
  unawaited(
    player.init().catchError((Object e) {
      debugPrint('TTS init lỗi: $e');
    }),
  );
}

class StoryReaderApp extends StatelessWidget {
  const StoryReaderApp({super.key});

  @override
  Widget build(BuildContext context) {
    const pageTransitions = PageTransitionsTheme(
      builders: {
        TargetPlatform.android: _SmoothPageTransitionsBuilder(),
        TargetPlatform.windows: _SmoothPageTransitionsBuilder(),
      },
    );
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appThemeModeNotifier,
      builder: (context, mode, _) => MaterialApp(
        title: 'Story Reader',
        debugShowCheckedModeBanner: false,
        // Giao diện toàn app đi theo cài đặt chung (Hệ thống/Sáng/Tối); màn đọc
        // vẫn tự quản 3 lựa chọn riêng (sáng/tối/vàng) nên không bị ảnh hưởng.
        theme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: Colors.brown,
          brightness: Brightness.light,
          pageTransitionsTheme: pageTransitions,
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: Colors.brown,
          brightness: Brightness.dark,
          pageTransitionsTheme: pageTransitions,
        ),
        themeMode: mode,
        navigatorObservers: [routeObserver],
        home: const HomeScreen(),
      ),
    );
  }
}

class _SmoothPageTransitionsBuilder extends PageTransitionsBuilder {
  const _SmoothPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final slide = Tween<Offset>(begin: const Offset(0.08, 0), end: Offset.zero)
        .animate(
          CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );
    final fade = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    return FadeTransition(
      opacity: fade,
      child: SlideTransition(position: slide, child: child),
    );
  }
}
