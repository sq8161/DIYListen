// 文件名：collections_test.dart。功能：验证歌单、统计、重复歌曲和旧快照兼容性。用途：在临时SQLite项目中检查事务和日历边界。
import 'dart:io';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/collections.dart';
import 'package:diylisten/database_backup.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/listening.dart';
import 'package:diylisten/playback.dart';
import 'package:diylisten/playback_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

// 独立测试数据库写入、统计聚合和备份恢复，不修改开发者原曲库。
void main() {
  test('歌单可重命名、去重和拖动，保留离线成员，移除不影响喜欢和媒体', playlist);
  test('只有相同摘要可以折叠，首选文件离线时其他副本重新显示', duplicates);
  test('跨午夜、跨年和周一边界准确分摊，失败重试不重复', midnight);
  test('按歌手拆分合唱，按次数和时长排序，旧累计不伪造日期', ranking);
  test('兼容旧版快照，自动回退副本还原歌单、收藏、统计和首选路径', restore);
}

// 每次创建独立临时目录，模拟含有三首歌的已扫描项目。
({String root, Database db}) fixture() {
  final folder = Directory.systemTemp.createTempSync('diylisten-collection-');
  final store = LibraryStore(folder.path);
  addTearDown(() {
    store.close();
    folder.deleteSync(recursive: true);
  });
  for (int id = 1; id <= 3; id++) {
    store.db.execute(
      "INSERT INTO media(id,file,kind,bytes,modified,digest) VALUES(?,?,'music',20,1,?)",
      [id, path.join('music', '$id.mp3'), 'hash$id'],
    );
  }
  return (root: folder.path, db: store.db);
}

// 通过外键失败验证替换列表的事务边界，并核对成员的稳定顺序。
void playlist() {
  final db = fixture().db;
  final saved = Collections(db);
  final id = saved.saveName('  晚间  ');
  expect(() => saved.saveName('晚间'), throwsFormatException);
  expect(() => saved.saveName('   '), throwsFormatException);
  saved.replace(id, [3, 1, 2, 3]);
  saved.like([1, 2], true);
  saved.like([1], false);
  saved.saveName('通勤', id: id);
  saved.reorder(id, [3, 2], 0, 1);
  expect(saved.lists[id]!.ids, [2, 1, 3]);
  expect(() => saved.replace(id, [3, 99]), throwsA(isA<SqliteException>()));
  final loaded = Collections(db);
  expect(loaded.lists[id]!.ids, [2, 1, 3]);
  expect(loaded.lists[id]!.name, '通勤');
  loaded.remove(id);
  expect(loaded.favorites.keys, [2]);
  expect(db.select('SELECT * FROM playlist_items'), isEmpty);
  expect(db.select('SELECT * FROM media'), hasLength(3));
}

// 模拟同名不同录音、字节相同的副本以及首选副本被移出的情形。
void duplicates() {
  final saved = Collections(fixture().db);
  final tracks = {
    for (int id = 1; id <= 3; id++)
      id: Track('$id.mp3', '同一首歌', '甲', '专辑')
        ..id = id
        ..digest = id == 3 ? 'other' : 'same',
  };
  expect(duplicateGroups(tracks.values).single, hasLength(2));
  expect(duplicateGroups(tracks.values, similar: true).single, hasLength(3));
  saved.prefer('same', 1);
  expect(saved.hidden(tracks[2]!, tracks), isTrue);
  expect(saved.hidden(tracks[3]!, tracks), isFalse);
  tracks.remove(1);
  expect(saved.hidden(tracks[2]!, tracks), isFalse);
  saved.prefer('same', null);
  expect(saved.preferred, isEmpty);
}

// 在两个年份交界处模拟一次跨秒采样，并在提交中触发外键回滚。
void midnight() {
  final db = fixture().db;
  final store = PlaybackStore(db);
  final end = DateTime(2024, 1, 1, 0, 0, 0, 350);
  final hours = HourlyChanges()..record(1, end, 950, true);
  final queue = PlayQueue(ids: [1]);
  final delta = {1: TrackStats(plays: 1, elapsedMs: 950)};
  expect(
    () =>
        store.checkpoint(queue, 99, ListeningRound(), 50, false, delta, hours),
    throwsA(isA<SqliteException>()),
  );
  expect(db.select('SELECT * FROM listening_hours'), isEmpty);
  store.checkpoint(queue, 1, ListeningRound(), 50, false, delta, hours);
  final week = ListeningReport(db, ReportRange(Period.week, end));
  expect(week.total.elapsedMs, 350);
  expect(week.total.plays, 1);
  expect(week.buckets.first.elapsedMs, 350);
  final previous = ListeningReport(
    db,
    ReportRange(Period.year, DateTime(2023)),
  );
  expect(previous.buckets.last.elapsedMs, 600);
  expect(previous.total.plays, 0);
  expect(ReportRange(Period.month, DateTime(2024, 2)).length, 29);
  expect(
    ListeningReport(db, ReportRange(Period.all, end)).total.elapsedMs,
    950,
  );
}

// 独立验证旧累计、未知月份、合作歌手与专辑聚合的口径。
void ranking() {
  final db = fixture().db;
  db.execute("INSERT INTO play_stats VALUES(1,4,40000,1),(2,6,12000,2)");
  final tracks = {
    1: Track('A', '甲', '小甲&小乙', '春'),
    2: Track('B', '乙', '小乙', '春'),
  };
  final report = ListeningReport(db, ReportRange(Period.all, DateTime.now()));
  expect(report.total.plays, 10);
  expect(report.ranking(tracks, '歌手', true).first.stats.plays, 10);
  expect(report.ranking(tracks, '歌曲', true).first.name, startsWith('乙'));
  expect(report.ranking(tracks, '歌曲', false).first.name, startsWith('甲'));
  expect(report.ranking(tracks, '专辑', true).single.stats.elapsedMs, 52000);
  expect(
    ListeningReport(db, ReportRange(Period.day, DateTime.now())).songs,
    isEmpty,
  );
}

// 仅对本测试生成的快照移除新增表，模拟版本4并确认恢复前自动备份仍然可用。
void restore() {
  final project = fixture();
  final backups = DatabaseBackups(project.root, project.db);
  final legacy = backups.create();
  final copy = sqlite3.open(legacy.path);
  try {
    for (final table in DatabaseBackups.tables.reversed.where(
      (table) => !DatabaseBackups.legacyTables.contains(table),
    )) {
      copy.execute('DROP TABLE $table');
    }
    copy.userVersion = 4;
  } finally {
    copy.dispose();
  }
  final saved = Collections(project.db);
  final id = saved.saveName('测试');
  saved.replace(id, [2, 1]);
  saved.like([1], true);
  saved.prefer('hash1', 1);
  final hours = HourlyChanges()
    ..record(1, DateTime(2025, 1, 2, 11, 40), 530, false);
  hours.write(project.db);
  final safety = backups.restore(legacy);
  expect(Collections(project.db).lists, isEmpty);
  expect(project.db.userVersion, 6);
  backups.restore(safety);
  final result = Collections(project.db);
  expect(result.lists[id]!.ids, [2, 1]);
  expect(result.favorites.containsKey(1), isTrue);
  expect(result.preferred['hash1'], 1);
  expect(
    project.db
        .select('SELECT elapsed_ms FROM listening_hours')
        .single['elapsed_ms'],
    530,
  );
}
