// 文件名：playback_bar.dart。功能：展示播放控制、音量、进度与可编辑队列。用途：供曲库和放大播放页共用。
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'library_model.dart';
import 'audio_panel.dart';
import 'playback.dart';
import 'practice_panel.dart';
import 'lyric_controller.dart';
import 'lyric_panel.dart';

// 同一组时长格式用于歌曲进度和累计收听，超过一小时显示小时。
String playbackTime(int milliseconds) {
  final value = Duration(milliseconds: milliseconds);
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}

// 最近播放采用本地时间，缺少记录时不显示虚假的日期。
String playedAt(int milliseconds) {
  if (milliseconds == 0) return '—';
  return DateTime.fromMillisecondsSinceEpoch(
    milliseconds,
  ).toString().substring(0, 16);
}

// 图标在控制栏和模式菜单之间复用，菜单同时提供文字提示。
IconData modeIcon(PlayMode mode) => switch (mode) {
  PlayMode.sequential => Icons.arrow_right_alt,
  PlayMode.loop => Icons.repeat,
  PlayMode.single => Icons.repeat_one,
  PlayMode.shuffle => Icons.shuffle,
};

class PlaybackBar extends StatefulWidget {
  final LibraryModel model;
  final VoidCallback toggleStage;
  final LyricController lyricController;
  // 两个页面共享播放器，拖动预览仅由当前控件维护。
  const PlaybackBar({
    super.key,
    required this.model,
    required this.toggleStage,
    required this.lyricController,
  });
  // 拖动中不对播放器反复发送跳转请求。
  @override
  State<PlaybackBar> createState() => _PlaybackBarState();
}

class _PlaybackBarState extends State<PlaybackBar> {
  double? preview;
  // 使用窗口已有的播放模型，队列弹窗也监听这一实例。
  LibraryModel get model => widget.model;

