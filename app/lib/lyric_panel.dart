// 文件名：lyric_panel.dart。功能：提供歌词设置、即时预览与逐行跳转。用途：在曲库及播放页共享桌面歌词控制。
import 'lyric_browser.dart';
import 'lyric_shift.dart';
import 'playback_tools.dart';
import 'lyric_studio.dart';
import 'package:material_ui/material_ui.dart';
import 'lyric_controller.dart';
import 'lyric_painter.dart';
import 'lyric_settings.dart';

// 提供快捷锁定入口和完整设置面板，穿透状态无需点到桌面歌词即可解锁。
class LyricButtons extends StatelessWidget {
  final LyricController controller;
  // 主播放器始终使用同一控制器，避免切歌时关闭桌面窗口。
  const LyricButtons(this.controller, {super.key});

  // 通过当前页面打开设置，调整立即更新底部按钮和悬浮窗。
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, child) {
      final style = controller.style;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (style.enabled)
            IconButton(
              tooltip: style.locked ? '解锁桌面歌词' : '锁定桌面歌词',
              icon: Icon(
                style.locked ? Icons.lock_outline : Icons.lock_open_outlined,
                size: 19,
              ),
              onPressed: controller.toggleLock,
            ),
          IconButton(
            tooltip: '桌面歌词与设置',
            icon: Icon(
              Icons.lyrics_outlined,
              color: style.enabled
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
            onPressed: controller.openSettings,
          ),
        ],
      );
    },
  );
}

class LyricPanel extends StatelessWidget {
  final LyricController controller;
  // 面板直接使用播放器的歌词设置，切歌后校准目标随当前歌曲更新。
  const LyricPanel(this.controller, {super.key});

