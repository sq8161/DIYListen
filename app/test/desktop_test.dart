// 文件名：desktop_test.dart。功能：验证布局偏好与数据库快照。用途：使用临时项目检查恢复、回退和异常隔离，保护用户原始曲库。
import 'dart:io';
import 'package:diylisten/database_backup.dart';
import 'package:diylisten/desktop_settings.dart';
import 'package:diylisten/library_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';

// 每个测试使用单独的项目，不复用应用运行时的数据库。
void main() {
  test('左右栏适应临界宽度并保留首选值', responsiveLayout);
  test('按项目保存配色、窗口和按键，越界偏好安全回退', settingsRoundTrip);
  test('快照恢复评分与统计，自动备份可回退，原始媒体不变', restoreRecords);
  test('结构异常、版本不符、路径越界和损坏文件均不能替换当前库', invalidSnapshots);
  test('插入失败后整个事务回滚，连接仍可继续写入', restoreRollback);
}

// 先关数据库连接，再清理本测试创建的临时目录，兼容Windows的文件锁。
DatabaseBackups project() {
  final folder = Directory.systemTemp.createTempSync('diylisten-desktop-');
  final store = LibraryStore(folder.path);
  addTearDown(() {
    store.close();
    folder.deleteSync(recursive: true);
  });
  return DatabaseBackups(folder.path, store.db);
}

// 拖到最大宽度后模拟缩小主窗口，再放大时应恢复偏好。
void responsiveLayout() {
  final settings = DesktopSettings()
    ..left = 350
    ..right = 480;
  for (final width in [640.0, 739.0, 740.0, 959.0, 960.0, 1024.0, 1366.0]) {
    final panes = settings.widths(width, true);
    expect(panes.left > 0, width >= 740);
    expect(panes.right > 0, width >= 960);
    // 只扣除界面实际绘制的分隔线，双栏模式没有右侧分隔线。
    final dividers = (width >= 740 ? 8 : 0) + (width >= 960 ? 8 : 0);
    expect(
      width - panes.left - panes.right - dividers,
      greaterThanOrEqualTo(390),
    );
  }
  expect(settings.widths(1440, true), (left: 350.0, right: 480.0));
  expect(settings.widths(1440, false).right, 0);
}

// 验证副屏负坐标和关闭窗口记忆后的隐私边界，以及损坏配置的降级行为。
void settingsRoundTrip() {
  final db = project().db;
  final settings = DesktopSettings()
    ..stage = 2
    ..meter = 2
    ..miniPinned = false
    ..followArtwork = true
    ..closeToTray = true
    ..mediaControls = false
    ..accent = 3
    ..group = 2
    ..bounds = [-1600, 37, 1280, 720, 1]
    ..left = 242
    ..right = 380;
  settings.save(db);
  final saved = DesktopSettings.load(db);
  expect([saved.stage, saved.meter, saved.miniPinned], [2, 2, false]);
  expect(saved.bounds, settings.bounds);
  expect(saved.followArtwork, isTrue);
  expect(saved.closeToTray, isTrue);
  expect(saved.mediaControls, isFalse);
  expect(
    [saved.accent, saved.group, saved.left, saved.right],
    [3, 2, 242, 380],
  );
  saved.remember = false;
  saved.save(db);
  expect(DesktopSettings.load(db).bounds, isNull);
  db.execute("UPDATE view_settings SET preferences=?", [
    '{"stage":-1,"meter":99,"accent":55,"group":-1,"left":1,"bounds":[1,2,-1,0,0]}',
  ]);
  final fallback = DesktopSettings.load(db);
  expect([fallback.stage, fallback.meter, fallback.miniPinned], [0, 1, true]);
  expect(
    [fallback.accent, fallback.group, fallback.left, fallback.bounds],
    [0, 0, 184, null],
  );
  db.execute("UPDATE view_settings SET preferences='broken'");
  expect(DesktopSettings.load(db).group, 0);
}

// 用带单引号的中文路径验证绑定参数，并检查恢复后新记录不会复用历史主键。
void restoreRecords() {
  final backups = project();
  final db = backups.db;
  final song = path.join('music', "测试'曲.mp3");
  final audio = File(path.join(backups.root, song))
    ..createSync(recursive: true)
    ..writeAsBytesSync([1, 2, 3]);
  db.execute(
    "INSERT INTO media(id,file,kind,bytes,modified,digest) VALUES(7,?,'music',3,1,'hash')",
    [song],
  );
  db.execute(
    "INSERT INTO preferences(track_id,rating,cover,lyric) VALUES(7,4,?,?)",
    [path.join('cover', '图.jpg'), path.join('lyric', '曲.lrc')],
  );
  db.execute("INSERT INTO play_stats VALUES(7,5,10000,42)");
  db.execute("UPDATE sqlite_sequence SET seq=19 WHERE name='media'");
  final original = backups.create();
  db.execute("UPDATE preferences SET rating=1");
  db.execute("DELETE FROM play_stats");
  final safety = backups.restore(original);
  expect(backups.list(), hasLength(2));
  expect(db.select('SELECT rating FROM preferences').single['rating'], 4);
  expect(db.select('SELECT plays FROM play_stats').single['plays'], 5);
  expect(
    db
        .select("SELECT seq FROM sqlite_sequence WHERE name='media'")
        .single['seq'],
    19,
  );
  backups.restore(safety);
  expect(db.select('SELECT rating FROM preferences').single['rating'], 1);
  expect(db.select('SELECT * FROM play_stats'), isEmpty);
  expect(audio.readAsBytesSync(), [1, 2, 3]);
}

// 分别损坏临时快照的结构、版本和内容，恢复失败时保留现有项目的标志记录。
void invalidSnapshots() {
  final backups = project();
  final db = backups.db;
  db.execute("INSERT INTO view_settings VALUES('theme','light')");
  for (final query in [
    'DROP TABLE play_stats',
    'PRAGMA user_version=55',
    "INSERT INTO media(file,kind,bytes,modified,digest) VALUES('music/../x.mp3','music',0,1,'z')",
  ]) {
    final file = backups.create();
    final copy = sqlite3.open(file.path);
    copy.execute(query);
    copy.dispose();
    expect(() => backups.restore(file), throwsStateError);
  }
  final corrupt = backups.create()..writeAsStringSync('broken');
  expect(() => backups.restore(corrupt), throwsA(isA<SqliteException>()));
  expect(
    () => backups.restore(File(path.join(backups.root, 'DIYListen.sqlite3'))),
    throwsStateError,
  );
  expect(
    db.select('SELECT preferences FROM view_settings').single['preferences'],
    'light',
  );
}

// 在最后一张表模拟写入失败，证明已完成的删除和前序插入也会回滚。
void restoreRollback() {
  final backups = project();
  final db = backups.db;
  db.execute("INSERT INTO view_settings VALUES('theme','dark')");
  final file = backups.create();
  db.execute("UPDATE view_settings SET preferences='light'");
  db.execute(
    "CREATE TEMP TRIGGER fail_insert BEFORE INSERT ON main.view_settings BEGIN SELECT RAISE(ABORT,'test'); END",
  );
  expect(() => backups.restore(file), throwsA(isA<SqliteException>()));
  expect(
    db.select('SELECT preferences FROM view_settings').single['preferences'],
    'light',
  );
  db.execute("UPDATE view_settings SET preferences='dark'");
  expect(db.select('PRAGMA foreign_key_check'), isEmpty);
}
