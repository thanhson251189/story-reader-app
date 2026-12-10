import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/tts/tts_player.dart';

/// Trạng thái highlight tối thiểu cho từng đoạn văn trong chương.
@immutable
class ReaderHighlightState {
  final int activePara;
  final String chunkText;
  final int flashPara;

  const ReaderHighlightState({
    this.activePara = -1,
    this.chunkText = '',
    this.flashPara = -1,
  });

  bool affects(int index) =>
      (index == activePara && chunkText.isNotEmpty) || flashPara == index;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderHighlightState &&
          activePara == other.activePara &&
          chunkText == other.chunkText &&
          flashPara == other.flashPara;

  @override
  int get hashCode => Object.hash(activePara, chunkText, flashPara);
}

/// Widget hiển thị từng đoạn văn với phạm vi rebuild cô lập theo index.
/// Chỉ đoạn đang được TTS đọc hoặc đoạn nháy sáng kết quả tìm kiếm mới rebuild.
class ReaderParagraphTile extends StatefulWidget {
  final int index;
  final String text;
  final String? originalChineseText;
  final TextStyle style;
  final TextStyle? origStyle;
  final EdgeInsets padding;
  final GlobalKey paraKey;
  final ValueNotifier<ReaderHighlightState> highlightNotifier;

  const ReaderParagraphTile({
    super.key,
    required this.index,
    required this.text,
    this.originalChineseText,
    required this.style,
    this.origStyle,
    required this.padding,
    required this.paraKey,
    required this.highlightNotifier,
  });

  @override
  State<ReaderParagraphTile> createState() => _ReaderParagraphTileState();
}

class _ReaderParagraphTileState extends State<ReaderParagraphTile> {
  static const _hlColor = Color(0x66FFB74D);
  late bool _wasAffected;

  @override
  void initState() {
    super.initState();
    _wasAffected = widget.highlightNotifier.value.affects(widget.index);
    widget.highlightNotifier.addListener(_onHighlightChanged);
  }

  @override
  void didUpdateWidget(covariant ReaderParagraphTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlightNotifier != widget.highlightNotifier) {
      oldWidget.highlightNotifier.removeListener(_onHighlightChanged);
      widget.highlightNotifier.addListener(_onHighlightChanged);
      _wasAffected = widget.highlightNotifier.value.affects(widget.index);
    } else if (oldWidget.index != widget.index) {
      _wasAffected = widget.highlightNotifier.value.affects(widget.index);
    }
  }

  @override
  void dispose() {
    widget.highlightNotifier.removeListener(_onHighlightChanged);
    super.dispose();
  }

  void _onHighlightChanged() {
    final nowAffected = widget.highlightNotifier.value.affects(widget.index);
    if (nowAffected || _wasAffected) {
      _wasAffected = nowAffected;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final hl = widget.highlightNotifier.value;
    final active = hl.activePara == widget.index;
    final flashed = hl.flashPara == widget.index;
    final chunkText = active ? hl.chunkText : '';

    Widget textWidget;
    if ((!active || chunkText.isEmpty) && !flashed) {
      textWidget = Text(widget.text, key: widget.paraKey, style: widget.style);
    } else if (!active || chunkText.isEmpty) {
      textWidget = Text(
        widget.text,
        key: widget.paraKey,
        style: flashed
            ? widget.style.copyWith(backgroundColor: _hlColor)
            : widget.style,
      );
    } else {
      final sentences = widget.text.split(TtsPlayer.sentenceSplit);
      textWidget = Text.rich(
        key: widget.paraKey,
        TextSpan(
          children: [
            for (final s in sentences)
              TextSpan(
                text: '$s ',
                style: chunkText.contains(s)
                    ? widget.style.copyWith(backgroundColor: _hlColor)
                    : widget.style,
              ),
          ],
        ),
      );
    }

    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.originalChineseText != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(widget.originalChineseText!, style: widget.origStyle),
            ),
          textWidget,
        ],
      ),
    );
  }
}

