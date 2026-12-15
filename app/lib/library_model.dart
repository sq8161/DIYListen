// 文件名：library_model.dart。功能：维护媒体库索引、播放顺序和可编辑信息。用途：分离Windows界面、文件监控及播放器生命周期。
import 'dart:async';
import 'package:flutter/painting.dart';
import 'library_monitor.dart';
import 'library_store.dart';
import 'smart_library.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' show Media, Player;
import 'package:path/path.dart' as path;

import 'catalog.dart';
import 'lyrics.dart';
import 'playback.dart';
import 'playback_store.dart';

// 从启动参数、可执行文件或开发目录向上定位同一个音乐项目，不递归搜索其他磁盘。
String findRoot(List<String> args) {
  if (args.isNotEmpty) return path.absolute(args.first);
  for (final origin in [
    File(Platform.resolvedExecutable).parent,
    Directory.current,
  ]) {
    var folder = origin;
    for (int level = 0; level < 10; level++) {
      if (Directory(path.join(folder.path, 'music')).existsSync() &&
          Directory(path.join(folder.path, 'cover')).existsSync() &&
          Directory(path.join(folder.path, 'lyric')).existsSync())
        return folder.path;
      if (folder.parent.path == folder.path) break;
      folder = folder.parent;
    }
  }
  return Directory.current.path;
}

class LibraryModel extends ChangeNotifier {
  final String root;
  final Player player = Player();
  final List<StreamSubscription<dynamic>> watchers = [];
  Catalog? catalog;
  late final LibraryMonitor monitor;
  LibraryStore? store;
  List<SmartLibrary> custom = [];
  int? selectedRule;
  ScanResult? lastScan;
  String query = '', filter = '', sort = '歌名', notice = '';
  bool descending = false, closed = false;
  PlayQueue queue = PlayQueue();
  ListeningRound round = ListeningRound();
  PlaybackStore? playback;
  Map<int, TrackStats> stats = {};
  final pending = <int, TrackStats>{};
  final clock = Stopwatch()..start();
  Timer? checkpointTimer;
  Timer? failureTimer;
  final failedTracks = <int>{};
  bool playRequested = false;
  bool dirty = false, opening = false, muted = false, finished = false;
  double volume = 100;
  int seekTicket = 0;
  final tracksById = <int, Track>{};
  Track? current;
  List<LyricLine> lines = [];
  int request = 0;
  final Map<int, Track> recentEdits = {};
  final Map<String, int> coverVersions = {};
  // 播放器只由窗口创建一次，监控刷新不更换正在播放的资源。
  LibraryModel(this.root) {
    monitor = LibraryMonitor(root, accept, showError);
  }
  // 先在后台建立数据库，再在主隔离区开启独立的轻量编辑连接。
  Future<void> initialize() async {
    watchers.add(player.stream.completed.listen(onComplete));
    watchers.add(player.stream.error.listen(playbackError));
    watchers.add(player.stream.position.listen(onPosition));
    watchers.add(player.stream.playing.listen(onPlaying));
    checkpointTimer = Timer.periodic(const Duration(seconds: 3), checkpoint);
    await monitor.start();
  }

  // 同一次打开可能收到多条解码错误，短暂合并并核对当前请求，避免跳过后续正常歌曲。
  void playbackError(Object error) {
    if (closed || current == null) return;
    final ticket = request;
    failureTimer?.cancel();
    failureTimer = Timer(const Duration(milliseconds: 350), () {
      if (closed || ticket != request || current == null || finished) return;
      // 解码器能继续推进时只提示，不把可恢复的警告当成整首损坏。
      if (player.state.duration > Duration.zero && !player.state.completed) {
        showError(error);
        return;
      }
      skipFailed(error);
    });
  }

  // 跨越连续失效文件时保留尝试集合，直到找到能播放的歌曲或本轮耗尽。
  void skipFailed(Object error) {
    final track = current;
    if (closed || track == null || finished) return;
    failedTracks.add(track.id);
    final id = queue.afterFailure(track.id, failedTracks);
    final next = id == null ? null : find(id);
    if (next == null) {
      finished = true;
      opening = false;
      unawaited(player.stop());
      showError('剩余曲目均无法打开，已停止播放。$error');
      return;
    }
    notice = '已跳过无法打开的《${track.title}》：$error';
    unawaited(play(next, autoplay: playRequested, recovering: true));
  }

  // 所有错误通过非阻塞提示显示，可手动重新扫描。
  void showError(Object error) {
    if (closed) return;
    notice = error.toString();
    notifyListeners();
  }

  // 手动核对项目内媒体文件，复用未变化的标签。
  Future<void> refresh() {
    notice = '';
    return monitor.refresh();
  }

