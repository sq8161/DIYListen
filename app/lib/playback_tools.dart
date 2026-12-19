// 文件名：playback_tools.dart。功能：定义片段、歌词边界和停止规则。用途：统一播放栏、歌词菜单与原生播放器的时间语义。
import 'lyrics.dart';
import 'playback.dart';

typedef Segment = ({int start, int end});

// 歌词使用校准后的实际播放时间。增强歌词取显式结束点，普通歌词跳过同一时刻的重复行。
Segment lyricSegment(
  List<LyricLine> lines,
  LyricLine line,
  int delay,
  int duration,
) {
  final next = lines.where((other) => other.start > line.start).firstOrNull;
  var end = next == null ? duration : next.start + delay;
  final explicit =
      line.end ??
      (line.parts.isNotEmpty && line.parts.last.text.isEmpty
          ? line.parts.last.start
          : null);
  if (explicit != null && explicit > line.start && explicit + delay < end) {
    end = explicit + delay;
  }
  return (
    start: lyricPosition(line, delay).inMilliseconds.clamp(0, duration),
    end: end.clamp(0, duration),
  );
}

class PracticeLoop {
  Segment? segment;
  int? anchor;
  int limit = 0, intervalSeconds = 0, pass = 1;
  // 以实际播放时长检查区间，避免零长度片段造成解码器连续跳转。
  static bool valid(Segment value, int duration) =>
      value.start >= 0 &&
      value.end <= duration &&
      value.end - value.start >= 200;

  // 重新选段或取消时仅重置本次遍数，保留用户设定的练习节奏。
  void reset({Segment? range, int? start}) {
    segment = range;
    anchor = start ?? range?.start;
    pass = 1;
  }

  // 最后一遍到达B点后继续原曲。无限循环用零表示，第一遍同样计入总数。
  bool repeat() {
    if (segment == null) return false;
    if (limit > 0 && pass >= limit) {
      reset();
      return false;
    }
    pass++;
    return true;
  }
}

enum StopMode { countdown, song, queue }

class StopPlan {
  final StopMode mode;
  final DateTime? deadline;
  final bool fade;
  // 删除或重排队列后动态计算歌曲边界，倒计时独立于倍速和播放位置。
  const StopPlan(this.mode, {this.deadline, this.fade = true})
    : assert((mode == StopMode.countdown) == (deadline != null));

  // 队尾停止按当前实际排列向后走一遍，不改变用户的单曲或随机播放偏好。
  int? next(PlayQueue queue, int current) {
    if (mode == StopMode.countdown) return queue.peek(current);
    final index = queue.order.indexOf(current);
    if (mode == StopMode.song || index < 0 || index + 1 >= queue.order.length)
      return null;
    return queue.order[index + 1];
  }

  // 只在目标歌曲末尾或闹钟到期前衰减。短曲从完整音量开始，倍速按墙钟折算。
  double gain(int? remainingMs, int windowMs) {
    if (!fade || remainingMs == null || windowMs <= 0) return 1;
    return (remainingMs / windowMs).clamp(0.0, 1.0);
  }
}
