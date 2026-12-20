// 文件名：crossfade.dart。功能：管理第二台解码器和交叉淡化时钟。用途：让相邻歌曲真实重叠，取消后及时释放音频文件。
import 'dart:async';
import 'dart:math' as math;
import 'package:media_kit/media_kit.dart' show Player;
import 'playback_backend.dart';

// 时间以实际输出秒数为准，短曲最多重叠一半，给下一次切换留出独立区间。
int overlapLength(int requested, int duration, double rate) =>
    math.min(requested, (duration / rate / 2).floor());

class Crossfade {
  final PlaybackBackend backend;
  // 与主播放槽复用同一后端配置，预载时再申请独立实例。
  Crossfade(this.backend);
  Player? _waiting, outgoing;
  int? target;
  String? file;
  bool _loaded = false;
  Timer? _timer;
  double fraction = 1;
  double previousGain = 0;
  Future<void> released = Future.value();
  // 仅在确认原生后端已解析时长后才可接手，损坏文件由普通换曲路径处理。
  Player? get ready =>
      _loaded && (_waiting?.state.duration.inMilliseconds ?? 0) > 0
      ? _waiting
      : null;

  // 预载器始终静音暂停，加载期间既不写统计，也不向歌词和桌面会话投递事件。
  Future<void> preload(
    int id,
    String filename,
    Future<void> Function(Player) configure,
  ) async {
    if (target == id && file == filename) return;
    cancel();
    target = id;
    file = filename;
    final candidate = backend.createPlayer();
    _waiting = candidate;
    try {
      await candidate.setVolume(0);
      if (_waiting != candidate) return;
      await configure(candidate);
      if (_waiting != candidate) return;
      await candidate.open(
        backend.source(filename, start: Duration.zero),
        play: false,
      );
      if (_waiting == candidate) _loaded = true;
    } catch (_) {
      // 不在每个进度事件重试，保留失败目标直到换曲或配置变化。
      if (_waiting == candidate) {
        _waiting = null;
        _release(candidate);
      }
    }
  }

  // 从预载槽转移到主播放器，后续清理绝不能销毁已经接管的实例。
  Player take() {
    final active = ready!;
    _waiting = null;
    target = null;
    file = null;
    _loaded = false;
    return active;
  }

  // 每次从单调时钟取进度，避免计时器调度抖动改变总时长。
  void begin(
    Player previous,
    double gain,
    int length,
    Future<void> Function() output,
  ) {
    outgoing = previous;
    previousGain = gain;
    fraction = 0;
    final clock = Stopwatch()..start();
    _timer = Timer.periodic(const Duration(milliseconds: 25), (timer) {
      fraction = (clock.elapsedMilliseconds / length).clamp(0.0, 1.0);
      if (fraction >= 1) {
        timer.cancel();
        outgoing = null;
        _release(previous);
      }
      unawaited(output());
    });
  }

  // 对即将关闭的播放器先静音，写回音频标签前可等待所有句柄释放。
  void _release(Player player) {
    // 后端可能仍在加载已移走的文件，清理失败不能中断当前主曲目。
    Future<void> close() async {
      try {
        await player.setVolume(0);
      } finally {
        await player.dispose();
      }
    }

    released = Future.wait([
      released,
      close(),
    ]).then<void>((_) {}).catchError((Object _) {});
  }

  // 切歌、改队列、暂停或窗口关闭均可重复调用，主播放器不归本对象释放。
  void cancel() {
    _timer?.cancel();
    _timer = null;
    fraction = 1;
    if (outgoing != null) _release(outgoing!);
    if (_waiting != null) _release(_waiting!);
    outgoing = null;
    _waiting = null;
    target = null;
    file = null;
    _loaded = false;
  }
}
