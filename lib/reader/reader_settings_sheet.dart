import 'package:flutter/material.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/reader/reader_fonts.dart';
import 'package:story_reader/tts/tts_player.dart';

/// Bảng cài đặt cỡ chữ, phông, giãn dòng, nền đọc, tải trước và phím âm lượng.
Future<void> showReaderSettingsSheet({
  required BuildContext context,
  required AppDb db,
  required String initialFontId,
  required double initialFontSize,
  required double initialLineHeight,
  required String initialTheme,
  required int initialPrefetchCount,
  required bool initialVolPage,
  required ValueChanged<String> onFontChanged,
  required ValueChanged<double> onFontSizeChanged,
  required ValueChanged<double> onLineHeightChanged,
  required ValueChanged<String> onThemeChanged,
  required ValueChanged<int> onPrefetchChanged,
  required ValueChanged<bool> onVolPageChanged,
}) {
  var fontId = initialFontId;
  var fontSize = initialFontSize;
  var lineHeight = initialLineHeight;
  var theme = initialTheme;
  var prefetchCount = initialPrefetchCount;
  var volPage = initialVolPage;

  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final titleStyle = Theme.of(ctx).textTheme.titleMedium;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              20 + MediaQuery.of(ctx).padding.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ReaderFontPicker(
                  fontId: fontId,
                  onSelected: (font) {
                    setSheet(() => fontId = font.id);
                    onFontChanged(font.id);
                    db.setSetting(ReaderFonts.settingKey, font.id);
                  },
                ),
                const SizedBox(height: 16),
                Text('Cỡ chữ: ${fontSize.round()}', style: titleStyle),
                Slider(
                  value: fontSize,
                  min: 14,
                  max: 32,
                  divisions: 18,
                  label: '${fontSize.round()}',
                  onChanged: (v) {
                    setSheet(() => fontSize = v);
                    onFontSizeChanged(v);
                    db.setSetting('fontSize', v.toString());
                  },
                ),
                Text(
                  'Giãn dòng: ${lineHeight.toStringAsFixed(1)}',
                  style: titleStyle,
                ),
                Slider(
                  value: lineHeight,
                  min: 1.2,
                  max: 2.4,
                  divisions: 12,
                  label: lineHeight.toStringAsFixed(1),
                  onChanged: (v) {
                    setSheet(() => lineHeight = v);
                    onLineHeightChanged(v);
                    db.setSetting('lineHeight', v.toString());
                  },
                ),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'light',
                      label: Text('Sáng'),
                      icon: Icon(Icons.light_mode),
                    ),
                    ButtonSegment(
                      value: 'dark',
                      label: Text('Tối'),
                      icon: Icon(Icons.dark_mode),
                    ),
                    ButtonSegment(
                      value: 'sepia',
                      label: Text('Vàng'),
                      icon: Icon(Icons.menu_book),
                    ),
                  ],
                  selected: {theme},
                  onSelectionChanged: (s) {
                    setSheet(() => theme = s.first);
                    onThemeChanged(s.first);
                    db.setSetting('readerTheme', s.first);
                  },
                ),
                const SizedBox(height: 16),
                Text('Tải trước: $prefetchCount chương', style: titleStyle),
                Slider(
                  value: prefetchCount.toDouble(),
                  min: 1,
                  max: 5,
                  divisions: 4,
                  label: '$prefetchCount',
                  onChanged: (v) {
                    final next = v.round();
                    setSheet(() => prefetchCount = next);
                    onPrefetchChanged(next);
                    db.setSetting('prefetchCount', '$next');
                  },
                ),
                Text(
                  'Tải nền chương kế để đọc liền mạch. Nghỉ 5s giữa các lần tải để tránh bị chặn.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.swap_vert),
                  title: const Text('Phím âm lượng lật trang'),
                  subtitle: const Text(
                    'Đang nghe đọc thì phím âm lượng chỉnh tiếng như thường.',
                  ),
                  value: volPage,
                  onChanged: (v) {
                    setSheet(() => volPage = v);
                    onVolPageChanged(v);
                    db.setSetting('volPageTurn', v ? '1' : '0');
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

/// Bảng cài đặt giọng đọc, tốc độ, cao độ, hẹn giờ tắt và giữ sáng màn hình.
Future<void> showReaderAudioSettingsSheet({
  required BuildContext context,
  required TtsPlayer player,
  required String Function() currentVoiceLabel,
  required void Function(VoidCallback onChange) onOpenVoicePicker,
}) {
  var previewing = false;
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final titleStyle = Theme.of(ctx).textTheme.titleMedium;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              20 + MediaQuery.of(ctx).padding.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Cài đặt nghe & giọng đọc', style: titleStyle),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.record_voice_over_outlined),
                  title: Text('Giọng đọc: ${currentVoiceLabel()}'),
                  subtitle: Text(
                    player.viVoices.isEmpty
                        ? 'Chưa lấy được danh sách giọng'
                        : '${player.viVoices.length} giọng tiếng Việt trên máy',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => onOpenVoicePicker(() => setSheet(() {})),
                ),
                Text(
                  'Tốc độ đọc: ${player.rate.toStringAsFixed(2)}x',
                  style: titleStyle,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final r in const [0.8, 1.0, 1.2, 1.5, 1.8])
                      ChoiceChip(
                        label: Text('${r.toStringAsFixed(1)}x'),
                        selected: (player.rate - r).abs() < 0.05,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          setSheet(() {});
                          player.setRate(r);
                        },
                      ),
                  ],
                ),
                Slider(
                  value: player.rate.clamp(0.3, 2.0),
                  min: 0.3,
                  max: 2.0,
                  divisions: 17,
                  label: '${player.rate.toStringAsFixed(2)}x',
                  onChanged: (v) {
                    setSheet(() {});
                    player.setRate(v);
                  },
                ),
                Text(
                  'Cao độ: ${player.pitch.toStringAsFixed(1)} (trầm ↔ cao)',
                  style: titleStyle,
                ),
                Slider(
                  value: player.pitch.clamp(0.5, 2.0),
                  min: 0.5,
                  max: 2.0,
                  divisions: 15,
                  label: player.pitch.toStringAsFixed(1),
                  onChanged: (v) {
                    setSheet(() {});
                    player.setPitch(v);
                  },
                ),
                FilledButton.tonalIcon(
                  onPressed: previewing
                      ? null
                      : () async {
                          setSheet(() => previewing = true);
                          String? file;
                          try {
                            file = await player.previewVoice();
                          } finally {
                            if (ctx.mounted) {
                              setSheet(() => previewing = false);
                            }
                          }
                          if (!ctx.mounted) return;
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(
                              content: Text(
                                file == null
                                    ? 'Không tạo được âm thanh thử'
                                    : 'Đang phát thử giọng hiện tại',
                              ),
                            ),
                          );
                        },
                  icon: previewing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.volume_up),
                  label: const Text('Nghe thử'),
                ),
                const SizedBox(height: 16),
                Text('Hẹn giờ tắt', style: titleStyle),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('Tắt'),
                      selected: !player.hasSleepTimer,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        player.cancelSleepTimer();
                        setSheet(() {});
                      },
                    ),
                    ChoiceChip(
                      label: const Text('Hết chương'),
                      selected: player.sleepAfterChapter,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        player.setSleepAfterChapter();
                        setSheet(() {});
                      },
                    ),
                    for (final m in const [15, 30, 60])
                      ChoiceChip(
                        label: Text('$m phút'),
                        selected:
                            !player.sleepAfterChapter &&
                            player.sleepAt != null &&
                            (player.remainingSleepMinutes - m).abs() <= 1,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          player.setSleepTimer(m);
                          setSheet(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.brightness_high),
                  title: const Text('Giữ màn hình sáng khi nghe đọc'),
                  subtitle: const Text(
                    'Tắt để tiết kiệm pin — âm thanh vẫn chạy nền như nghe nhạc.',
                  ),
                  value: player.keepScreenOn,
                  onChanged: (v) {
                    setSheet(() {});
                    player.setKeepScreenOn(v);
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
