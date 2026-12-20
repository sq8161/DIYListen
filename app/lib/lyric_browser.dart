// 文件名：lyric_browser.dart。功能：在首页和播放页浏览、右键编辑歌词并确认跳转。用途：将预览、编辑与播放时钟隔离，避免误跳转。
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:material_ui/material_ui.dart';
import 'lyric_painter.dart';
import 'lyric_settings.dart';
import 'lyrics.dart';

enum LyricAction {
  editLine,
  shiftSong,
  studio,
  settings,
  repeatLine,
  loopStart,
  loopEnd,
  cancelLoop,
}

class LyricBrowser extends StatefulWidget {
  final List<LyricLine> lines;
  final LyricFrame frame;
  final LyricSettings style;
  final int delay;
  final bool expanded;
  final ValueChanged<Duration> onConfirm;
  final void Function(LyricAction action, LyricLine line)? onAction;

  // 只将明确确认的时间交给播放器；暂停或自然换句期间仍允许浏览整首歌词。
  const LyricBrowser({
    super.key,
    required this.lines,
    required this.frame,
    required this.style,
    required this.delay,
    required this.expanded,
    required this.onConfirm,
    this.onAction,
  });

  // 两个页面各自保存短暂的预览状态，互不改变对方的显示。
  @override
  State<LyricBrowser> createState() => _LyricBrowserState();
}

class _LyricBrowserState extends State<LyricBrowser> {
  late List<int> rows;
  double? preview;
  bool dragging = false;
  Timer? timeout;

  // 跳过只有时间标记的空行，同时保留原索引，以便正确关联逐字进度。
  void indexRows() {
    rows = [
      for (final (index, line) in widget.lines.indexed)
        if (line.text.trim().isNotEmpty) index,
    ];
  }

  // 首次载入时建立可选行映射，不随每次播放进度刷新重复计算。
  @override
  void initState() {
    super.initState();
    indexRows();
  }

