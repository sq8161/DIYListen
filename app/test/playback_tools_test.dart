// 文件名：playback_tools_test.dart。功能：验证循环、定时、书签与历史。用途：覆盖旧库升级和播放控制的边界。
import 'dart:io';
import 'package:diylisten/database_backup.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/lyrics.dart';
import 'package:diylisten/playback.dart';
import 'package:diylisten/playback_journal.dart';
import 'package:diylisten/playback_store.dart';
import 'package:diylisten/playback_tools.dart';
import 'package:diylisten/practice_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'collections_test.dart' show fixture;

// 使用临时库覆盖持久化和恢复，不打开实际用户数据库。
void main() {
  test('歌词片段应用延迟、空时间标记、重复行和尾句边界', lyrics);
  test('总遍数包含首遍，无限循环和无效区间', passes);
  test('定时停止覆盖单曲、随机与列表循环且不改队列', stop);
  test('精确时间可回读，错误输入不写回', timestamps);
  test('书签支持修改、移除和快照还原，旧库没有伪造历史', marks);
  test('每轮明细和断点事务共同回滚、重试与清理', events);
  test('旧版数据库升级并兼容版本5快照', upgrade);
}

// 多个同刻行不应生成空区间，负校准和过长末句都截在有效曲长内。
void lyrics() {
  final lines = [
    LyricLine(100, '甲'),
    LyricLine(100, '乙'),
    LyricLine(1300, ''),
    LyricLine(2400, '丙', [], 3200),
    LyricLine(3500, '丁'),
  ];
  expect(lyricSegment(lines, lines.first, -300, 4200), (start: 0, end: 1000));
  expect(lyricSegment(lines, lines[3], 250, 4200), (start: 2650, end: 3450));
  expect(lyricSegment(lines, lines.last, 100, 4200), (start: 3600, end: 4200));
  final enhanced = parseLrc('[00:01.2]你<00:01.6>好<00:02.1>');
  expect(lyricSegment(enhanced, enhanced.first, 0, 4000).end, 2100);
}

// 有限循环最后一次经过B点直接退出，无限循环可手动重置。
void passes() {
  const range = (start: 100, end: 500);
  final loop = PracticeLoop()
    ..limit = 2
    ..reset(range: range);
  expect(loop.repeat(), true);
  expect(loop.pass, 2);
  expect(loop.repeat(), false);
  expect(loop.segment, isNull);
  loop
    ..limit = 0
    ..reset(range: range);
  for (int index = 0; index < 50; index++) {
    expect(loop.repeat(), true);
  }
  expect(PracticeLoop.valid(range, 499), false);
  expect(PracticeLoop.valid((start: 300, end: 200), 500), false);
  expect(PracticeLoop.valid((start: 100, end: 199), 500), false);
}

// 显式停止只影响这次自动换曲，用户原来的播放偏好必须保留。
void stop() {
  for (final mode in PlayMode.values) {
    final queue = PlayQueue(ids: [1, 2, 3], mode: mode);
    const end = StopPlan(StopMode.queue);
    expect(end.next(queue, 1), 2);
    expect(end.next(queue, 3), isNull);
    expect(const StopPlan(StopMode.song).next(queue, 1), isNull);
    expect(
      StopPlan(StopMode.countdown, deadline: DateTime.now()).next(queue, 1),
      queue.peek(1),
    );
    expect(end.gain(1500, 3000), .5);
    expect(end.gain(null, 3000), 1);
    expect(const StopPlan(StopMode.song, fade: false).gain(0, 1000), 1);
    expect(queue.mode, mode);
    expect(queue.order, [1, 2, 3]);
  }
}

// 非整秒与长曲书签保存前后应保持同一毫秒。
void timestamps() {
  for (final time in [0, 1, 12345, 3599999, 3600001, 50000000]) {
    expect(parseMarkTime(preciseTime(time)), time);
  }
  for (final text in ['00:60', '-1:00', '1:30.', 'aa', '00:12.3456']) {
    expect(parseMarkTime(text), isNull);
  }
}

// 检查相同名称的不同标记按编号修改，备份可恢复已移除的片段。
void marks() {
  final project = fixture();
  final backups = DatabaseBackups(project.root, project.db);
  final journal = PlaybackJournal(project.db);
  journal
    ..save(1, '副歌', 1500, end: 3900)
    ..save(1, '副歌', 1100);
  final id = journal.marks(1).first.id;
  journal.save(1, '间奏', 1101, id: id);
  expect(journal.marks(1).first.label, '间奏');
  expect(journal.marks(2), isEmpty);
  expect(() => journal.save(1, ' ', 2000), throwsFormatException);
  final backup = backups.create();
  journal.remove(1, id);
  expect(journal.marks(1).single.end, 3900);
  backups.restore(backup);
  expect(journal.marks(1).first.start, 1101);
  expect(journal.events(0, 9000), isEmpty);
}

// 模拟外键冲突导致整个断点回滚，再次提交只能新增一条；清理不影响累计统计。
void events() {
  final db = fixture().db;
  final journal = PlaybackJournal(db);
  final store = PlaybackStore(db);
  // 失败时模拟曲库连接拒绝不存在的歌曲。
  void flush(int id) => store.checkpoint(
    PlayQueue(ids: [1]),
    id,
    ListeningRound(),
    35,
    false,
    {},
    null,
    journal,
  );
  journal.record(1, 1400, 400);
  expect(() => flush(98), throwsA(isA<SqliteException>()));
  expect(journal.events(0, 5000), isEmpty);
  flush(1);
  journal.record(1, 1800, 400);
  flush(1);
  journal.nextRound();
  journal.record(1, 3200, 200);
  flush(1);
  expect(journal.events(1000, 3000).single.elapsed, 800);
  expect(journal.events(3000, 4000).single.elapsed, 200);
  db.execute('INSERT INTO play_stats VALUES(1,5,8000,1000)');
  journal.clear([journal.events(3000, 4000).single.id]);
  journal.record(1, 4000, 300);
  flush(1);
  expect(journal.events(0, 5000).map((entry) => entry.elapsed), [300, 800]);
  expect(store.history()[1]!.plays, 5);
}

// 只对新建的测试库模拟旧结构，验证升级不丢统计且旧快照恢复后新表为空。
void upgrade() {
  final root = Directory.systemTemp.createTempSync('diylisten-upgrade6-');
  addTearDown(() => root.deleteSync(recursive: true));
  final old = LibraryStore(root.path);
  old.db.execute(
    "INSERT INTO media(id,file,kind,bytes,modified,digest) VALUES(1,'music/a.mp3','music',20,1,'hash');INSERT INTO play_stats VALUES(1,8,3000,1000);DROP TABLE playback_marks;DROP TABLE playback_events;PRAGMA user_version=5;",
  );
  final backup = DatabaseBackups(root.path, old.db).create();
  old.close();
  final current = LibraryStore(root.path);
  addTearDown(current.close);
  expect(current.db.userVersion, 6);
  final journal = PlaybackJournal(current.db)..save(1, '旧曲', 1200);
  DatabaseBackups(root.path, current.db).restore(backup);
  expect(journal.marks(1), isEmpty);
  expect(PlaybackStore(current.db).history()[1]!.plays, 8);
}