  // 用户松开进度条才跳转，拖动时只预览目标时间。
  Widget timeline(BuildContext context, AsyncSnapshot<Duration> snapshot) {
    final state = model.player.state;
    final duration = state.duration.inMilliseconds;
    final position = (preview?.round() ?? state.position.inMilliseconds).clamp(
      0,
      duration,
    );
    return Row(
      children: [
        Text(playbackTime(position)),
        Expanded(
          child: Stack(
            alignment: Alignment.center,
            children: [
              Slider(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 16,
                ),
                value: position.toDouble(),
                max: math.max(1.0, duration.toDouble()),
                onChanged: duration <= 0
                    ? null
                    : (value) => setState(() => preview = value),
                onChangeEnd: (value) {
                  setState(() => preview = null);
                  model.seek(Duration(milliseconds: value.round()));
                },
              ),
              if (duration > 0)
                Positioned.fill(
                  left: 12,
                  right: 12,
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: ProgressMarks(
                        model.marks,
                        model.practice.anchor,
                        model.practice.segment?.end,
                        duration,
                        Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Text(playbackTime(duration)),
      ],
    );
  }

  // 展示实际播放顺序，滚动到当前曲目附近，队列变化时同步更新。
  Future<void> showQueue() async {
    await showDialog<void>(
      context: context,
      builder: (context) => QueuePanel(model: model),
    );
  }

  // 窄窗口使用两行控制，任何宽度均保留模式切换、队列和静音。
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 940;
    final queue = model.queue;
    final song = model.current!;
    final progress = StreamBuilder<Duration>(
      stream: model.player.stream.position,
      builder: timeline,
    );
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (compact) progress,
          Row(
            children: [
              IconButton(
                tooltip: '切换播放页',
                onPressed: widget.toggleStage,
                icon: const Icon(Icons.album_outlined),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              PopupMenuButton<PlayMode>(
                tooltip: queue.mode.label,
                icon: Icon(modeIcon(queue.mode), color: accent),
                onSelected: model.changeMode,
                itemBuilder: (context) => [
                  for (final mode in PlayMode.values)
                    PopupMenuItem(
                      value: mode,
                      child: Row(
                        children: [
                          Icon(modeIcon(mode)),
                          const SizedBox(width: 12),
                          Text(mode.label),
                          if (queue.mode == mode) ...[
                            const Spacer(),
                            Icon(Icons.check, size: 18, color: accent),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
              IconButton(
                tooltip: '上一首',
                onPressed: () => model.move(-1),
                icon: const Icon(Icons.skip_previous_rounded),
              ),
              StreamBuilder<bool>(
                stream: model.player.stream.playing,
                builder: (context, snapshot) {
                  final playing = model.player.state.playing;
                  return IconButton.filled(
                    tooltip: playing ? '暂停' : '播放',
                    onPressed: model.opening ? null : model.toggle,
                    icon: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    ),
                  );
                },
              ),
              IconButton(
                tooltip: '下一首',
                onPressed: () => model.move(1),
                icon: const Icon(Icons.skip_next_rounded),
              ),
              if (!compact)
                Expanded(
                  flex: 3,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: progress,
                  ),
                ),
              IconButton(
                tooltip: model.muted ? '取消静音' : '静音',
                onPressed: model.toggleMute,
                icon: Icon(
                  model.muted || model.volume == 0
                      ? Icons.volume_off_outlined
                      : Icons.volume_up_outlined,
                ),
              ),
              IconButton(
                tooltip: '播放工具 · 片段循环、书签、定时停止',
                onPressed: () => openPractice(context, model),
                icon: Icon(
                  model.stopPlan != null
                      ? Icons.timer_outlined
                      : model.practice.anchor != null
                      ? Icons.repeat_rounded
                      : Icons.bookmarks_outlined,
                  color: model.practice.anchor != null || model.stopPlan != null
                      ? accent
                      : null,
                ),
              ),
              if (width >= 680)
                SizedBox(
                  width: 116,
                  child: Slider(
                    value: model.muted ? 0 : model.volume,
                    max: 100,
                    onChanged: model.setVolume,
                    onChangeEnd: (_) => model.flush(),
                  ),
                ),
              if (width >= 730)
                ListenableBuilder(
                  listenable: model.audio,
                  builder: (context, child) {
                    final effects = model.audio.settings;
                    final active =
                        effects.equalizer ||
                        effects.normalize ||
                        effects.rate != 1;
                    return IconButton(
                      tooltip: '音频增强',
                      onPressed: () => showAudioPanel(context, model.audio),
                      icon: Icon(
                        Icons.graphic_eq_rounded,
                        color: active ? accent : null,
                      ),
                    );
                  },
                ),
              LyricButtons(widget.lyricController),
              TextButton.icon(
                onPressed: showQueue,
                icon: const Icon(Icons.queue_music_rounded),
                label: Text(
                  width < 550
                      ? '${queue.order.length}'
                      : '队列 · ${queue.order.length}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class QueuePanel extends StatefulWidget {
  final LibraryModel model;
  // 弹窗关闭时保留整个队列，只释放滚动状态。
  const QueuePanel({super.key, required this.model});
  // 队列滚动独立于曲库浏览位置。
  @override
  State<QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends State<QueuePanel> {
  late final ScrollController scroll;
  // 初次打开让当前歌曲出现在可见区域，避免大队列从头查找。
  @override
  void initState() {
    super.initState();
    final model = widget.model;
    final index = model.queue.order.indexOf(model.current?.id ?? -1);
    scroll = ScrollController(
      initialScrollOffset: math.max(0, index - 2) * 64.0,
    );
  }

  // 关闭窗口时释放队列滚动控制器。
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  // 列表按曲目ID定位，即使文件重命名或改变次序也保持当前播放标记。
  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    return Dialog(
      child: SizedBox(
        width: 500,
        height: 540,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ListenableBuilder(
            listenable: model,
            builder: (context, child) {
              final queue = model.queue;
              final accent = Theme.of(context).colorScheme.primary;
              final active = model.current?.id;
              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '播放队列 · ${queue.order.length}',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      TextButton(
                        onPressed: queue.order.length > 1
                            ? model.keepCurrent
                            : null,
                        child: const Text('仅保留当前'),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${queue.mode.label}    拖动左侧手柄排序，点击歌曲播放',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const Divider(),
                  Expanded(
                    child: ReorderableListView.builder(
                      scrollController: scroll,
                      itemExtent: 64,
                      buildDefaultDragHandles: false,
                      itemCount: queue.order.length,
                      onReorderItem: model.reorder,
                      itemBuilder: (context, index) {
                        final id = queue.order[index], song = model.find(id)!;
                        final selected = id == active;
                        return Material(
                          key: ValueKey(id),
                          color: selected
                              ? accent.withAlpha(26)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            onTap: () => model.play(song),
                            child: Row(
                              children: [
                                ReorderableDragStartListener(
                                  index: index,
                                  child: const Padding(
                                    padding: EdgeInsets.all(10),
                                    child: Icon(Icons.drag_indicator, size: 18),
                                  ),
                                ),
                                SizedBox(
                                  width: 40,
                                  child: selected
                                      ? Icon(Icons.graphic_eq, color: accent)
                                      : Center(child: Text('${index + 1}')),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        song.title,
                                        style: TextStyle(
                                          color: selected ? accent : null,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        song.artist,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                if (!selected)
                                  IconButton(
                                    tooltip: '移出队列',
                                    onPressed: () => model.removeQueued(id),
                                    icon: const Icon(Icons.close, size: 18),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
