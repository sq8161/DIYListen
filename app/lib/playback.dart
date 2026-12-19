// 文件名：playback.dart。功能：管理播放队列、模式和每轮收听进度。用途：让播放规则独立于列表筛选和音频设备。
import 'dart:math';

enum PlayMode {
  sequential('顺序播放'),
  loop('列表循环'),
  single('单曲循环'),
  shuffle('随机播放');

  final String label;
  // 只将英文枚举名写入数据库，中文名称用于显示。
  const PlayMode(this.label);
}

class PlayQueue {
  final Random random;
  PlayMode mode;
  final List<int> original;
  final List<int> order;
  List<int>? _reservedOrder;
  // 保存当前次序及随机前的顺序，切回顺序模式后仍能沿用原列表。
  PlayQueue({
    this.mode = PlayMode.sequential,
    List<int> ids = const [],
    List<int>? shuffled,
    Random? generator,
  }) : random = generator ?? Random(),
       original = ids.toSet().toList(),
       order = (shuffled ?? ids).toSet().toList();

  // 双击时冻结当时的视图，切库、改排序和搜索不会触发此操作。
  void replace(Iterable<int> ids, int start) {
    _reservedOrder = null;
    original
      ..clear()
      ..addAll(ids.toSet());
    order
      ..clear()
      ..addAll(original);
    if (mode == PlayMode.shuffle) shuffle(start);
  }

  // 每轮把全部曲目随机排列一次，首轮保留起播曲，换轮避免紧邻重复。
  void shuffle(int current, {bool newCycle = false}) {
    _reservedOrder = null;
    order.remove(current);
    order.shuffle(random);
    order.insert(
      newCycle && order.isNotEmpty ? 1 + random.nextInt(order.length) : 0,
      current,
    );
  }

  // 模式变更只调整后续顺序，当前音频不重新加载。
  void changeMode(PlayMode next, int current) {
    if (next == mode) return;
    _reservedOrder = null;
    if (next == PlayMode.shuffle) shuffle(current);
    if (mode == PlayMode.shuffle)
      order
        ..clear()
        ..addAll(original);
    mode = next;
  }

  // 普通预览不产生随机数，只有明确要求提前解码时才安排下一轮。
  int? peek(int current) {
    final index = order.indexOf(current);
    if (index < 0) return null;
    if (mode == PlayMode.single) return current;
    if (index + 1 < order.length) return order[index + 1];
    return mode == PlayMode.loop ? order.first : null;
  }

  // 在队尾预排下一轮但不提前改变界面、断点或当前顺序，连续的预载请求始终命中同一首。
  int? previewNext(int current) {
    if (mode != PlayMode.shuffle || order.isEmpty || order.last != current)
      return peek(current);
    if (_reservedOrder == null) {
      final upcoming = List<int>.of(order)
        ..removeLast()
        ..shuffle(random);
      upcoming.insert(
        upcoming.isEmpty ? 0 : 1 + random.nextInt(upcoming.length),
        current,
      );
      _reservedOrder = upcoming;
    }
    return _reservedOrder!.first;
  }

  // 只有下一首真正接管音频后才切换随机排列。队列编辑会使旧预排失效。
  void acceptNext(int current, int next) {
    final upcoming = _reservedOrder;
    if (upcoming == null ||
        mode != PlayMode.shuffle ||
        order.last != current ||
        upcoming.first != next)
      return;
    order
      ..clear()
      ..addAll(upcoming);
    _reservedOrder = null;
  }

  // 自然结束尊重停止与复读，手动上一首、下一首仍可越过单曲循环。
  int? step(int current, int delta, {bool natural = false}) {
    if (order.isEmpty) return null;
    if (natural && mode == PlayMode.single) return current;
    final next = order.indexOf(current) + delta;
    if (next >= order.length) {
      if (natural && mode == PlayMode.sequential) return null;
      if (mode == PlayMode.shuffle) {
        if (_reservedOrder != null && order.last == current) {
          acceptNext(current, _reservedOrder!.first);
        } else {
          shuffle(current, newCycle: true);
        }
        return order.first;
      }
    }
    return order[next % order.length];
  }

