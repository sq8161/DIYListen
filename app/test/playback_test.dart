// 文件名：playback_test.dart。功能：验证播放规则、收听统计和断点迁移。用途：通过可重复的时间与随机输入测试边界。
import 'dart:io';
import 'dart:math';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/playback.dart';
import 'package:diylisten/playback_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

// 纯逻辑验证与数据库验证分开，以便无音频设备时也能检查核心规则。
void main() {
  test('列表快照独立，手动操作越过单曲循环，顺序到尾停止', modes);
  test('随机一轮不重复，重新打开保持剩余次序，换轮不相邻重复', randomQueue);
  test('插播、追加和拖动保持唯一，移出后再扫描只保留可用曲目', editQueue);
  test('跳转与暂停不增加时长，半曲只计一次，长曲四分钟计次', counting);
  test('旧索引升级、统计增量累加、断点恢复与事务回滚', migration);
}

// 双击后即使视图被清空或改排序，仍以双击时顺序决定下一首。
void modes() {
  final visible = [3, 2, 1];
  final queue = PlayQueue()..replace(visible, 2);
  visible.clear();
  expect(queue.step(2, 1), 1);
  expect(queue.step(1, 1, natural: true), isNull);
  expect(queue.step(3, -1), 1);
  queue.changeMode(PlayMode.loop, 1);
  expect(queue.step(1, 1, natural: true), 3);
  queue.changeMode(PlayMode.single, 1);
  expect(queue.step(1, 1, natural: true), 1);
  expect(queue.step(1, 1), 3);
}

// 固定随机种子，验证多轮都覆盖同一批曲目，退出随机时恢复原排序。
void randomQueue() {
  final ids = [1, 2, 3, 4, 5];
  final queue = PlayQueue(ids: ids, generator: Random(1))
    ..changeMode(PlayMode.shuffle, 3);
  expect(queue.order.first, 3);
  final saved = PlayQueue.restore(queue.toJson());
  expect(saved.order, queue.order);
  expect(saved.mode, PlayMode.shuffle);
  for (int cycle = 0; cycle < 15; cycle++) {
    final previous = queue.order.last;
    expect(queue.step(previous, 1, natural: true), isNot(previous));
    expect(queue.order, unorderedEquals(ids));
  }
  queue.changeMode(PlayMode.sequential, queue.order.first);
  expect(queue.order, ids);
  queue.replace([1], 1);
  queue.changeMode(PlayMode.shuffle, 1);
  expect(queue.step(1, 1, natural: true), 1);
}

// 移动已在队列的歌曲时不能引入副本，监控刷新也不会重新插入它。
void editQueue() {
  final queue = PlayQueue(ids: [1, 2, 3]);
  queue.enqueue(1, 2, next: true);
  expect(queue.order, [2, 1, 3]);
  queue.enqueue(4, 2, next: true);
  queue.enqueue(4, 2);
  queue.reorder(3, 0);
  expect(queue.order, [4, 2, 1, 3]);
  queue.remove(1);
  queue.retain({2, 3, 1});
  expect(queue.order, [2, 3]);
  expect(queue.original, queue.order);
}

// 时间用毫秒并由测试推进，避免单测受真实播放设备或计时抖动影响。
void counting() {
  final round = ListeningRound();
  round.sample(0, 20000, 0, playing: true);
  round.sample(5000, 20000, 5000, playing: true);
  round.sample(15000, 20000, 5100, playing: true);
  round.sample(15000, 20000, 25000, playing: false);
  expect(round.heardMs, 5000);
  round.resetPosition(1000);
  round.sample(1000, 20000, 30000, playing: true);
  expect(round.sample(5999, 20000, 34999, playing: true).increment, isFalse);
  expect(round.sample(6000, 20000, 35000, playing: true).increment, isTrue);
  expect(round.sample(9000, 20000, 38000, playing: true).increment, isFalse);
  expect(round.heardMs, 13000);
  final long = ListeningRound()..sample(0, 900000, 0, playing: true);
  expect(long.sample(239999, 900000, 239999, playing: true).increment, isFalse);
  expect(long.sample(240000, 900000, 240000, playing: true).increment, isTrue);
}

// 构造仅包含媒体主键的旧库，校验新增表不重写旧表，故意传入错误外键验证回滚。
void migration() {
  final folder = Directory.systemTemp.createTempSync('diylisten-play-');
  addTearDown(() => folder.deleteSync(recursive: true));
  if (Platform.isWindows)
    open.overrideFor(OperatingSystem.windows, windowsSqlite);
  final old = sqlite3.open('${folder.path}/DIYListen.sqlite3');
  old.execute(
    'CREATE TABLE media(id INTEGER PRIMARY KEY); INSERT INTO media VALUES(7); PRAGMA user_version=1;',
  );
  old.dispose();
  final library = LibraryStore(folder.path);
  expect(library.db.userVersion, 5);
  final store = PlaybackStore(library.db);
  final queue = PlayQueue(ids: [7], mode: PlayMode.single);
  final round = ListeningRound(positionMs: 5100, heardMs: 5000, counted: true);
  store.checkpoint(queue, 7, round, 35, true, {
    7: TrackStats(plays: 1, elapsedMs: 5000, lastPlayed: 10),
  });
  store.checkpoint(queue, 7, round, 35, true, {
    7: TrackStats(elapsedMs: 100, lastPlayed: 11),
  });
  expect(
    () => store.checkpoint(queue, 99, round, 90, false, {
      7: TrackStats(plays: 2),
    }),
    throwsA(isA<SqliteException>()),
  );
  library.close();
  final reopened = LibraryStore(folder.path);
  addTearDown(reopened.close);
  final records = PlaybackStore(reopened.db);
  final saved = records.restore()!;
  expect(saved.id, 7);
  expect(saved.volume, 35);
  expect(saved.muted, isTrue);
  expect(saved.queue.mode, PlayMode.single);
  expect(saved.round.positionMs, 5100);
  expect(saved.round.counted, isTrue);
  expect(saved.round.heardMs, 5000);
  final stats = records.history()[7]!;
  expect(stats.plays, 1);
  expect(stats.elapsedMs, 5100);
  expect(stats.lastPlayed, 11);
}