  // 允许输入预设以外的六位RGB颜色，输入无效时保留原来的颜色。
  Future<void> customColor(
    BuildContext context,
    int color,
    ValueChanged<int> apply,
  ) async {
    final hex = color.toRadixString(16).substring(2).toUpperCase();
    final form = GlobalKey<FormState>();
    var value = hex;
    final result = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('自定义颜色'),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: hex,
            autofocus: true,
            decoration: const InputDecoration(
              prefixText: '#',
              labelText: '六位RGB色值',
            ),
            validator: (text) =>
                RegExp(r'^[a-fA-F0-9]{6}$').hasMatch(text ?? '')
                ? null
                : '请输入六位十六进制色值',
            onChanged: (text) => value = text,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate())
                Navigator.pop(
                  context,
                  0xff000000 | int.parse(value, radix: 16),
                );
            },
            child: const Text('使用颜色'),
          ),
        ],
      ),
    );
    if (result != null && context.mounted) apply(result);
  }

  // 用颜色样本和选中标记区分已唱色、未唱色，色板外的颜色也有独立入口。
  Widget colors(
    BuildContext context,
    String title,
    int selected,
    ValueChanged<int> apply,
  ) {
    const palette = [
      0xff64e4bf,
      0xff7ac6ff,
      0xffbda4ff,
      0xffff93af,
      0xffffce6b,
      0xffffffff,
      0xff9ba6bb,
      0xff283047,
    ];
    return Row(
      children: [
        SizedBox(width: 72, child: Text(title)),
        Expanded(
          child: Wrap(
            spacing: 9,
            runSpacing: 6,
            children: [
              for (final color in palette)
                Semantics(
                  button: true,
                  selected: color == selected,
                  label: '$title #${color.toRadixString(16).substring(2)}',
                  child: InkWell(
                    onTap: () => apply(color),
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(color),
                        border: Border.all(
                          color: Theme.of(context).dividerColor,
                        ),
                      ),
                      child: selected == color
                          ? Icon(
                              Icons.check,
                              size: 18,
                              color: Color(color).computeLuminance() > .35
                                  ? Colors.black
                                  : Colors.white,
                            )
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: '自定义$title',
          icon: Icon(Icons.colorize, color: Color(selected)),
          onPressed: () => customColor(context, selected, apply),
        ),
      ],
    );
  }

  // 每个滑块只调整一个量，显示当前字号、描边或不透明度。
  Widget slider(
    String title,
    int value,
    int min,
    int max,
    ValueChanged<int> apply, {
    String suffix = '',
  }) => Row(
    children: [
      SizedBox(width: 72, child: Text(title)),
      Expanded(
        child: Slider(
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min,
          value: value.toDouble(),
          onChanged: (number) {
            apply(number.round());
            controller.changed();
          },
        ),
      ),
      SizedBox(
        width: 48,
        child: Text('$value$suffix', textAlign: TextAlign.right),
      ),
    ],
  );

  // 使用当前行预览排版，暂停时也保留一段示例高亮便于选择颜色。
  @override
  Widget build(BuildContext context) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 540),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, child) {
          final style = controller.style;
          final rows = controller.desktopRows(preview: true);
          final model = controller.model;
          final value = controller.delay;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '歌词设置',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    Tooltip(
                      message: '重置外观、布局、大小和位置，保留开关、锁定状态和单曲校准',
                      child: TextButton.icon(
                        icon: const Icon(Icons.restore, size: 18),
                        label: const Text('恢复默认'),
                        onPressed: controller.resetDefaults,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '桌面歌词',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      tooltip: '重置位置并解锁',
                      onPressed: controller.resetPosition,
                      icon: const Icon(Icons.center_focus_strong_outlined),
                    ),
                    IconButton(
                      tooltip: style.locked ? '解锁桌面歌词' : '锁定桌面歌词',
                      onPressed: style.enabled ? controller.toggleLock : null,
                      icon: Icon(
                        style.locked
                            ? Icons.lock_outline
                            : Icons.lock_open_outlined,
                      ),
                    ),
                    Switch(
                      value: style.enabled,
                      onChanged: (_) => controller.toggleDesktop(),
                    ),
                  ],
                ),
                Text(
                  !style.enabled
                      ? '开启后歌词会悬浮在其他窗口上方。'
                      : style.locked
                      ? '已锁定，鼠标可穿透。点击播放栏的锁图标解锁。'
                      : '右键打开设置，拖动卡片移动，拖动边框或四角调整大小。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final layout in DesktopLayout.values)
                      ChoiceChip(
                        selected: style.layout == layout,
                        label: Text(layout.label),
                        onSelected: (_) {
                          if (style.layout == layout) return;
                          style.layout = layout;
                          controller.changed(window: true);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  height: style.layout == DesktopLayout.single ? 82 : 126,
                  decoration: BoxDecoration(
                    color: const Color(0xff171c25),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Opacity(
                    opacity: style.opacity / 100,
                    child: CustomPaint(
                      painter: DesktopTextPainter(
                        style,
                        rows.top.text,
                        rows.top.progress,
                        rows.bottom.text,
                        rows.bottom.progress,
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    const SizedBox(width: 72, child: Text('字体')),
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: style.font,
                        items: [
                          for (int i = 0; i < lyricFonts.length; i++)
                            DropdownMenuItem(
                              value: lyricFonts[i],
                              child: Text(fontLabels[i]),
                            ),
                        ],
                        onChanged: (name) {
                          if (name != null) {
                            style.font = name;
                            controller.changed();
                          }
                        },
                      ),
                    ),
                  ],
                ),
                slider('字号', style.size, 20, 64, (v) => style.size = v),
                colors(context, '已唱色', style.sung, (v) {
                  style.sung = v;
                  controller.changed();
                }),
                colors(context, '未唱色', style.waiting, (v) {
                  style.waiting = v;
                  controller.changed();
                }),
                slider('桌面描边', style.stroke, 0, 6, (v) => style.stroke = v),
                slider(
                  '不透明度',
                  style.opacity,
                  30,
                  100,
                  (v) => style.opacity = v,
                  suffix: '%',
                ),
                const Divider(),
                Text(
                  '时间校准 · ${model.current?.title ?? '暂无歌曲'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                if (model.lines.isEmpty)
                  const Text('绑定带时间标记的LRC后可调整。')
                else
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    children: [
                      OutlinedButton(
                        onPressed: value <= -lyricDelayLimit
                            ? null
                            : () => controller.calibrate(value - 100),
                        child: const Text('提前0.1秒'),
                      ),
                      SizedBox(
                        width: 110,
                        child: Text(
                          offsetLabel(value),
                          textAlign: TextAlign.center,
                        ),
                      ),
                      OutlinedButton(
                        onPressed: value >= lyricDelayLimit
                            ? null
                            : () => controller.calibrate(value + 100),
                        child: const Text('延后0.1秒'),
                      ),
                      TextButton(
                        onPressed: () => controller.calibrate(0),
                        child: const Text('归零'),
                      ),
                    ],
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

// 播放页和右栏使用相同的歌词时间轴，仅改变展示行数及字号。
class SyncedLyrics extends StatelessWidget {
  final LyricController controller;
  final bool expanded;
  // 当前歌曲由模型提供，两处视图不会各自启动计时器。
  const SyncedLyrics(this.controller, {super.key, required this.expanded});

  // 播放时间只驱动高亮，切歌或外部跳转后销毁旧预览，防止跨曲确认。
  @override
  Widget build(BuildContext context) {
    final model = controller.model;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, child) => StreamBuilder<Duration>(
        stream: model.player.stream.position,
        builder: (context, snapshot) {
          final lines = model.lines;
          if (lines.isEmpty) {
            final song = model.current;
            return Center(
              child: song == null
                  ? const Text('歌词 · 暂无歌曲')
                  : FittedBox(
                      fit: BoxFit.scaleDown,
                      child: FilledButton.tonalIcon(
                        onPressed: () => showLyricStudio(context, model, song),
                        icon: const Icon(Icons.lyrics_outlined),
                        label: const Text('搜索或制作歌词'),
                      ),
                    ),
            );
          }
          final request = model.request;
          final seek = model.seekTicket;
          final song = model.current;
          return LyricBrowser(
            key: ValueKey((request, seek)),
            lines: lines,
            expanded: expanded,
            frame: controller.frame,
            style: controller.style,
            delay: controller.delay,
            onAction: (action, line) async {
              if (song == null ||
                  request != model.request ||
                  seek != model.seekTicket ||
                  !identical(lines, model.lines))
                return;
              if (action == LyricAction.shiftSong) {
                final result = await showLyricShift(
                  context,
                  song.title,
                  current: controller.delay,
                );
                // 自然切歌后旧弹窗不能改写下一首歌的校准。
                if (result != null &&
                    context.mounted &&
                    request == model.request &&
                    song.id == controller.songId &&
                    identical(lines, model.lines)) {
                  controller.calibrate(result);
                }
              } else if (action == LyricAction.settings) {
                controller.openSettings?.call();
              } else if (action == LyricAction.editLine ||
                  action == LyricAction.studio) {
                showLyricStudio(
                  context,
                  model,
                  song,
                  initialLine: line,
                  editImmediately: action == LyricAction.editLine,
                );
              } else {
                final range = lyricSegment(
                  lines,
                  line,
                  controller.delay,
                  model.player.state.duration.inMilliseconds,
                );
                final anchor = model.practice.anchor;
                String? hint;
                if (action == LyricAction.cancelLoop) {
                  model.clearLoop();
                } else if (action == LyricAction.loopStart) {
                  model.clearLoop(anchor: range.start);
                  hint = '已设起点A，右键选择最后一句设置终点B';
                } else if (action == LyricAction.loopEnd && anchor == null) {
                  hint = '请先右键选择循环起点A';
                } else {
                  final start = action == LyricAction.loopEnd
                      ? anchor!
                      : range.start;
                  if (start > range.start || range.end - start < 200) {
                    hint = '请选择起点之后的有效歌词，片段至少0.2秒';
                  } else {
                    model.startLoop((start: start, end: range.end));
                  }
                }
                if (hint != null)
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(content: Text(hint)));
              }
            },
            onConfirm: (position) {
              if (request == model.request &&
                  seek == model.seekTicket &&
                  identical(lines, model.lines)) {
                model.seek(position);
              }
            },
          );
        },
      ),
    );
  }
}
