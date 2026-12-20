// 文件名：core_test.dart。功能：校验跨平台曲库和监控增量。用途：在隔离目录内复现迁移与大库负载。
import 'dart:io';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/database_backup.dart';
import 'package:diylisten/library_monitor.dart';
import 'package:diylisten/project_storage.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'package:diylisten/library_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

// 只在测试目录内创建模拟记录，避免读写用户数据库。
void main() {
  test('正反斜杠可往返，拒绝混合越界、错误类别及外部路径', pathRules);
  test('异端曲库打开和快照恢复保留歌曲编号、评分、手动绑定和智能库', migration);
  test('跨平台同名冲突回滚，不能把两首歌合并', collision);
  test('分批改名找回原编号，同内容多候选时不冒认', splitMove);
  test('监控空通知跳过，手动刷新和快照投递失败后仍重新交付', monitorRetry);
  test('一万条索引下重复的单文件通知不改变曲库', repeatedEvent);
}

// 每个测试使用独立的三目录工程，结束时仅清理自身生成的临时数据。
String isolatedRoot() {
  final folder = Directory.systemTemp.createTempSync('listen-core-');
  addTearDown(() => folder.deleteSync(recursive: true));
  for (final name in formats.keys) {
    Directory(path.join(folder.path, name)).createSync();
  }
  return folder.path;
}

// 使用相同的小文件重复触发通知，剔除首次建库与预热耗时，以中位数比较扫描开销。
Future<void> repeatedEvent() async {
  final root = isolatedRoot();
  final relative = path.join('lyric', '示例.lrc');
  File(path.join(root, relative)).writeAsStringSync('一行');
  final request = (root: root, targets: {relative});
  await scanIndex(request);
  final store = LibraryStore(root);
  try {
    store.db.execute('BEGIN');
    final insert = store.db.prepare(
      "INSERT INTO media(file,kind,bytes,modified,digest,title,artist,album) VALUES(?,'music',1,1,?,'标题','歌手','专辑')",
    );
    try {
      for (var index = 0; index < 10000; index++) {
        insert.execute([path.join('music', '曲目$index.mp3'), 'digest$index']);
      }
    } finally {
      insert.dispose();
    }
    store.db.execute('COMMIT');
  } finally {
    store.close();
  }
  final elapsed = <int>[];
  for (var attempt = 0; attempt < 8; attempt++) {
    final timer = Stopwatch()..start();
    final result = await scanChanges(request);
    timer.stop();
    expect(result, isNull);
    if (attempt > 0) elapsed.add(timer.elapsedMicroseconds);
  }
  elapsed.sort();
  print('10000 indexed, duplicate event median=${elapsed[3]}us');
}

// 双向转换同一首歌，不依赖本机文件系统的路径风格。
void pathRules() {
  const windows = r'music\子目录\音 #1.flac';
  const posix = 'music/子目录/音 #1.flac';
  expect(projectKey(windows, 'music', separator: '/'), posix);
  expect(projectKey(posix, 'music', separator: '\\'), windows);
  expect(
    resourcePath('root', windows),
    path.join('root', 'music', '子目录', '音 #1.flac'),
  );
  for (final unsafe in [
    r'music\../a.mp3',
    'music//a.mp3',
    'music/./a.mp3',
    'music/C:/a.mp3',
    'cover/a.png',
    '/music/a.mp3',
    'music/a.txt',
  ]) {
    expect(() => projectKey(unsafe, 'music'), throwsStateError);
  }
}

