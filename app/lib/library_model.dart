// 文件名：library_model.dart。功能：维护媒体库索引、播放顺序和可编辑信息。用途：分离Windows界面、文件监控及播放器生命周期。
import 'dart:async';
import 'dart:convert';
import 'package:flutter/painting.dart';
import 'library_monitor.dart';
import 'database_backup.dart';
import 'library_store.dart';
import 'smart_library.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' show Media, Player, Playlist;
import 'audio_engine.dart';
import 'crossfade.dart';
import 'package:path/path.dart' as path;

import 'catalog.dart';
import 'collections.dart';
import 'listening.dart';
import 'table_settings.dart';
import 'tag_write.dart';
import 'lyrics.dart';
import 'lyric_workshop.dart';
import 'playback.dart';
import 'playback_store.dart';
import 'playback_journal.dart';
import 'playback_tools.dart';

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
  Player player = Player();
  final _positions = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  // 常驻桌面组件只订阅稳定的播放时钟，不持有某一台会被替换的播放器。
  Stream<Duration> get positionEvents => _positions.stream;
  // 预载的暂停和旧歌曲的结束均不作用于系统媒体按键或频谱。
  Stream<bool> get playingEvents => _playing.stream;
  late final AudioEngine audio;
  Media? prepared;
  int? preparedId;
  Future<void> preparing = Future.value();
  bool changingPlayback = false;
  final List<StreamSubscription<dynamic>> watchers = [];
  Catalog? catalog;
  late final LibraryMonitor monitor;
  LibraryStore? store;
  List<SmartLibrary> custom = [];
  SmartLibrary? temporaryFilter;
  // 所有规则共享同一时刻的收藏、统计和资源索引。
  RuleContext get ruleContext => RuleContext(
    catalog: catalog,
    stats: stats,
    favorites: collections?.favorites ?? const {},
  );
  // 临时筛选只作用于浏览范围，队列仍使用起播快照。
  void applyFilter(SmartLibrary? rule) {
    temporaryFilter = rule;
    notifyListeners();
  }

  int? selectedRule, playlistId;
  CollectionView view = CollectionView.library;
  Collections? collections;
  final hours = HourlyChanges();
  // 歌单按稳定编号定位，重命名不影响选择或布局。
  SongList? get playlist => collections?.lists[playlistId];
  // 隐藏只影响常规浏览，个人歌单仍能播放其指定的具体文件。
  bool folded(Track track) => collections?.hidden(track, tracksById) ?? false;
  // 根据当前可见文件计算侧栏数量，避免离线成员计入可播放曲目。
  List<Track> get libraryTracks => _library ??= List.unmodifiable(
    tracksById.values.where((song) => !folded(song)),
  );
  List<Track>? _library;
  List<Track>? _visible;
  Object? _viewKey;
  final _searchIndex = <Track, String>{};

  // 只在歌曲、规则依赖或收藏关系变动时使缓存失效。播放进度和窗口通知不需要重新排序。
  void invalidateLibrary() {
    _library = null;
    _visible = null;
    _searchIndex.clear();
  }

  // 把收藏与歌单事务的失败显示在主窗口，成功后同步所有使用同一模型的视图。
  bool changeCollection(void Function(Collections) action) {
    final saved = collections;
    if (saved == null || closed || restoring) return false;
    try {
      action(saved);
      invalidateLibrary();
      if (view == CollectionView.playlist && playlist == null) {
        choose('');
      } else {
        notifyListeners();
      }
      return true;
    } catch (error) {
      showError('曲库整理失败：$error');
      return false;
    }
  }

  // 将重名校验异常交给输入弹窗，让用户保留当前输入重新编辑。
  int savePlaylistName(String name, {int? id}) {
    final target = collections!.saveName(name, id: id);
    notifyListeners();
    return target;
  }

  // 收藏不改写歌曲元数据，取消喜欢也保留原来的星级。
  void toggleFavorite(int id) {
    changeCollection(
      (saved) => saved.like([id], !saved.favorites.containsKey(id)),
    );
  }

  // 只有在完整歌单的自定义顺序下才能把行号映射回持久化顺序。
  bool get canReorder =>
      playlist != null &&
      temporaryFilter == null &&
      query.isEmpty &&
      !table.grouped &&
      sort == '默认顺序';
  // 恢复视图的时间顺序或歌单顺序，保留用户自定义列。
  void restoreOrder() {
    table.grouped = false;
    sort = '默认顺序';
    descending = false;
    saveView();
  }

  ScanResult? lastScan;
  String query = '', filter = '', notice = '';
  bool closed = false, writing = false, dark = true;
  // 恢复提交后，旧播放器在销毁期间不得再用旧队列覆盖快照。
  bool restoring = false;
  bool waitingForWrite = false;
  TableSettings table = TableSettings();
  // 自定义库以稳定主键区分，重命名不丢失原有视图。
  String get scope => view == CollectionView.playlist
      ? 'playlist:$playlistId'
      : view != CollectionView.library
      ? 'collection:${view.name}'
      : selectedRule == null
      ? 'view:$filter'
      : 'rule:$selectedRule';
  // 排序字段始终来自正在浏览的媒体库。
  String get sort => table.sort;
  // 保留现有外部排序接口，实际值由当前视图持有。
  set sort(String key) => table.sort = key;
  // 排序方向与列设置共同持久化。
  bool get descending => table.descending;
  // 切换升降序不重建队列。
  set descending(bool reverse) => table.descending = reverse;
  // 改动列或排序后即时保存，失败时保留界面的当前值。
  void saveView() {
    try {
      if (store != null) table.save(store!.db, scope);
    } catch (error) {
      showError(error);
    }
    notifyListeners();
  }

  // 主题按整个项目保存，不因切换媒体库改变。
  void toggleTheme() {
    dark = !dark;
    try {
      store?.db.execute(
        "INSERT OR REPLACE INTO view_settings VALUES('theme',?)",
        [dark ? 'dark' : 'light'],
      );
    } catch (error) {
      showError(error);
    }
    notifyListeners();
  }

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
  final practice = PracticeLoop();
  late final PlaybackJournal journal;
  List<PlaybackMark> marks = const [];
  StopPlan? stopPlan;
  Timer? _sleepTicker, _repeatTimer;
  int _loopTicket = 0;
  bool _rewinding = false;
  int _sleepWindow = 5000;

  // 不对普通顺序播放引入额外队列。启用片段或到点停止时让原生预载遵守相同边界。
  int? get nextForPlayback {
    final id = current?.id;
    if (id == null || practice.segment != null) return null;
    final plan = stopPlan;
    if (plan != null && plan.deadline == null) return plan.next(queue, id);
    return audio.settings.mode == TransitionMode.gapless ||
            audio.settings.mode == TransitionMode.crossfade
        ? queue.previewNext(id)
        : queue.peek(id);
  }

  // 切歌时按稳定编号重载，书签列表不会在播放进度更新时反复查询。
  void refreshMarks() {
    marks = current == null ? const [] : journal.marks(current!.id);
  }

  // 在主连接上写入后刷新播放栏和工具面板，失败时保留已有标记。
  void editMarks(void Function(PlaybackJournal, int) edit) {
    if (current == null || closed || restoring) return;
    try {
      edit(journal, current!.id);
      refreshMarks();
      notifyListeners();
    } catch (error) {
      showError('书签保存失败：$error');
    }
  }

  // 使尚未到期的间隔和异步跳转失效，防止手动切歌、暂停或关闭后突然恢复播放。
  void _interruptRepeat() {
    _loopTicket++;
    _repeatTimer?.cancel();
    _repeatTimer = null;
    _rewinding = false;
  }

  // 单独设A点用于跨多行选段。取消循环保持当前进度，等待期间取消则留在暂停状态。
  void clearLoop({int? anchor}) {
    _interruptRepeat();
    practice.reset(start: anchor);
    prepareNext();
    notifyListeners();
  }

  // 从片段起点开始播放。按歌曲边界停止和片段循环互斥，墙钟倒计时可与练习并用。
  Future<void> startLoop(Segment range) async {
    if (opening || current == null || closed) return;
    if (!PracticeLoop.valid(range, player.state.duration.inMilliseconds)) {
      showError('请先选起点，终点需至少晚0.2秒且不超过歌曲时长');
      return;
    }
    _interruptRepeat();
    if (stopPlan != null && stopPlan!.deadline == null) setStop(null);
    audio.cancelOverlap();
    practice.reset(range: range);
    prepareNext();
    await _returnToStart(false);
  }

  // 复用普通跳转的统计基线。曲尾已卸载的音频按原轮次重开，不能让一段复读增加多次播放次数。
  Future<void> _returnToStart(bool wait) async {
    final range = practice.segment!;
    final ticket = ++_loopTicket;
    _rewinding = true;
    notifyListeners();
    try {
      if (wait && player.state.playing) await player.pause();
      if (closed || ticket != _loopTicket) return;
      if (player.state.completed || finished) {
        round.resetPosition(range.start);
        await play(current!, autoplay: false, resume: true);
      } else {
        await seek(Duration(milliseconds: range.start), internal: true);
      }
      if (closed || ticket != _loopTicket) return;
      _rewinding = false;
      playRequested = true;
      if (wait) {
        _repeatTimer = Timer(Duration(seconds: practice.intervalSeconds), () {
          if (closed || ticket != _loopTicket) return;
          _repeatTimer = null;
          unawaited(player.play());
          notifyListeners();
        });
      } else if (!player.state.playing) {
        await player.play();
      }
      if (!closed && ticket == _loopTicket) notifyListeners();
    } catch (error) {
      if (!closed && ticket == _loopTicket) {
        clearLoop();
        showError('片段播放失败：$error');
      }
    }
  }

  // 进度和自然结束可能连续到达，同一边界只消费一次。
  bool _handleLoopEnd() {
    if (_rewinding || _repeatTimer != null) return true;
    if (practice.segment == null) return false;
    if (!practice.repeat()) {
      clearLoop();
      return false;
    }
    unawaited(_returnToStart(practice.intervalSeconds > 0));
    return true;
  }

  // 按实际倍率估算剩余时间。非末曲不提前淡出，倒计时在暂停期间仍继续。
  int? get remainingMs {
    final plan = stopPlan;
    if (plan == null) return null;
    if (plan.deadline != null)
      return plan.deadline!
          .difference(DateTime.now())
          .inMilliseconds
          .clamp(0, 86400000);
    if (nextForPlayback != null ||
        opening ||
        player.state.duration <= Duration.zero)
      return null;
    return ((player.state.duration - player.state.position).inMilliseconds /
            player.state.rate)
        .round()
        .clamp(0, 0x7fffffff);
  }

  // 用独立音量因子平滑衰减，取消后不覆盖用户原本的音量或静音选择。
  void _updateSleepGain() {
    final plan = stopPlan;
    final window = plan?.deadline == null
        ? (player.state.duration.inMilliseconds / player.state.rate)
              .round()
              .clamp(1, 5000)
        : _sleepWindow;
    final gain = plan?.gain(remainingMs, window) ?? 1.0;
    if (gain != audio.sleepGain) {
      audio.sleepGain = gain;
      unawaited(audio.output());
    }
  }

  // 仅倒计时需要定时器，歌曲与队列结束由原生完成事件处理。
  void setStop(StopPlan? plan) {
    _sleepTicker?.cancel();
    stopPlan = plan;
    if (plan != null && plan.deadline == null) {
      _interruptRepeat();
      practice.reset();
    }
    if (plan?.deadline != null) {
      _sleepWindow = remainingMs!.clamp(1, 5000);
      _sleepTicker = Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (remainingMs == 0) {
          unawaited(_expireTimer());
        } else {
          _updateSleepGain();
        }
      });
    }
    _updateSleepGain();
    prepareNext();
    notifyListeners();
  }

  // 到点保留断点并取消待恢复的循环。等正在打开的音频就绪，避免异步打开覆盖暂停。
  Future<void> _expireTimer() async {
    _sleepTicker?.cancel();
    final plan = stopPlan;
    _interruptRepeat();
    practice.reset();
    playRequested = false;
    while (opening && !closed && stopPlan == plan) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    if (closed || stopPlan != plan) return;
    await player.pause();
    if (closed || stopPlan != plan) return;
    setStop(null);
    persist();
  }

  // 新一轮清除旧片段和待恢复任务。重新加载标签或曲尾回绕时仍使用原来的实听轮次。
  void _newRound() {
    _interruptRepeat();
    practice.reset();
    journal.nextRound();
    if (stopPlan?.deadline == null) audio.sleepGain = 1;
  }

  final tracksById = <int, Track>{};
  Track? current;
  List<LyricLine> lines = [];
  int request = 0;
  final Map<int, Track> recentEdits = {};
  final Map<String, int> coverVersions = {};
  // 播放器只由窗口创建一次，监控刷新不更换正在播放的资源。
  LibraryModel(this.root, {String? libraryPath}) {
    audio = AudioEngine(
      player,
      root,
      showError,
      prepareNext,
      libraryPath: libraryPath,
    );
    monitor = LibraryMonitor(root, accept, showError);
    audio.onDisconnect = () {
      _interruptRepeat();
      playRequested = false;
      audio.resetFade();
    };
  }
  // 交叉淡化时一次性转移所有事件监听，尾音结束不能推进新歌曲的队列。
  void _listenToPlayer() {
    for (final watcher in watchers) {
      unawaited(watcher.cancel());
    }
    watchers.clear();
    watchers.add(player.stream.playlist.listen(advancePrepared));
    watchers.add(player.stream.duration.listen(durationChanged));
    watchers.add(player.stream.completed.listen(onComplete));
    watchers.add(player.stream.error.listen(playbackError));
    watchers.add(
      player.stream.position.listen((time) {
        _positions.add(time);
        onPosition(time);
      }),
    );
    watchers.add(
      player.stream.playing.listen((playing) {
        _playing.add(playing);
        onPlaying(playing);
      }),
    );
  }

  // 先在后台建立数据库，再在主隔离区开启独立的轻量编辑连接。
  Future<void> initialize() async {
    _listenToPlayer();
    checkpointTimer = Timer.periodic(const Duration(seconds: 3), checkpoint);
    final warning = await compute(protectStartup, root);
    if (closed) return;
    await monitor.start();
    if (!closed && warning != null && notice.isEmpty) showError(warning);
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
    if (store == null) {
      store = LibraryStore(root);
      collections = Collections(store!.db);
      table = TableSettings.load(store!.db, scope);
      dark =
          store!.db
              .select(
                "SELECT preferences FROM view_settings WHERE scope='theme'",
              )
              .firstOrNull?['preferences'] !=
          'light';
    }
    custom = store!.libraries();
    for (final file in result.changed) {
      if (path.split(file).first == 'cover') await invalidateCover(file);
    }
    if (closed) return;
    final next = result.catalog;
    if (recentEdits.isNotEmpty) {
      for (final (index, track) in next.tracks.indexed) {
        if (recentEdits.containsKey(track.id))
          next.tracks[index] = store!.track(track.id);
      }
    }
    recentEdits.clear();
    invalidateLibrary();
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
      journal = PlaybackJournal(store!.db);
      stats = playback!.history();
      try {
        final saved = playback!.restore();
        if (saved != null) {
          queue = saved.queue;
          previous = saved.id;
          volume = saved.volume;
          muted = saved.muted;
          round = saved.round;
          audio.baseVolume = muted ? 0 : volume;
        }
      } catch (error) {
        notice = '无法恢复上次播放：$error';
      }
      if (closed) return;
      await audio.load(store!.db);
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
        audio.cancelOverlap();
        _newRound();
        marks = const [];
        setStop(null);
        forgetPrepared();
        audio.select(null);
        lines = [];
        opening = false;
        round = ListeningRound();
        persist();
        await player.stop();
      }
    } else if (!first && previous != null && find(previous) != null) {
      current = find(previous);
      if (current?.digest != audio.song?.digest) {
        audio.select(current);
        await audio.output();
      }
      prepareNext();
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
  String get heading =>
      playlist?.name ??
      selected?.name ??
      (filter.isEmpty ? view.title : filter);
  // 修改筛选不影响起播时捕获的队列。
  void choose(
    String name, {
    int? rule,
    CollectionView section = CollectionView.library,
    int? list,
  }) {
    view = section;
    playlistId = list;
    filter = name;
    selectedRule = rule;
    temporaryFilter = null;
    query = '';
    if (store != null) table = TableSettings.load(store!.db, scope);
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
    '格式' => path.extension(track.file).toLowerCase(),
    '歌词' => track.lyric(catalog!.lyrics).reason,
    '封面' => track.cover(catalog!.covers).reason,
    _ => track.value(fieldKey(sort)),
  };
  // 对相同字段按路径稳定排序，避免同名曲目在刷新时交换位置。
  int compare(Track left, Track right) {
    if (table.grouped) {
      final group = left.album.compareTo(right.album);
      if (group != 0) return sort == '专辑' && descending ? -group : group;
    }
    final a = stats[left.id], b = stats[right.id];
    final result = switch (sort) {
      '播放次数' => (a?.plays ?? 0).compareTo(b?.plays ?? 0),
      '累计时长' => (a?.elapsedMs ?? 0).compareTo(b?.elapsedMs ?? 0),
      '最近播放' => (a?.lastPlayed ?? 0).compareTo(b?.lastPlayed ?? 0),
      '评分' => left.rating.compareTo(right.rating),
      '文件大小' => left.bytes.compareTo(right.bytes),
      _ when numberFields.containsKey(sort) => numberValue(
        left,
      ).compareTo(numberValue(right)),
      _ => sortKey(left).compareTo(sortKey(right)),
    };
    return (descending ? -1 : 1) *
        (result == 0 ? left.file.compareTo(right.file) : result);
  }

  // 音轨等字段按实际数值排序，忽略总数后缀。
  int numberValue(Track song) =>
      int.tryParse(
        song.value(numberFields[sort]!).split('/').first.split('-').first,
      ) ??
      0;
  // 智能库基于歌手成员或专辑生成，同一首合唱在全部歌曲中仍只有一条。
  List<Track> get visible {
    final key = (
      scope,
      filter,
      selected,
      temporaryFilter,
      query,
      sort,
      descending,
      table.grouped,
    );
    if (_visible != null && key == _viewKey) return _visible!;
    _viewKey = key;
    _visible = null;
    return _visible = List.unmodifiable(filteredSongs());
  }

  // 对查询词只标准化一次，后续输入复用歌曲的搜索文本。
  List<Track> filteredSongs({bool ignoreTemporary = false}) {
    final needle = keyOf(query);
    final context = ruleContext;
    final extra = ignoreTemporary ? null : temporaryFilter;
    final result = <Track>[];
    final rule = selected;
    final source = view == CollectionView.playlist
        ? (playlist?.ids ?? <int>[]).map(find).whereType<Track>()
        : tracksById.values;
    for (final track in source) {
      if (view == CollectionView.library && folded(track)) continue;
      if (view == CollectionView.favorites &&
          collections?.favorites.containsKey(track.id) != true)
        continue;
      if (view == CollectionView.recent &&
          (stats[track.id]?.lastPlayed ?? 0) == 0)
        continue;
      if (rule != null && !rule.matches(track, context)) continue;
      if (extra != null && !extra.matches(track, context)) continue;
      if (filter.isNotEmpty &&
          filter != '专辑 · ${track.album}' &&
          !artistsOf(track.artist).contains(filter))
        continue;
      if (needle.isNotEmpty &&
          !_searchIndex
              .putIfAbsent(
                track,
                () => keyOf('${track.title} ${track.artist} ${track.album}'),
              )
              .contains(needle))
        continue;
      result.add(track);
    }
    if (sort == '默认顺序' && !table.grouped) {
      // 曲库编号按首次插入递增；文件改名仍保留同一编号，不把修改时间误作加入时间。
      if (view == CollectionView.playlist) return result;
      // 相同时间戳按稳定编号打破平局，避免批量操作后列表闪动。
      int rank(Track song) => switch (view) {
        CollectionView.recent => stats[song.id]?.lastPlayed ?? 0,
        CollectionView.favorites => collections!.favorites[song.id] ?? 0,
        _ => song.id,
      };
      return result..sort((a, b) {
        final order = rank(b).compareTo(rank(a));
        return order != 0 ? order : b.id.compareTo(a.id);
      });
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
    final length = player.state.duration.inMilliseconds;
    if (_rewinding || _repeatTimer != null) return;
    if (stopPlan != null) _updateSleepGain();
    final range = practice.segment;
    if (range == null) audio.fadeTail(length - value.inMilliseconds, length);
    final result = round.sample(
      value.inMilliseconds,
      player.state.duration.inMilliseconds,
      clock.elapsedMilliseconds,
      playing: true,
      rate: player.state.rate,
    );
    if (range != null && value.inMilliseconds >= range.end) _handleLoopEnd();
    if (result.elapsed == 0) return;
    final end = DateTime.now();
    hours.record(id, end, result.elapsed, result.increment);
    final now = end.millisecondsSinceEpoch;
    journal.record(id, now, result.elapsed);
    for (final totals in [stats, pending]) {
      final item = totals.putIfAbsent(id, TrackStats.new);
      item.elapsedMs += result.elapsed;
      item.lastPlayed = now;
      if (result.increment) item.plays++;
    }
    if (result.increment ||
        view == CollectionView.recent ||
        const {'播放次数', '累计时长', '最近播放'}.contains(sort))
      _visible = null;
    dirty = true;
    if (result.increment) {
      flush();
      notifyListeners();
    }
    if (audio.settings.mode == TransitionMode.crossfade &&
        range == null &&
        !writing &&
        !restoring) {
      _crossfade(length, value.inMilliseconds);
    }
  }

  // 按墙钟时间预载后继，首尾短曲各自最多覆盖一半。若后继尚未就绪，保留正常换曲路径。
  void _crossfade(int length, int position) {
    final mix = audio.overlap;
    if (mix.outgoing != null || length <= 0 || position >= length) return;
    final rate = audio.settings.rate;
    final window = overlapLength(audio.settings.crossfadeMs, length, rate);
    final left = ((length - position) / rate).round();
    if (left > window + 2500 || left < 100 || window < 200) return;
    final id = nextForPlayback;
    final song = id == null ? null : find(id);
    if (song == null || song.id == current?.id) return;
    final filename = path.join(root, song.file);
    if (mix.target != id || mix.file != filename) {
      unawaited(
        mix.preload(
          song.id,
          filename,
          (candidate) => audio.configure(candidate, standby: true),
        ),
      );
      return;
    }
    final ready = mix.ready;
    if (ready == null ||
        left > overlapLength(window, ready.state.duration.inMilliseconds, rate))
      return;
    final incoming = mix.take();
    audio.adopt(incoming, left);
    player = incoming;
    _listenToPlayer();
    _acceptPrepared(song);
    unawaited(
      incoming.play().catchError((Object error) {
        if (!closed && player == incoming) playbackError(error);
      }),
    );
  }

  // 暂停时立即保存，并切断暂停前后的采样基线。
  void onPlaying(bool playing) {
    if (closed || opening) return;
    round.resetPosition(round.positionMs);
    if (playing) audio.refreshOutput();
    if (!playing) {
      audio.cancelOverlap();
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
    if (!dirty || closed || restoring || playback == null) return;
    try {
      playback!.checkpoint(
        queue,
        current?.id,
        round,
        volume,
        muted,
        pending,
        hours,
        journal,
      );
      hours.entries.clear();
      pending.clear();
      dirty = false;
    } catch (error) {
      showError('保存播放进度失败：$error');
    }
  }

  // 打开新文件时旧的预载引用失效，随后到达的播放列表事件不得覆盖新选择。
  void forgetPrepared() {
    prepared = null;
    preparedId = null;
  }

  // 音频成功解码后才预载后继，避免损坏文件在循环模式下连续尝试。
  void durationChanged(Duration duration) {
    // 暂停预载时可能没有新的进度事件，仍应立刻显示时长并允许选择片段。
    if (!closed && !player.state.playing && duration > Duration.zero)
      notifyListeners();
    if (duration > Duration.zero && !opening) prepareNext();
  }

  // 每次最多向原生列表追加一首。串行处理增删，避免重排队列时删错正在播放的项目。
  void prepareNext() {
    if (closed || opening || finished || current == null) return;
    if (audio.overlap.target != null &&
        (writing || audio.overlap.target != nextForPlayback)) {
      audio.cancelOverlap();
    }
    if (prepared == null &&
        audio.settings.mode != TransitionMode.gapless &&
        player.state.playlist.medias.length < 2)
      return;
    final ticket = request;
    preparing = preparing
        .then((_) async {
          if (closed ||
              ticket != request ||
              opening ||
              finished ||
              current == null)
            return;
          final list = player.state.playlist;
          if (list.index == 1) {
            if (prepared != null) return;
            await player.remove(0);
          }
          if (closed ||
              ticket != request ||
              opening ||
              finished ||
              current == null)
            return;
          final id = audio.settings.mode == TransitionMode.gapless && !writing
              ? nextForPlayback
              : null;
          final song = id == null ? null : find(id);
          final uri = song == null
              ? null
              : Uri.file(path.join(root, song.file)).toString();
          if (prepared != null) {
            if (preparedId == id && prepared!.extras?['file'] == song?.file)
              return;
            forgetPrepared();
            if (player.state.playlist.medias.length > 1) await player.remove(1);
          }
          if (closed ||
              ticket != request ||
              writing ||
              uri == null ||
              song == null ||
              player.state.duration <= Duration.zero ||
              player.state.completed ||
              finished)
            return;
          preparedId = song.id;
          prepared = Media(
            uri,
            start: Duration.zero,
            extras: {'file': song.file},
          );
          await player.add(prepared!);
        })
        .catchError((Object error) {
          if (!closed && ticket == request) {
            forgetPrepared();
            showError('预载失败，改用普通切歌：$error');
          }
        });
  }

  // 原生播放器已经推进到下一项，直接切换曲目信息和收听轮次，不再次打开文件或中断输出。
  void advancePrepared(Playlist playlist) {
    if (closed ||
        opening ||
        finished ||
        prepared == null ||
        playlist.index != 1 ||
        playlist.medias.length < 2 ||
        !identical(playlist.medias[1], prepared))
      return;
    final song = find(preparedId!);
    forgetPrepared();
    if (song == null || current == null || nextForPlayback != song.id) {
      move(1, natural: true);
      return;
    }
    _acceptPrepared(song);
  }

  // 无缝和交叉淡化共用曲目信息切换，重叠时间只记在已接管的新一首上。
  void _acceptPrepared(Track song) {
    queue.acceptNext(current!.id, song.id);
    request++;
    failureTimer?.cancel();
    failedTracks.clear();
    current = song;
    _newRound();
    refreshMarks();
    round = ListeningRound();
    audio.resetFade();
    audio.select(song);
    unawaited(audio.output());
    loadLyrics();
    persist();
    notifyListeners();
    prepareNext();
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
    audio.cancelOverlap();
    if (!resume) _newRound();
    if (fromList) queue.replace(visible.map(idOf), track.id);
    final ticket = ++request;
    final fade = audio.settings.mode == TransitionMode.fade && autoplay;
    final fadeOut =
        fade && player.state.playing && current != null && !recovering;
    forgetPrepared();
    changingPlayback = false;
    failureTimer?.cancel();
    if (fadeOut) {
      opening = true;
      await audio.ramp(0);
      if (closed || ticket != request) return;
    }
    audio.resetFade(silent: fade);
    if (!recovering) failedTracks.clear();
    playRequested = autoplay;
    opening = true;
    finished = false;
    if (!resume) round = ListeningRound();
    current = track;
    refreshMarks();
    audio.select(track);
    loadLyrics();
    if (remember) persist();
    notifyListeners();
    try {
      await audio.output();
      if (ticket != request || closed) return;
      await player.open(
        Media(
          Uri.file(path.join(root, track.file)).toString(),
          start: Duration(milliseconds: round.positionMs),
        ),
        play: autoplay,
      );
      if (ticket == request && !closed && fade) unawaited(audio.ramp(1));
    } catch (error) {
      if (ticket == request) skipFailed(error);
    } finally {
      if (ticket == request && !closed) {
        opening = false;
        prepareNext();
        notifyListeners();
      }
    }
  }

  // 顺序播放到达末尾后按播放键应从头开始，暂停后则继续当前轮。
  Future<void> toggle() async {
    if (current == null || opening) return;
    if (_repeatTimer != null || _rewinding) _interruptRepeat();
    if (finished) {
      await play(current!);
      return;
    }
    if (changingPlayback) return;
    playRequested = !player.state.playing;
    if (audio.settings.mode != TransitionMode.fade) {
      await player.playOrPause();
      return;
    }
    final ticket = request;
    changingPlayback = true;
    try {
      if (playRequested) {
        audio.resetFade(silent: true);
        await audio.output();
        if (closed || ticket != request) return;
        await player.play();
        if (!closed && ticket == request) await audio.ramp(1);
      } else {
        if (await audio.ramp(0) && !closed && ticket == request)
          await player.pause();
      }
    } finally {
      if (ticket == request) changingPlayback = false;
    }
  }

  // 歌词与进度条共用跳转入口，连续拖动时只接受最后一次跳转的完成通知。
  Future<void> seek(Duration position, {bool internal = false}) async {
    if (closed || opening || current == null) return;
    audio.cancelOverlap();
    final target = position.inMilliseconds.clamp(
      0,
      player.state.duration.inMilliseconds,
    );
    if (!internal) {
      _interruptRepeat();
      final range = practice.segment;
      if (range != null && (target < range.start || target >= range.end))
        clearLoop();
    }
    if (finished) {
      journal.nextRound();
      round = ListeningRound(positionMs: target);
      await play(current!, resume: true, autoplay: false);
      return;
    }
    final song = request, ticket = ++seekTicket;
    audio.resetFade();
    await audio.output();
    if (closed || song != request || ticket != seekTicket) return;
    round.resetPosition(target);
    try {
      await player.seek(Duration(milliseconds: target));
      if (!closed && song == request && ticket == seekTicket) {
        round.resetPosition(target);
        persist();
        // 暂停时可能不会再收到进度流事件，主动刷新已确认的歌词行。
        if (!player.state.playing) notifyListeners();
      }
    } catch (error) {
      if (internal) rethrow;
      showError(error);
    }
  }

  // 自然结束按模式决定下一首，空音频不自动重复打开。
  void onComplete(bool completed) {
    if (!completed || closed) return;
    if (prepared != null) {
      // libmpv先报告当前文件结束，随后才发送原生列表推进事件。
      // 仅在未发生交接且播放器仍停在末尾时回退，避免重复打开下一首。
      final ticket = request;
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (!closed && ticket == request && player.state.completed)
          finishTrack();
      });
      return;
    }
    finishTrack();
  }

  // 正常队尾、无法预载以及普通播放都通过同一路径完成自然换曲。
  void finishTrack() {
    if (closed ||
        opening ||
        finished ||
        current == null ||
        !player.state.completed)
      return;
    // 写回期间不能让自动切歌重新占用即将替换的下一首。
    if (writing) {
      waitingForWrite = true;
      return;
    }
    if (player.state.duration > Duration.zero) {
      if (_handleLoopEnd()) return;
      move(1, natural: true);
    } else {
      skipFailed('音频时长无效');
    }
  }

  // 手动切歌越过单曲循环，顺序模式自然到达队尾则停在最后一首。
  void move(int delta, {bool natural = false}) {
    final id = current?.id;
    if (id == null) return;
    final boundary = natural && stopPlan != null && stopPlan!.deadline == null;
    final target = boundary
        ? nextForPlayback
        : queue.step(id, delta, natural: natural);
    if (target == null) {
      finished = true;
      journal.nextRound();
      playRequested = false;
      if (boundary) setStop(null);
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
    prepareNext();
    persist();
    notifyListeners();
  }

  // 静音不覆盖之前的音量，主动拖动滑块时取消静音。
  Future<void> setVolume(double value, {bool silence = false}) async {
    muted = silence;
    volume = value.clamp(0, 100);
    dirty = true;
    notifyListeners();
    audio.baseVolume = muted ? 0 : volume;
    await audio.output();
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
      tracksById[track.id] = updated;
      invalidateLibrary();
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

  // 在扫描间隙另存歌词，只修改绑定字段，防止旧草稿覆盖其他属性或误绑到替换后的音频。
  Future<String> bindLyrics(Track original, String contents) =>
      _bindResource(original, utf8.encode(contents), false);
  // 下载封面只修改当前曲目的手动封面绑定，不改变内嵌图和歌词。
  Future<String> bindCover(Track original, Uint8List png) =>
      _bindResource(original, png, true);
  // 在扫描锁内复核目标和相关绑定，避免下载期间歌曲被替换后误写。
  Future<String> _bindResource(
    Track original,
    List<int> contents,
    bool image,
  ) async {
    if (writing) throw StateError('正在保存，请稍后重试');
    writing = true;
    monitor.suspended = true;
    try {
      while (monitor.busy && !closed) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      if (closed) throw StateError('项目已关闭');
      final song = store!.track(original.id);
      final library = catalog!;
      final index = library.tracks.indexWhere((item) => item.id == song.id);
      if (index < 0 ||
          song.digest != original.digest ||
          song.file != original.file ||
          (image
              ? song.manualCover != original.manualCover
              : song.manualLyric != original.manualLyric) ||
          !File(path.join(root, song.file)).existsSync()) {
        throw StateError('歌曲或绑定已变化，请重新打开资源编辑器');
      }
      final relative = saveResourceCopy(root, song, contents, image);
      try {
        store!.db.execute(
          image
              ? 'INSERT INTO preferences(track_id,cover) VALUES(?,?) ON CONFLICT(track_id) DO UPDATE SET cover=excluded.cover'
              : 'INSERT INTO preferences(track_id,lyric) VALUES(?,?) ON CONFLICT(track_id) DO UPDATE SET lyric=excluded.lyric',
          [song.id, relative],
        );
      } catch (_) {
        throw StateError('文件已另存到$relative，但未能绑定，请在歌曲属性中手动选择');
      }
      final updated = store!.track(song.id);
      library.tracks[index] = updated;
      tracksById[song.id] = updated;
      catalog = Catalog(
        library.tracks,
        image
            ? ResourceIndex({...library.covers.files, relative})
            : library.covers,
        image
            ? library.lyrics
            : ResourceIndex({...library.lyrics.files, relative}),
        library.warnings,
      );
      invalidateLibrary();
      if (current?.id == song.id) {
        current = updated;
        loadLyrics();
      }
      notifyListeners();
      return relative;
    } finally {
      resumeAfterWrite();
    }
  }

  // 冻结监听器的扫描提交，写回完成后再按稳定ID刷新，播放和监听事件继续保留。
  Future<String?> updateTracks(
    List<Track> songs,
    Map<String, String> patch, {
    required bool write,
    String? cover,
    String? lyric,
  }) async {
    if (writing) throw StateError('正在保存另一批歌曲');
    writing = true;
    monitor.suspended = true;
    String? backup;
    bool released = false, wasPlaying = false;
    try {
      while (monitor.busy && !closed) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      if (closed) throw StateError('项目已关闭');
      for (final song in songs) {
        final current = store!.track(song.id);
        if (current.digest != song.digest || current.file != song.file)
          throw StateError('文件已变化，请重新打开属性');
      }
      if (write) {
        final changes = <TagChange>[];
        for (final song in songs) {
          final diff = Map<String, String>.of(patch)
            ..removeWhere((key, value) => (song.raw[key] ?? '') == value);
          if (diff.isNotEmpty)
            changes.add((file: song.file, digest: song.digest, patch: diff));
        }
        if (changes.isNotEmpty) {
          // 写回期间停止预载，避免下一首也被解码器持有。
          audio.cancelOverlap();
          await audio.overlap.released;
          prepareNext();
          await preparing;
          // 即使暂停，libmpv也会持有当前文件的句柄。仅在目标包含当前歌曲时释放。
          if (changes.any((change) => change.file == current?.file)) {
            wasPlaying = player.state.playing && !finished;
            released = true;
            opening = true;
            failureTimer?.cancel();
            round.resetPosition(round.positionMs);
            flush();
            await player.stop();
          }
          backup = await compute(writeTags, (root: root, changes: changes));
          await compute(scanIndex, (
            root: root,
            targets: changes.map((c) => c.file).toSet(),
          ));
        }
      }
      if (closed) return backup;
      store!.editMany(
        songs,
        patch,
        cover: cover,
        lyric: lyric,
        bind: songs.length == 1,
        written: write,
      );
      invalidateLibrary();
      final ids = songs.map(idOf).toSet();
      final tracks = catalog!.tracks;
      for (int i = 0; i < tracks.length; i++) {
        if (!ids.contains(tracks[i].id)) continue;
        final updated = store!.track(tracks[i].id);
        tracks[i] = updated;
        tracksById[updated.id] = updated;
        if (current?.id == updated.id) {
          current = updated;
          loadLyrics();
        }
      }
      notifyListeners();
      return backup;
    } catch (error) {
      if (backup != null)
        throw StateError('已写回文件，项目更新失败，请刷新。备份位于$backup。$error');
      rethrow;
    } finally {
      // 无论写入成功还是失败，都恢复本轮断点与计次状态，不重建原有播放队列。
      if (released && !closed && current != null) {
        await play(
          current!,
          autoplay: wasPlaying,
          resume: true,
          remember: false,
        );
      }
      resumeAfterWrite();
    }
  }

  // 批量写回和数据库快照共用互斥标志，解锁时补发期间到达的播放结束和文件事件。
  void resumeAfterWrite() {
    writing = false;
    monitor.suspended = false;
    prepareNext();
    if (waitingForWrite && !closed) {
      waitingForWrite = false;
      move(1, natural: true);
    }
    if (!closed) unawaited(monitor.flush());
  }

  // 先停止事件投递，再关闭编辑连接和播放设备。
  @override
  void dispose() {
    _interruptRepeat();
    _sleepTicker?.cancel();
    checkpointTimer?.cancel();
    failureTimer?.cancel();
    flush();
    closed = true;
    unawaited(monitor.close());
    for (final subscription in watchers) {
      subscription.cancel();
    }
    audio.dispose();
    unawaited(_positions.close());
    unawaited(_playing.close());
    store?.close();
    player.dispose();
    super.dispose();
  }
}