  // 清除受影响的两种封面缩放缓存，其他专辑图片继续复用。
  Future<void> invalidateCover(String file) async {
    // 即使文件路径不变也重建对应的图片组件，避免旧图仍留在活动的图像流中。
    coverVersions[file] = (coverVersions[file] ?? 0) + 1;
    for (final size in [100, 800]) {
      await ResizeImage.resizeIfNeeded(
        size,
        null,
        FileImage(File(path.join(root, file))),
      ).evict();
    }
  }

  // 同步最新的数据库快照。若扫描期间用户保存属性，以事务提交后的最新记录为准。
  Future<void> accept(ScanResult result) async {
    if (closed) return;
    store ??= LibraryStore(root);
    custom = store!.libraries();
    for (final file in result.changed) {
      if (path.split(file).first == 'cover') await invalidateCover(file);
    }
    if (closed) return;
    final next = result.catalog;
    for (final id in recentEdits.keys) {
      final index = next.tracks.indexWhere((song) => song.id == id);
      if (index >= 0) next.tracks[index] = store!.track(id);
    }
    recentEdits.clear();
    catalog = next;
    lastScan = result;
    if (next.warnings.isNotEmpty)
      notice = '${next.warnings.length}首歌曲标签读取异常，已按文件名显示';
    if (selectedRule != null && selected == null) selectedRule = null;
    tracksById
      ..clear()
      ..addEntries(next.tracks.map((song) => MapEntry(song.id, song)));
    int? previous = current?.id;
    final first = playback == null;
    if (first) {
      playback = PlaybackStore(store!.db);
      stats = playback!.history();
      try {
        final saved = playback!.restore();
        if (saved != null) {
          queue = saved.queue;
          previous = saved.id;
          volume = saved.volume;
          muted = saved.muted;
          round = saved.round;
          await player.setVolume(muted ? 0 : volume);
        }
      } catch (error) {
        notice = '无法恢复上次播放：$error';
      }
      if (closed) return;
    }
    // 移除失效项前先找后继，保证删除当前歌曲不会把整条队列重置。
    final index = queue.order.indexOf(previous ?? -1);
    final successor = queue.order
        .skip(index + 1)
        .where(tracksById.containsKey)
        .firstOrNull;
    final oldLength = queue.order.length;
    queue.retain(tracksById.keys.toSet());
    final pruned = queue.order.length != oldLength;
    if (next.tracks.isEmpty) {
      if (current != null) {
        request++;
        current = null;
        lines = [];
        opening = false;
        round = ListeningRound();
        persist();
        await player.stop();
      }
    } else if (!first && previous != null && find(previous) != null) {
      current = find(previous);
      loadLyrics();
      if (pruned) persist();
    } else {
      final resume = previous != null && queue.order.contains(previous);
      final keepPlaying =
          !first &&
          player.state.playing &&
          queue.order.isNotEmpty &&
          (successor != null || queue.mode != PlayMode.sequential);
      if (queue.order.isEmpty)
        queue.replace(next.tracks.map(idOf), next.tracks.first.id);
      final target = resume ? previous : successor ?? queue.order.first;
      await play(
        find(target)!,
        autoplay: keepPlaying,
        resume: resume,
        remember: pruned || !first,
      );
    }
    if (!closed) notifyListeners();
  }

  // 读取选中规则的最新定义，重命名后仍保持同一视图。
  SmartLibrary? get selected {
    for (final rule in custom) {
      if (rule.id == selectedRule) return rule;
    }
    return null;
  }

  // 自定义库与内置分类分开标识，允许同名歌手或同名专辑。
  String get heading => selected?.name ?? (filter.isEmpty ? '全部歌曲' : filter);
  // 修改筛选不影响起播时捕获的队列。
  void choose(String name, {int? rule}) {
    filter = name;
    selectedRule = rule;
    query = '';
    notifyListeners();
  }

  // 保存条件后立即刷新侧栏，编辑或移除时只影响指定规则。
  void commitRule(SmartLibrary library) {
    final id = store!.saveLibrary(library);
    custom = store!.libraries();
    choose('', rule: id);
  }

  // 删除已确认的库视图，不接触歌曲与个人属性。
  void removeRule(int id) {
    store!.removeLibrary(id);
    custom = store!.libraries();
    if (selectedRule == id) {
      choose('');
    } else {
      notifyListeners();
    }
  }

  // 使用数据库ID定位文件，单个文件移动后播放顺序仍然有效。
  Track? find(int id) => tracksById[id];