// 只在临时工程模拟异端的数据库布局，不需要改动任何原始音频或绑定。
void migration() {
  final root = isolatedRoot();
  final other = path.separator == '/' ? '\\' : '/';
  final store = LibraryStore(root);
  final db = store.db;
  late File backup;
  try {
    db.execute(
      "INSERT INTO media(id,file,kind,bytes,modified,digest,title,artist,album) VALUES(73,?,'music',1,1,'one','歌曲','歌手','专辑')",
      ['music${other}专辑${other}歌曲.flac'],
    );
    db.execute(
      "INSERT INTO preferences(track_id,cover,lyric,rating) VALUES(73,?,?,5)",
      ['cover${other}图.jpg', 'lyric${other}词.lrc'],
    );
    db.execute(
      "INSERT INTO smart_libraries(name,folder,match_all,criteria) VALUES('来源',?,1,'[]')",
      ['music${other}专辑'],
    );
    db.execute("INSERT INTO playlists(name) VALUES('歌单')");
    db.execute("INSERT INTO playlist_items VALUES(1,73,0)");
    backup = DatabaseBackups(root, db).create();
  } finally {
    store.close();
  }
  final reopened = LibraryStore(root);
  try {
    for (final restore in [false, true]) {
      if (restore) {
        reopened.rate(73, 1);
        DatabaseBackups(root, reopened.db).restore(backup);
      }
      final song = reopened.track(73);
      expect(song.rating, 5);
      expect(song.file, path.join('music', '专辑', '歌曲.flac'));
      expect(song.manualCover, path.join('cover', '图.jpg'));
      expect(song.manualLyric, path.join('lyric', '词.lrc'));
      expect(reopened.libraries().single.folder, path.join('music', '专辑'));
      expect(
        reopened.db
            .select('SELECT track_id FROM playlist_items')
            .single['track_id'],
        73,
      );
    }
  } finally {
    reopened.close();
  }
}

// 遇到不同分隔符表示同一路径时整批撤销，不能留下转换了一半的路径。
void collision() {
  final root = isolatedRoot();
  final store = LibraryStore(root);
  try {
    final db = store.db;
    final names = ['music/一.wav', r'music\一.wav'];
    for (final file in names) {
      db.execute(
        "INSERT INTO media(file,kind,bytes,modified,digest) VALUES(?,'music',1,1,'same')",
        [file],
      );
    }
    expect(() => adaptProjectPaths(db), throwsA(isA<SqliteException>()));
    expect(
      db.select('SELECT file FROM media ORDER BY id').map((row) => row['file']),
      names,
    );
  } finally {
    store.close();
  }
}

// 分批收到先移除后新增时，通过离线摘要补查。两份完全相同的旧文件不自动改绑。
Future<void> splitMove() async {
  final root = isolatedRoot();
  final names = [
    for (final name in ['甲', '乙', '丙', '丁']) path.join('lyric', '$name.lrc'),
  ];
  final files = [for (final name in names) File(path.join(root, name))];
  files.first.writeAsStringSync('same');
  await scanIndex((root: root, targets: {names.first}));
  files.first.renameSync(files[1].path);
  expect((await scanChanges((root: root, targets: {names.first})))!.removed, 1);
  final moved = await scanChanges((root: root, targets: {names[1]}));
  expect(moved!.renamed, 1);
  expect(moved.folders, {'lyric'});
  files[1].copySync(files[2].path);
  await scanIndex((root: root, targets: {names[2]}));
  files[1].renameSync(files.last.path);
  files[2].renameSync(path.join(root, '副本.lrc'));
  await scanIndex((root: root, targets: {names[1], names[2]}));
  final added = await scanChanges((
    root: root,
    targets: {
      names.last,
      for (var index = 0; index < 1100; index++)
        path.join('lyric', '$index.lrc'),
    },
  ));
  expect(added!.renamed, 0);
  expect(added.added, 1);
}

// 模拟后台已提交但界面未收到的情况。无变动时也必须补发失败快照。
Future<void> monitorRetry() async {
  final root = isolatedRoot();
  final errors = <Object>[];
  int deliveries = 0;
  final monitor = LibraryMonitor(root, (result) async {
    deliveries++;
    if (deliveries == 1) throw StateError('模拟回调失败');
  }, errors.add);
  addTearDown(monitor.close);
  await monitor.start();
  await monitor.flush();
  expect(deliveries, 2);
  monitor.reconcile = true;
  await monitor.flush();
  expect(deliveries, 2);
  await monitor.refresh();
  expect(deliveries, 3);
  expect(errors, isEmpty);
}