  // 歌词重绑或校准变化后，旧预览指向的时间可能失效。
  @override
  void didUpdateWidget(LyricBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lines != widget.lines || oldWidget.delay != widget.delay) {
      timeout?.cancel();
      preview = null;
      dragging = false;
      indexRows();
    }
  }

  // 用二分查找定位当前行，前奏和间奏显示下一句，尾奏停在最后一句。
  int get liveRow {
    int low = 0, high = rows.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (rows[middle] < widget.frame.index) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return math.min(low, rows.length - 1);
  }

  // 预览用小数行号跟随手指，抬起后吸附到最近一行。拖动过程中不启动超时。
  void select(double row, {bool moving = false}) {
    if (rows.isEmpty) return;
    timeout?.cancel();
    setState(() {
      dragging = moving;
      preview = row.clamp(0, rows.length - 1).toDouble();
    });
    if (!moving) timeout = Timer(const Duration(seconds: 8), cancel);
  }

  // 超时和手动取消只切回当前播放位置，不操作音频。
  void cancel() {
    timeout?.cancel();
    setState(() {
      dragging = false;
      preview = null;
    });
  }

  // 确认前再核对目标行，防止按住按钮时滚动改变目标，或过期回调二次跳转。
  void confirm(int row) {
    if (dragging || preview?.round() != row) return;
    final time = lyricPosition(widget.lines[rows[row]], widget.delay);
    cancel();
    widget.onConfirm(time);
  }

  // 普通滚轮每格至少移动一行，连续大幅滚动可以跨越多行。
  void scroll(double delta) {
    if (delta == 0 || dragging || rows.isEmpty) return;
    final movement = delta.sign * math.max(1, (delta.abs() / 100).round());
    select((preview ?? liveRow.toDouble()) + movement);
  }

  // 拖动松手后只固定候选行，必须另行点击右侧对勾才能跳转。
  void settle() {
    if (dragging && preview != null) select(preview!.roundToDouble());
  }

  // 使用与实际跳转相同的校准时间，超过一小时的曲目继续累计分钟。
  String timestamp(int row) {
    final time = lyricPosition(widget.lines[rows[row]], widget.delay);
    return '${time.inMinutes.toString().padLeft(2, "0")}:${time.inSeconds.remainder(60).toString().padLeft(2, "0")}';
  }

  // 固定右键命中的原始句子。播放自然换行、滚轮预览超时都不能把编辑目标换成当前高亮行。
  Future<void> openMenu(int row, Offset point) async {
    final source = widget.lines;
    final line = source[rows[row]];
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<LyricAction>(
      context: context,
      position: RelativeRect.fromSize(
        overlay.globalToLocal(point) & Size.zero,
        overlay.size,
      ),
      items: const [
        PopupMenuItem(value: LyricAction.editLine, child: Text('编辑这一句')),
        PopupMenuItem(value: LyricAction.shiftSong, child: Text('整首歌词同步')),
        PopupMenuItem(value: LyricAction.studio, child: Text('歌词工坊')),
        PopupMenuDivider(),
        PopupMenuItem(value: LyricAction.repeatLine, child: Text('循环这一句')),
        PopupMenuItem(value: LyricAction.loopStart, child: Text('设为循环起点A')),
        PopupMenuItem(value: LyricAction.loopEnd, child: Text('循环到这一句结束（B）')),
        PopupMenuItem(value: LyricAction.cancelLoop, child: Text('取消循环')),
        PopupMenuDivider(),
        PopupMenuItem(value: LyricAction.settings, child: Text('歌词设置')),
      ],
    );
    // 换曲或歌词文件刷新时，旧菜单的行号已经失效。
    if (!mounted || action == null || !identical(source, widget.lines)) return;
    widget.onAction?.call(action, line);
  }

  // 目标行的时间和确认按钮固定在同一行，歌词长时只缩放文字，保留按钮点击区域。
  Widget target(BuildContext context, int row, double size) {
    final colors = Theme.of(context).colorScheme;
    final time = timestamp(row);
    final title = widget.lines[rows[row]].text;
    return Material(
      color: colors.primaryContainer.withValues(alpha: .76),
      borderRadius: BorderRadius.circular(12),
      child: Row(
        children: [
          IconButton(
            tooltip: '取消预览，回到当前歌词',
            onPressed: cancel,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 30, height: 30),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 16),
          ),
          Text(
            time,
            style: TextStyle(
              fontSize: widget.expanded ? 13 : 11,
              color: colors.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  title,
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: widget.style.font,
                    fontSize: size,
                    fontWeight: FontWeight.bold,
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filled(
            tooltip: '确认跳转到$time',
            onPressed: () => confirm(row),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            constraints: BoxConstraints.tightFor(
              width: widget.expanded ? 36 : 30,
              height: widget.expanded ? 36 : 30,
            ),
            icon: const Icon(Icons.check_rounded, size: 20),
          ),
          const SizedBox(width: 3),
        ],
      ),
    );
  }

  // 未进入预览时维持逐字高亮。预览期间用背景突出目标，其他行不再跟随播放跳动。
  Widget line(BuildContext context, int row, double size) {
    final index = rows[row];
    final text = widget.lines[index].text;
    final theme = Theme.of(context);
    final active = preview == null && row == liveRow;
    final style = widget.style;
    final light = theme.brightness == Brightness.light;
    final adaptive = style.usesDefaultColors;
    return InkWell(
      onTap: () => select(row.toDouble()),
      borderRadius: BorderRadius.circular(8),
      child: active
          ? Semantics(
              label: text,
              child: CustomPaint(
                painter: LyricPainter(
                  text,
                  index == widget.frame.index ? widget.frame.progress : 0,
                  style,
                  size,
                  // 亮色背景下使用深色底字。桌面悬浮歌词仍按独立设置绘制。
                  active: adaptive ? theme.colorScheme.primary : null,
                  pending: adaptive ? theme.colorScheme.onSurface : null,
                  stroke:
                      !adaptive &&
                          light &&
                          Color(style.waiting).computeLuminance() > .62
                      ? 1.5
                      : 0,
                ),
              ),
            )
          : Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  text,
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: style.font,
                    fontSize: size * .92,
                    color: theme.colorScheme.onSurface.withAlpha(155),
                  ),
                ),
              ),
            ),
    );
  }

  // 仅构建可见范围前后各一行。首末句也能对齐中线，避免短列表跳动或无法选中最后一句。
  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const Center(child: Text('暂无可显示的歌词'));
    final size = widget.style.size * (widget.expanded ? .60 : .40);
    return LayoutBuilder(
      builder: (context, bounds) {
        if (bounds.maxHeight <= 0) return const SizedBox.shrink();
        final height = math.min(
          bounds.maxHeight,
          math.max(widget.expanded ? 40.0 : 32.0, size * 1.45 + 10),
        );
        final position = preview ?? liveRow.toDouble();
        final center = position.round();
        final radius = math.min(
          widget.expanded ? 5 : 2,
          math.max(0, (bounds.maxHeight / height - 1) ~/ 2),
        );
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) scroll(event.scrollDelta.dy);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) =>
                select(preview ?? liveRow.toDouble(), moving: true),
            onVerticalDragUpdate: (details) {
              if (dragging)
                select(preview! - details.delta.dy / height, moving: true);
            },
            onVerticalDragEnd: (_) => settle(),
            onVerticalDragCancel: settle,
            child: Center(
              child: SizedBox(
                width: double.infinity,
                height: (2 * radius + 1) * height,
                child: ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      for (
                        int row = math.max(0, center - radius - 1);
                        row <= math.min(rows.length - 1, center + radius + 1);
                        row++
                      )
                        Positioned(
                          key: ValueKey(row),
                          left: 0,
                          right: 0,
                          top: (radius + row - position) * height,
                          height: height,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onSecondaryTapUp: widget.onAction == null
                                ? null
                                : (event) =>
                                      openMenu(row, event.globalPosition),
                            child: preview != null && row == center
                                ? target(context, row, size)
                                : line(context, row, size),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // 切歌、换页和关闭窗口时解除延迟回调。
  @override
  void dispose() {
    timeout?.cancel();
    super.dispose();
  }
}