  // 队列仅保存曲目ID，不持有扫描前的标签副本。
  static int idOf(Track track) => track.id;
  // 读取当前排序字段，列头及筛选使用相同的文本值。
  String sortKey(Track track) => switch (sort) {
    '歌手' => track.artist,
    '专辑' => track.album,
    _ => track.title,
  };
  // 对相同字段按路径稳定排序，避免同名曲目在刷新时交换位置。
  int compare(Track left, Track right) {
    final a = stats[left.id], b = stats[right.id];
    final result = switch (sort) {
      '播放次数' => (a?.plays ?? 0).compareTo(b?.plays ?? 0),
      '累计时长' => (a?.elapsedMs ?? 0).compareTo(b?.elapsedMs ?? 0),
      '最近播放' => (a?.lastPlayed ?? 0).compareTo(b?.lastPlayed ?? 0),
      _ => sortKey(left).compareTo(sortKey(right)),
    };
    return (descending ? -1 : 1) *
        (result == 0 ? left.file.compareTo(right.file) : result);
  }

  // 智能库基于歌手成员或专辑生成，同一首合唱在全部歌曲中仍只有一条。
  List<Track> get visible {
    final result = <Track>[];
    final rule = selected;
    for (final track in catalog?.tracks ?? <Track>[]) {
      if (rule != null && !rule.matches(track)) continue;
      if (filter.isNotEmpty &&
          filter != '专辑 · ${track.album}' &&
          !artistsOf(track.artist).contains(filter))
        continue;
      if (query.isNotEmpty &&
          !keyOf(
            '${track.title} ${track.artist} ${track.album}',
          ).contains(keyOf(query)))
        continue;
      result.add(track);
    }
    return result..sort(compare);
  }

  // 重新载入歌词，不重置播放位置；错误文件只影响相应的歌词视图。
  void loadLyrics() {
    lines = [];
    final file = current?.lyric(catalog!.lyrics).file;
    if (file == null) return;
    try {
      lines = parseLrc(File(path.join(root, file)).readAsStringSync());
    } catch (error) {
      notice = '歌词读取失败：$error';
    }
  }

