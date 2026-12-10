import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/tts/tts_player.dart';

/// Thanh điều hướng trên cùng của màn đọc.
/// Tách riêng khỏi `_ReaderScreenState` để khi ẩn/hiện hoặc cập nhật trạng thái
/// dịch AI không phải rebuild toàn bộ danh sách đoạn văn của chương.
class ReaderTopBar extends StatelessWidget {
  final ValueNotifier<bool> chromeVisible;
  final ChapterContent? content;
  final String? error;
  final bool loading;
  final String? chapterLine;
  final String chapterName;
  final bool isChineseSource;
  final String translateEngine;
  final bool aiTranslating;
  final bool inLibrary;
  final bool addingToLib;
  final bool hasSleepTimer;
  final Color bg;
  final Color fg;
  final SystemUiOverlayStyle overlayStyle;
  final VoidCallback onOpenTranslateSheet;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenToc;
  final VoidCallback onAddToLibrary;
  final VoidCallback onOpenBookmarks;
  final VoidCallback onSleepTimerMenu;
  final VoidCallback onOpenAudioSettings;
  final VoidCallback onOpenSourceSwitch;

  const ReaderTopBar({
    super.key,
    required this.chromeVisible,
    required this.content,
    required this.error,
    required this.loading,
    required this.chapterLine,
    required this.chapterName,
    required this.isChineseSource,
    required this.translateEngine,
    required this.aiTranslating,
    required this.inLibrary,
    required this.addingToLib,
    required this.hasSleepTimer,
    required this.bg,
    required this.fg,
    required this.overlayStyle,
    required this.onOpenTranslateSheet,
    required this.onOpenSearch,
    required this.onOpenSettings,
    required this.onOpenToc,
    required this.onAddToLibrary,
    required this.onOpenBookmarks,
    required this.onSleepTimerMenu,
    required this.onOpenAudioSettings,
    required this.onOpenSourceSwitch,
  });