  // 解码失败时只找尚未试过的后继。顺序模式止于队尾，其余模式最多绕回一次。
  int? afterFailure(int current, Set<int> attempted) {
    final start = order.indexOf(current);
    if (start < 0) return null;
    for (int offset = 1; offset < order.length; offset++) {
      final index = start + offset;
      if (mode == PlayMode.sequential && index >= order.length) break;
      final candidate = order[index % order.length];
      if (!attempted.contains(candidate)) return candidate;
    }
    return null;
  }

  // 每首歌在队列内仅保留一份，重复添加时移动到指定位置。
  void enqueue(int id, int current, {bool next = false}) {
    if (id == current) return;
    _reservedOrder = null;
    for (final ids in [original, order]) {
      ids.remove(id);
      ids.insert(next ? ids.indexOf(current) + 1 : ids.length, id);
    }
  }

  // Flutter的onReorderItem已将目标下标换算为移除之后的位置。
  void reorder(int from, int to) {
    _reservedOrder = null;
    order.insert(to, order.removeAt(from));
    if (mode != PlayMode.shuffle)
      original
        ..clear()
        ..addAll(order);
  }

  // 移出队列不删除媒体库歌曲。
  void remove(int id) {
    _reservedOrder = null;
    original.remove(id);
    order.remove(id);
  }

  // 重新扫描后按稳定ID剔除缺失曲目，保留仍在库中的播放次序。
  void retain(Set<int> available) {
    original.retainWhere(available.contains);
    order.retainWhere(available.contains);
    if (_reservedOrder?.length != order.length) _reservedOrder = null;
  }

  // 编码两种次序，重开播放器也不会打乱未听完的随机序列。
  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'original': original,
    'order': order,
  };
  // 校验历史记录，损坏的排列回退到可用的原顺序。
  factory PlayQueue.restore(Map<String, dynamic> saved) {
    final ids = (saved['original'] as List).cast<int>().toSet();
    final ordered = (saved['order'] as List).cast<int>().toSet();
    return PlayQueue(
      mode: PlayMode.values.byName(saved['mode']),
      ids: ids.toList(),
      shuffled: ids.length == ordered.length && ids.containsAll(ordered)
          ? ordered.toList()
          : null,
    );
  }
}

class ListeningRound {
  int positionMs, heardMs;
  bool counted;
  int? _tick;
  // 断点保留本轮已听时长和是否已计次，避免重开软件后重复计数。
  ListeningRound({this.positionMs = 0, this.heardMs = 0, this.counted = false});
  // 主动跳转和暂停时重置时间基线，不能把位置跨度当成已听时长。
  void resetPosition(int position) {
    positionMs = max(0, position);
    _tick = null;
  }

  // 仅累计正常前进的播放进度，单调时钟排除跳转、系统挂起和停顿的影响。
  ({int elapsed, bool increment}) sample(
    int position,
    int duration,
    int clock, {
    required bool playing,
    double rate = 1,
  }) {
    final previous = _tick;
    final delta = position - positionMs;
    positionMs = max(0, position);
    _tick = playing ? clock : null;
    if (!playing ||
        previous == null ||
        delta <= 0 ||
        delta > (clock - previous) * rate + 250)
      return (elapsed: 0, increment: false);
    heardMs += delta;
    final count =
        !counted && duration > 0 && heardMs >= min((duration + 1) ~/ 2, 240000);
    counted = counted || count;
    // 计次按有效听过的内容进度判断，累计收听时间按实际播放速度折算。
    return (elapsed: (delta / rate).round(), increment: count);
  }
}

// 表示某首歌的历史统计。使用毫秒保存原始精度，界面负责转换时间单位。
class TrackStats {
  int plays, elapsedMs, lastPlayed;
  // 未播放的曲目显示零次和空日期。
  TrackStats({this.plays = 0, this.elapsedMs = 0, this.lastPlayed = 0});
}
