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
  List<int> queue = [];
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
    watchers.add(player.stream.error.listen(showError));
    await monitor.start();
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
    if (current != null) {
      final updated = find(current!.id);
      if (updated != null) {
        current = updated;
        loadLyrics();
      } else {
        // 文件已离开项目时取消播放器原有指向，避免继续显示失效路径。
        current = null;
        lines = [];
        request++;
        await player.stop();
      }
    }
    if (closed) return;
    if (current == null && next.tracks.isNotEmpty) {
      queue = next.tracks.map(idOf).toList();
      await play(next.tracks.first, autoplay: false);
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
  Track? find(int id) {
    for (final track in catalog!.tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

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
    final result = sortKey(left).compareTo(sortKey(right));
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

  // 从列表起播时生成快照，自动换曲不更改这个快照。
  Future<void> play(
    Track track, {
    bool fromList = false,
    bool autoplay = true,
  }) async {
    if (fromList) queue = visible.map(idOf).toList();
    final ticket = ++request;
    current = track;
    loadLyrics();
    notifyListeners();
    try {
      await player.open(
        Media(Uri.file(path.join(root, track.file)).toString()),
        play: autoplay,
      );
      if (ticket == request && !closed) notifyListeners();
    } catch (error) {
      showError(error);
    }
  }

  // 自然结束时在末尾停止，避免空队列或失效路径导致无限重试。
  void onComplete(bool completed) {
    if (completed && !closed) move(1, natural: true);
  }

  // 手动上一首和下一首可循环，遇到失效曲目最多遍历一轮。
  void move(int delta, {bool natural = false}) {
    final index = queue.indexOf(current?.id ?? -1);
    for (int step = 1; step <= queue.length; step++) {
      if (natural && index + step >= queue.length) return;
      final track = find(queue[(index + step * delta) % queue.length]);
      if (track != null) {
        unawaited(play(track));
        return;
      }
    }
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