  @override
  Widget build(BuildContext context) {
    final c = content;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: RepaintBoundary(
        child: ValueListenableBuilder<bool>(
          valueListenable: chromeVisible,
          builder: (context, visible, child) => IgnorePointer(
            ignoring: !visible,
            child: AnimatedSlide(
              offset: visible ? Offset.zero : const Offset(0, -1),
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: Material(
                  color: bg,
                  elevation: visible ? 2 : 0,
                  shadowColor: Colors.black26,
                  child: child,
                ),
              ),
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: fg.withValues(alpha: 0.08)),
              ),
            ),
            child: AppBar(
              primary: true,
              backgroundColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              foregroundColor: fg,
              titleSpacing: 0,
              systemOverlayStyle: overlayStyle,
              title: c == null
                  ? Text(error != null ? 'Không mở được chương' : 'Đang tải...')
                  : MediaQuery.withClampedTextScaling(
                      maxScaleFactor: 1.6,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (chapterLine != null)
                            Text(
                              chapterLine!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          Text(
                            chapterName.isEmpty ? c.title : chapterName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
              actions: [
                if (c != null && (isChineseSource || translateEngine != 'none'))
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 40,
                    ),
                    icon: aiTranslating
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.translate),
                    onPressed: loading ? null : onOpenTranslateSheet,
                    tooltip: 'Dịch truyện',
                  ),
                if (c != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 40,
                    ),
                    icon: const Icon(Icons.search),
                    onPressed: loading ? null : onOpenSearch,
                    tooltip: 'Tìm trong chương',
                  ),
                if (c != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 40,
                    ),
                    icon: const Icon(Icons.text_fields),
                    onPressed: onOpenSettings,
                    tooltip: 'Cỡ chữ & giao diện',
                  ),
                if (c != null)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 40,
                    ),
                    icon: const Icon(Icons.list),
                    onPressed: onOpenToc,
                    tooltip: 'Mục lục',
                  ),
                if (c != null && !c.url.startsWith('book:'))
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 40,
                    ),
                    icon: addingToLib
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            inLibrary
                                ? Icons.library_add_check
                                : Icons.library_add_outlined,
                          ),
                    onPressed: addingToLib ? null : onAddToLibrary,
                    tooltip: inLibrary
                        ? 'Đã trong thư viện'
                        : 'Thêm vào thư viện',
                  ),
                PopupMenuButton<String>(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  tooltip: hasSleepTimer ? 'Hẹn giờ đang chạy' : 'Tuỳ chọn',
                  icon: Icon(hasSleepTimer ? Icons.timer : Icons.more_vert),
                  onSelected: (v) {
                    if (v == 'translate') onOpenTranslateSheet();
                    if (v == 'marks') onOpenBookmarks();
                    if (v == 'timer') onSleepTimerMenu();
                    if (v == 'audio') onOpenAudioSettings();
                    if (v == 'settings') onOpenSettings();
                    if (v == 'switch') onOpenSourceSwitch();
                  },
                  itemBuilder: (_) => [
                    if (c != null)
                      const PopupMenuItem(
                        value: 'translate',
                        child: Text('Dịch truyện (Trung → Việt)'),
                      ),
                    if (c != null)
                      const PopupMenuItem(
                        value: 'marks',
                        child: Text('Đoạn đã đánh dấu'),
                      ),
                    if (c != null && !c.url.startsWith('book:'))
                      const PopupMenuItem(
                        value: 'switch',
                        child: Text('Tìm truyện ở nguồn khác'),
                      ),
                    PopupMenuItem(
                      value: 'timer',
                      child: Text(
                        hasSleepTimer
                            ? 'Hẹn giờ tắt (đang chạy)'
                            : 'Hẹn giờ tắt',
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'audio',
                      child: Text('Cài đặt giọng đọc'),
                    ),
                    const PopupMenuItem(
                      value: 'settings',
                      child: Text('Cài đặt đọc'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Thanh điều khiển nghe & chuyển chương dưới cùng của màn đọc.
class ReaderBottomBar extends StatelessWidget {
  final ValueNotifier<bool> chromeVisible;
  final TtsPlayer player;
  final ChapterContent content;
  final bool loading;
  final bool skipEnabled;
  final Color bg;
  final Color fg;
  final ValueChanged<String> onLoadChapter;
  final VoidCallback onTogglePlay;
  final VoidCallback onOpenAudioSettings;

  const ReaderBottomBar({
    super.key,
    required this.chromeVisible,
    required this.player,
    required this.content,
    required this.loading,
    required this.skipEnabled,
    required this.bg,
    required this.fg,
    required this.onLoadChapter,
    required this.onTogglePlay,
    required this.onOpenAudioSettings,
  });

  @override
  Widget build(BuildContext context) {
    final c = content;
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: Listenable.merge([chromeVisible, player]),
          builder: (context, _) {
            final isPlayingThis =
                player.playing && player.chapter?.url == c.url;
            final showBottom = chromeVisible.value || isPlayingThis;
            return IgnorePointer(
              ignoring: !showBottom,
              child: AnimatedSlide(
                offset: showBottom ? Offset.zero : const Offset(0, 1),
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: showBottom ? 1 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Material(
                    color: bg.withValues(alpha: 0.96),
                    elevation: showBottom ? 4 : 0,
                    shadowColor: Colors.black26,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(
                          top: BorderSide(color: fg.withValues(alpha: 0.08)),
                        ),
                      ),
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.chevron_left),
                                color: fg,
                                iconSize: 28,
                                onPressed: c.prevUrl == null || loading
                                    ? null
                                    : () => onLoadChapter(c.prevUrl!),
                                tooltip: 'Chương trước',
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.fast_rewind),
                                color: skipEnabled
                                    ? fg
                                    : fg.withValues(alpha: 0.35),
                                iconSize: 24,
                                onPressed: loading
                                    ? null
                                    : () {
                                        if (skipEnabled) {
                                          player.skipPrev();
                                        } else {
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Bấm nút Nghe ở giữa trước để dùng tua câu.',
                                              ),
                                              duration: Duration(seconds: 2),
                                            ),
                                          );
                                        }
                                      },
                                tooltip: 'Câu trước',
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  transitionBuilder: (child, anim) =>
                                      ScaleTransition(
                                        scale: anim,
                                        child: FadeTransition(
                                          opacity: anim,
                                          child: child,
                                        ),
                                      ),
                                  child:
                                      (isPlayingThis && player.synthesizing) ||
                                          (player.loading &&
                                              player.chapter?.url == c.url)
                                      ? SizedBox(
                                          key: const ValueKey(
                                            'reader-tts-loading',
                                          ),
                                          width: 30,
                                          height: 30,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.5,
                                            color: fg,
                                          ),
                                        )
                                      : Icon(
                                          isPlayingThis
                                              ? Icons.pause_circle
                                              : Icons.play_circle,
                                          key: ValueKey(
                                            isPlayingThis
                                                ? 'reader-tts-pause'
                                                : 'reader-tts-play',
                                          ),
                                        ),
                                ),
                                color: fg,
                                iconSize: 38,
                                onPressed: loading ? null : onTogglePlay,
                                tooltip: isPlayingThis
                                    ? (player.synthesizing
                                          ? 'Đang tạo giọng đọc… (bấm để dừng)'
                                          : 'Tạm dừng đọc')
                                    : 'Nghe đọc',
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.fast_forward),
                                color: skipEnabled
                                    ? fg
                                    : fg.withValues(alpha: 0.35),
                                iconSize: 24,
                                onPressed: loading
                                    ? null
                                    : () {
                                        if (skipEnabled) {
                                          player.skipNext();
                                        } else {
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            const SnackBar(
                                              content: Text(
                                                'Bấm nút Nghe ở giữa trước để dùng tua câu.',
                                              ),
                                              duration: Duration(seconds: 2),
                                            ),
                                          );
                                        }
                                      },
                                tooltip: 'Câu sau',
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.chevron_right),
                                color: fg,
                                iconSize: 28,
                                onPressed: c.nextUrl == null || loading
                                    ? null
                                    : () => onLoadChapter(c.nextUrl!),
                                tooltip: 'Chương sau',
                              ),
                              IconButton(
                                key: const ValueKey('reader-audio-settings'),
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.tune),
                                color: fg,
                                iconSize: 22,
                                onPressed: onOpenAudioSettings,
                                tooltip: 'Cài đặt nghe & giọng đọc',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