  // 按实播进度计时，时长跳变不计入收听，保留本轮已累计部分。
  void onPosition(Duration value) {
    final id = current?.id;
    if (closed || opening || finished || id == null || !player.state.playing)
      return;
    final result = round.sample(
      value.inMilliseconds,
      player.state.duration.inMilliseconds,
      clock.elapsedMilliseconds,
      playing: true,
    );
    if (result.elapsed == 0) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final totals in [stats, pending]) {
      final item = totals.putIfAbsent(id, TrackStats.new);
      item.elapsedMs += result.elapsed;
      item.lastPlayed = now;
      if (result.increment) item.plays++;
    }
    dirty = true;
    if (result.increment) {
      flush();
      notifyListeners();
    }
  }

  // 暂停时立即保存，并切断暂停前后的采样基线。
  void onPlaying(bool playing) {
    if (closed || opening) return;
    round.resetPosition(round.positionMs);
    if (!playing) {
      flush();
      notifyListeners();
    }
  }

  // 每三秒提交一次已变更的播放信息，避免每帧写库和刷新列表。
  void checkpoint(Timer timer) {
    if (!dirty || closed) return;
    flush();
    notifyListeners();
  }

  // 显式操作需要马上持久化，避免用户刚切歌就关闭窗口时丢失断点。
  void persist() {
    dirty = true;
    flush();
  }

  // 统计增量与下一次可恢复的断点同时生效，失败后保留增量重试。
  void flush() {
    if (!dirty || closed || playback == null) return;
    try {
      playback!.checkpoint(queue, current?.id, round, volume, muted, pending);
      pending.clear();
      dirty = false;
    } catch (error) {
      showError('保存播放进度失败：$error');
    }
  }

  // 从列表起播时冻结当前筛选和排序，队列点播或自动换曲只切换本轮。
  Future<void> play(
    Track track, {
    bool fromList = false,
    bool autoplay = true,
    bool resume = false,
    bool remember = true,
    bool recovering = false,
  }) async {
    if (closed || find(track.id) == null) return;
    if (fromList) queue.replace(visible.map(idOf), track.id);
    final ticket = ++request;
    failureTimer?.cancel();
    if (!recovering) failedTracks.clear();
    playRequested = autoplay;
    opening = true;
    finished = false;
    if (!resume) round = ListeningRound();
    current = track;
    loadLyrics();
    if (remember) persist();
    notifyListeners();
    try {
      await player.open(
        Media(
          Uri.file(path.join(root, track.file)).toString(),
          start: Duration(milliseconds: round.positionMs),
        ),
        play: autoplay,
      );
    } catch (error) {
      if (ticket == request) skipFailed(error);
    } finally {
      if (ticket == request && !closed) {
        opening = false;
        notifyListeners();
      }
    }
  }

  // 顺序播放到达末尾后按播放键应从头开始，暂停后则继续当前轮。
  Future<void> toggle() async {
    if (current == null || opening) return;
    if (finished) {
      await play(current!);
      return;
    }
    playRequested = !player.state.playing;
    await player.playOrPause();
  }

  // 歌词与进度条共用跳转入口，连续拖动时只接受最后一次跳转的完成通知。
  Future<void> seek(Duration position) async {
    if (closed || opening || current == null) return;
    final target = position.inMilliseconds.clamp(
      0,
      player.state.duration.inMilliseconds,
    );
    if (finished) {
      round = ListeningRound(positionMs: target);
      await play(current!, resume: true, autoplay: false);
      return;
    }
    final song = request, ticket = ++seekTicket;
    round.resetPosition(target);
    try {
      await player.seek(Duration(milliseconds: target));
      if (!closed && song == request && ticket == seekTicket) {
        round.resetPosition(target);
        persist();
      }
    } catch (error) {
      showError(error);
    }
  }

  // 自然结束按模式决定下一首，空音频不自动重复打开。
  void onComplete(bool completed) {
    if (!completed ||
        closed ||
        opening ||
        finished ||
        current == null ||
        !player.state.completed)
      return;
    if (player.state.duration > Duration.zero) {
      move(1, natural: true);
    } else {
      skipFailed('音频时长无效');
    }
  }

  // 手动切歌越过单曲循环，顺序模式自然到达队尾则停在最后一首。
  void move(int delta, {bool natural = false}) {
    final id = current?.id;
    if (id == null) return;
    final target = queue.step(id, delta, natural: natural);
    if (target == null) {
      finished = true;
      round = ListeningRound();
      persist();
      notifyListeners();
    } else {
      final song = find(target);
      if (song != null) unawaited(play(song));
    }
  }

  // 模式切换保持当前歌曲和进度不变。
  void changeMode(PlayMode mode) {
    if (current == null) return;
    queue.changeMode(mode, current!.id);
    queueChanged();
  }

  // 插播或追加当前浏览库中的歌曲，不改变正在听的库快照。
  void enqueue(int id, {required bool next}) {
    if (current == null || find(id) == null) return;
    queue.enqueue(id, current!.id, next: next);
    queueChanged();
  }

  // 仅调整队列的展示和实际播放次序，当前曲目仍以ID定位。
  void reorder(int from, int to) {
    queue.reorder(from, to);
    queueChanged();
  }

  // 当前曲目必须留在队列内，移出其他曲目不会触及磁盘。
  void removeQueued(int id) {
    if (id == current?.id) return;
    queue.remove(id);
    queueChanged();
  }

  // 保留正在收听的一首，清空其余待播放内容。
  void keepCurrent() {
    if (current == null) return;
    queue.replace([current!.id], current!.id);
    queueChanged();
  }

  // 队列变动即时落盘，保持队列弹窗和主界面一致。
  void queueChanged() {
    persist();
    notifyListeners();
  }

  // 静音不覆盖之前的音量，主动拖动滑块时取消静音。
  Future<void> setVolume(double value, {bool silence = false}) async {
    muted = silence;
    volume = value.clamp(0, 100);
    dirty = true;
    notifyListeners();
    await player.setVolume(muted ? 0 : volume);
  }

  // 静音按钮单独保存开关，便于下次启动还原。
  void toggleMute() {
    unawaited(setVolume(volume, silence: !muted));
    flush();
  }

  // 评分或编辑只修改一条数据库记录，保存后局部刷新动态规则和歌词。
  void save(
    Track track, {
    String? title,
    String? artist,
    String? album,
    String? cover,
    String? lyric,
    int? rating,
  }) {
    try {
      final index = catalog!.tracks.indexWhere((song) => song.id == track.id);
      if (index < 0) throw StateError('歌曲已从项目移出');
      if (rating != null) {
        store!.rate(track.id, rating);
      } else {
        store!.edit(track.id, title!, artist!, album!, cover, lyric);
      }
      final updated = store!.track(track.id);
      catalog!.tracks[index] = updated;
      if (monitor.busy) recentEdits[track.id] = updated;
      if (current?.id == track.id) {
        current = updated;
        loadLyrics();
      }
      notifyListeners();
    } catch (error) {
      showError(error);
    }
  }

  // 先停止事件投递，再关闭编辑连接和播放设备。
  @override
  void dispose() {
    checkpointTimer?.cancel();
    failureTimer?.cancel();
    flush();
    closed = true;
    unawaited(monitor.close());
    for (final subscription in watchers) {
      subscription.cancel();
    }
    store?.close();
    player.dispose();
    super.dispose();
  }
}
