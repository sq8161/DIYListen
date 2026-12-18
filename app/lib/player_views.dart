// 文件名：player_views.dart。功能：绘制迷你播放器与旋转黑胶。用途：复用现有播放器和歌词时钟，避免窗口切换中断播放。
import 'dart:async';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'desktop_settings.dart';
import 'lyric_painter.dart';
import 'playback.dart';
import 'playback_bar.dart';
import 'spectrum.dart';

class MiniPlayer extends StatefulWidget {
  final DesktopController desktop;
  final Widget artwork;
  final SpectrumCache cache;
  final VoidCallback restore;
  // 封面使用主窗口的缓存，不在小窗中重复读取音乐标签。
  const MiniPlayer(
    this.desktop,
    this.artwork,
    this.cache,
    this.restore, {
    super.key,
  });
  // 拖动进度只更新当前小窗，松开鼠标后才提交播放位置。
  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  double? preview;
  // 播放进度和歌词使用同一个预览时间，切歌由外层歌曲键清除旧拖动。
  Widget timeline(BuildContext context, AsyncSnapshot<Duration> snapshot) {
    final controller = widget.desktop.lyrics, model = widget.desktop.model;
    final colors = Theme.of(context).colorScheme;
    final duration = model.player.state.duration.inMilliseconds;
    final position = (preview?.round() ?? controller.positionMs).clamp(
      0,
      duration,
    );
    final frame = controller.frameAt(position);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 25,
          width: double.infinity,
          child: frame.text.trim().isEmpty
              ? Center(
                  child: Text(
                    model.current?.album ?? '',
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                )
              : Semantics(
                  label: frame.text,
                  child: CustomPaint(
                    painter: LyricPainter(
                      frame.text,
                      frame.progress,
                      controller.style,
                      16,
                      active: colors.primary,
                      pending: colors.onSurfaceVariant,
                    ),
                  ),
                ),
        ),
        SizedBox(
          height: 30,
          child: DefaultTextStyle.merge(
            style: TextStyle(
              fontSize: 11,
              color: colors.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
            child: Row(
              children: [
                Text(playbackTime(position)),
                Expanded(
                  child: Slider(
                    value: position.toDouble(),
                    max: math.max(1.0, duration.toDouble()),
                    onChanged: duration <= 0 || model.opening
                        ? null
                        : (v) => setState(() => preview = v),
                    onChangeEnd: (value) {
                      setState(() => preview = null);
                      if (!model.opening)
                        model.seek(Duration(milliseconds: value.round()));
                    },
                  ),
                ),
                Text(playbackTime(duration)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // 窄窗口中的模式按钮直接循环四种播放顺序，避免菜单被窗口截断。
  @override
  Widget build(BuildContext context) {
    final desktop = widget.desktop,
        model = desktop.model,
        controller = desktop.lyrics;
    final song = model.current, settings = desktop.settings;
    final colors = Theme.of(context).colorScheme;
    final favorite =
        song != null &&
        model.collections?.favorites.containsKey(song.id) == true;
    final mode = model.queue.mode;
    return Material(
      color: colors.surfaceContainerLow,
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: 480,
            height: 154,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  SizedBox(
                    height: 50,
                    child: Row(
                      children: [
                        GestureDetector(
                          onDoubleTap: widget.restore,
                          child: widget.artwork,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                song?.title ?? '曲库为空',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                song?.artist ?? 'DIYListen',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (song != null && settings.meter != 0)
                          SizedBox(
                            width: 90,
                            child: MusicSpectrum(
                              model,
                              widget.cache,
                              settings.meter,
                              height: 28,
                            ),
                          ),
                        IconButton(
                          tooltip: favorite ? '取消喜欢' : '我喜欢',
                          onPressed: song == null
                              ? null
                              : () => model.toggleFavorite(song.id),
                          icon: Icon(
                            favorite ? Icons.favorite : Icons.favorite_border,
                            size: 19,
                            color: favorite ? const Color(0xffec5875) : null,
                          ),
                        ),
                        IconButton(
                          tooltip: settings.miniPinned ? '取消置顶' : '窗口置顶',
                          onPressed: desktop.togglePin,
                          icon: Icon(
                            settings.miniPinned
                                ? Icons.push_pin
                                : Icons.push_pin_outlined,
                            size: 18,
                            color: settings.miniPinned ? colors.primary : null,
                          ),
                        ),
                        IconButton(
                          tooltip: '恢复窗口（Esc）',
                          onPressed: widget.restore,
                          icon: const Icon(
                            Icons.open_in_full_rounded,
                            size: 18,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ListenableBuilder(
                    listenable: controller,
                    builder: (_, child) => StreamBuilder<Duration>(
                      stream: model.player.stream.position,
                      builder: timeline,
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        tooltip: '${mode.label}，点击切换',
                        icon: Icon(modeIcon(mode), size: 19),
                        onPressed: song == null
                            ? null
                            : () => model.changeMode(
                                PlayMode.values[(mode.index + 1) %
                                    PlayMode.values.length],
                              ),
                      ),
                      IconButton(
                        tooltip: '上一首',
                        onPressed: song == null ? null : () => model.move(-1),
                        icon: const Icon(Icons.skip_previous_rounded),
                      ),
                      StreamBuilder<bool>(
                        stream: model.player.stream.playing,
                        builder: (_, snapshot) {
                          final playing = model.player.state.playing;
                          return IconButton.filled(
                            tooltip: playing ? '暂停' : '播放',
                            onPressed: song == null ? null : model.toggle,
                            icon: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                          );
                        },
                      ),
                      IconButton(
                        tooltip: '下一首',
                        onPressed: song == null ? null : () => model.move(1),
                        icon: const Icon(Icons.skip_next_rounded),
                      ),
                      const SizedBox(width: 14),
                      ListenableBuilder(
                        listenable: controller,
                        builder: (_, child) => IconButton(
                          tooltip: '桌面歌词',
                          onPressed: controller.toggleDesktop,
                          icon: Icon(
                            Icons.lyrics_outlined,
                            color: controller.style.enabled
                                ? colors.primary
                                : null,
                            size: 19,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: model.muted ? '取消静音' : '静音',
                        onPressed: model.toggleMute,
                        icon: Icon(
                          model.muted || model.volume == 0
                              ? Icons.volume_off_outlined
                              : Icons.volume_up_outlined,
                          size: 20,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: model.muted ? 0 : model.volume,
                          max: 100,
                          label: '${model.volume.round()}%',
                          onChanged: (value) => model.setVolume(value),
                          onChangeEnd: (_) => model.flush(),
                        ),
                      ),
                      SizedBox(
                        width: 36,
                        child: Text(
                          model.muted ? '静音' : '${model.volume.round()}%',
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RecordSleeve extends StatefulWidget {
  final Widget artwork;
  final Stream<bool> playback;
  final bool playing;
  // 旋转唱片只订阅播放状态，标签与唱片分层，反光保持静止。
  const RecordSleeve({
    super.key,
    required this.artwork,
    required this.playback,
    required this.playing,
  });
  // 旋转角度由当前播放页持有，不随进度回调反复重置。
  @override
  State<RecordSleeve> createState() => _RecordState();
}

class _RecordState extends State<RecordSleeve>
    with SingleTickerProviderStateMixin {
  late final AnimationController rotation;
  late final StreamSubscription<bool> subscription;
  bool playing = false, enabled = false;
  // 使用独立的动画控制器，唱片暂停时保留当前角度。
  @override
  void initState() {
    super.initState();
    rotation = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
    playing = widget.playing;
    subscription = widget.playback.listen((value) {
      playing = value;
      sync();
    });
  }

  // 尊重系统减弱动态效果偏好，在小窗和隐藏页面停止动画。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    enabled =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    sync();
  }

  // 仅在状态变化时启动或停止，避免丢失旋转相位。
  void sync() {
    if (!mounted) return;
    if (enabled && playing) {
      if (!rotation.isAnimating) rotation.repeat();
    } else {
      rotation.stop();
    }
  }

  // 离开播放页时同时释放订阅和绘制时钟。
  @override
  void dispose() {
    subscription.cancel();
    rotation.dispose();
    super.dispose();
  }

  // 通过真实封面、唱片刻纹和中心轴形成独立于经典方形封面的布局。
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      boxShadow: [
        BoxShadow(
          color: Color(0x58000000),
          blurRadius: 26,
          offset: Offset(0, 14),
        ),
      ],
    ),
    child: Stack(
      fit: StackFit.expand,
      alignment: Alignment.center,
      children: [
        const RepaintBoundary(child: CustomPaint(painter: _RecordSurface())),
        FractionallySizedBox(
          widthFactor: .52,
          heightFactor: .52,
          child: RotationTransition(
            turns: rotation,
            child: ClipOval(child: RepaintBoundary(child: widget.artwork)),
          ),
        ),
        FractionallySizedBox(
          widthFactor: .052,
          heightFactor: .052,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Theme.of(context).colorScheme.surface,
              border: Border.all(width: 3, color: const Color(0xff1d1f24)),
            ),
          ),
        ),
      ],
    ),
  );
}

class _RecordSurface extends CustomPainter {
  // 背景只需要随唱片尺寸变化，避免重绘大量同心圆。
  const _RecordSurface();
  // 交替明暗扇区模拟唱片表面反射，浅色刻纹在两种主题下保持相同对比。
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero), radius = size.shortestSide * .5;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = const SweepGradient(
          colors: [
            Color(0xff111216),
            Color(0xff30323a),
            Color(0xff111216),
            Color(0xff08090d),
            Color(0xff111216),
            Color(0xff3b3d46),
            Color(0xff111216),
            Color(0xff08090d),
            Color(0xff111216),
          ],
        ).createShader(Offset.zero & size),
    );
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8;
    for (int i = 0; i < 48; i++) {
      canvas.drawCircle(
        center,
        radius * (.54 + i * .0095),
        ink
          ..color = i % 12 == 0
              ? const Color(0x45ffffff)
              : const Color(0x14ffffff),
      );
    }
  }

  // 唱片没有随播放变化的参数，转动由上层合成完成。
  @override
  bool shouldRepaint(_RecordSurface old) => false;
}