/// Danh sách đoạn văn dùng `CustomScrollView + SliverList.builder` (lazy layout)
/// để chương dài hàng trăm đoạn không phải layout & paint toàn bộ cùng lúc.
class ReaderParagraphSliverView extends StatelessWidget {
  final ScrollController scrollController;
  final GlobalKey<SelectionAreaState> selectionAreaKey;
  final ChapterContent content;
  final ChapterContent? originalChinese;
  final bool showBilingual;
  final TextStyle style;
  final double fontSize;
  final Color fg;
  final double topPad;
  final double bottomPad;
  final int chapterAnimDir;
  final List<GlobalKey> paraKeys;
  final ValueNotifier<ReaderHighlightState> highlightNotifier;
  final ChapterContent? pendingAiUpgrade;
  final bool atTocEnd;
  final bool checkingNew;
  final ValueChanged<SelectedContent?> onSelectionChanged;
  final VoidCallback onApplyPendingAi;
  final ValueChanged<String> onLoadChapter;
  final VoidCallback onCheckNewChapter;

  const ReaderParagraphSliverView({
    super.key,
    required this.scrollController,
    required this.selectionAreaKey,
    required this.content,
    required this.originalChinese,
    required this.showBilingual,
    required this.style,
    required this.fontSize,
    required this.fg,
    required this.topPad,
    required this.bottomPad,
    required this.chapterAnimDir,
    required this.paraKeys,
    required this.highlightNotifier,
    required this.pendingAiUpgrade,
    required this.atTocEnd,
    required this.checkingNew,
    required this.onSelectionChanged,
    required this.onApplyPendingAi,
    required this.onLoadChapter,
    required this.onCheckNewChapter,
  });

  @override
  Widget build(BuildContext context) {
    final c = content;
    final pad = EdgeInsets.only(bottom: fontSize * 0.7);
    final origStyle = showBilingual
        ? style.copyWith(
            fontSize: (fontSize * 0.78).clamp(11.0, 22.0),
            height: 1.45,
            color: fg.withValues(alpha: 0.62),
          )
        : null;

    return RepaintBoundary(
      child: Scrollbar(
        controller: scrollController,
        child: SelectionArea(
          key: selectionAreaKey,
          contextMenuBuilder: (_, _) => const SizedBox.shrink(),
          onSelectionChanged: onSelectionChanged,
          child: TweenAnimationBuilder<double>(
            key: ValueKey(c.url),
            tween: Tween(begin: 0.0, end: 1.0),
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            builder: (context, v, child) => Opacity(
              opacity: v,
              child: Transform.translate(
                offset: Offset(chapterAnimDir * 16 * (1 - v), (1 - v) * 6),
                child: child,
              ),
            ),
            child: CustomScrollView(
              controller: scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(20, topPad, 20, 0),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (pendingAiUpgrade != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Material(
                              color: Theme.of(context)
                                  .colorScheme
                                  .secondaryContainer,
                              borderRadius: BorderRadius.circular(10),
                              child: ListTile(
                                dense: true,
                                leading: const Icon(
                                  Icons.auto_awesome,
                                  size: 20,
                                ),
                                title: const Text('Đã có bản dịch AI mượt hơn'),
                                trailing: TextButton(
                                  onPressed: onApplyPendingAi,
                                  child: const Text('Áp dụng'),
                                ),
                              ),
                            ),
                          ),
                        Text(
                          c.title,
                          style: style.copyWith(
                            fontSize: fontSize + 4,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  sliver: SliverList.builder(
                    itemCount: c.paragraphs.length,
                    itemBuilder: (context, i) => ReaderParagraphTile(
                      index: i,
                      text: c.paragraphs[i],
                      originalChineseText:
                          showBilingual &&
                              originalChinese != null &&
                              i < originalChinese!.paragraphs.length
                          ? originalChinese!.paragraphs[i]
                          : null,
                      style: style,
                      origStyle: origStyle,
                      padding: pad,
                      paraKey: i < paraKeys.length ? paraKeys[i] : GlobalKey(),
                      highlightNotifier: highlightNotifier,
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(20, 0, 20, bottomPad),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      children: [
                        if (c.nextUrl != null)
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: FilledButton.icon(
                                onPressed: () => onLoadChapter(c.nextUrl!),
                                icon: const Icon(Icons.arrow_forward),
                                label: const Text('Chương sau'),
                              ),
                            ),
                          ),
                        if (!c.url.startsWith('book:') && atTocEnd)
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Column(
                                children: [
                                  Text(
                                    'Đã hết chương đang có',
                                    style: TextStyle(color: fg, fontSize: 12),
                                  ),
                                  const SizedBox(height: 8),
                                  FilledButton.icon(
                                    onPressed: checkingNew
                                        ? null
                                        : onCheckNewChapter,
                                    icon: checkingNew
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.new_releases_outlined,
                                          ),
                                    label: Text(
                                      checkingNew
                                          ? 'Đang kiểm tra...'
                                          : 'Kiểm tra chương mới',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
