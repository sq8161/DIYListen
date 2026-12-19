// 文件名：stable_test.dart。功能：验证迁移、启动恢复、更新判断与大库缓存。用途：在独立目录测试正式版，真实样本只读取副本。
import 'dart:io';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/collections.dart';
import 'package:diylisten/database_backup.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/lyric_settings.dart';
import 'package:diylisten/playback.dart';
import 'package:diylisten/playback_store.dart';
import 'package:diylisten/playback_journal.dart';
import 'package:diylisten/portable.dart';
import 'package:diylisten/release_center.dart';
import 'package:diylisten/table_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path/path.dart' as path;
import 'native_playback_test.dart' show writeSilence;

// 只有手动传入开关才访问用户提供的媒体或网络。
void main() {
  test('按数值比较三段版本号，拒绝预发布和异常文本', versionRules);
  test('匿名限流后只信任本仓库的正式发布标签', redirectRules);
  test('选中歌曲迁移，过滤队列及歌单，共用封面只复制一次', selection);
  test('拒绝嵌套路径、文件篡改和越界路径，失败不留半成品', interrupted);
  test('启动快照同日去重，损坏的表格和歌词偏好独立恢复', recovery);
  test(
    '一万首模拟歌曲复用搜索和排序，切库和重新排序使旧结果失效',
    largeLibrary,
    skip:
        !Platform.isWindows ||
        !File('build/windows/x64/runner/Release/libmpv-2.dll').existsSync(),
  );
  test(
    '实际曲库副本导出和重新扫描',
    sampleExport,
    skip: !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    '在线查询公开正式版',
    liveRelease,
    skip: !const bool.fromEnvironment('CHECK_NETWORK'),
  );
}

// 不访问网络也能验证错误仓库、跨站和预发布版本被拒绝。
void redirectRules() {
  const prefix = 'https://github.com/sq8161/DIYListen/releases/tag/';
  expect(releaseRedirect('${prefix}v1.6.0'), 'v1.6.0');
  for (final address in [
    null,
    '${prefix}v1.6.0-beta',
    '${prefix}v1.6.0?redirect=bad',
    'https://github.com/other/DIYListen/releases/tag/v1.6.0',
    'https://example.com/sq8161/DIYListen/releases/tag/v1.6.0',
  ]) {
    expect(() => releaseRedirect(address), throwsFormatException);
  }
}

// 数字版本递增才提示，不能将未知字符串视为可下载的版本。
void versionRules() {
  expect(isNewer('v1.10.1', '1.9.3'), isTrue);
  expect(isNewer('v1.0.0', '1.0.0'), isFalse);
  expect(isNewer('v0.9.9', '1.0.0'), isFalse);
  expect(() => isNewer('v1.2.3-beta', '1.0.0'), throwsFormatException);
}

// 每次使用独立父目录，清理范围仅限当前测试生成的内容。
Directory workspace() {
  final sandbox = Directory.systemTemp.createTempSync('diylisten-stable-');
  addTearDown(() => sandbox.deleteSync(recursive: true));
  return sandbox;
}

// 建立含子目录、重复封面、手动绑定和播放断点的小型曲库。
Future<ExportPlan> fixture() async {
  final parent = workspace().path;
  final root = path.join(parent, 'source');
  for (final name in formats.keys) {
    Directory(path.join(root, name, '片段')).createSync(recursive: true);
  }
  for (final name in ['a', 'b', 'c']) {
    writeSilence(File(path.join(root, 'music', '片段', '$name.wav')), 2);
  }
  final cover = path.join('cover', '片段', '画面.png');
  final lyric = path.join('lyric', '片段', '歌词.lrc');
  for (final file in [cover, lyric]) {
    File(path.join(root, file)).writeAsStringSync('绑定样本');
  }
  final scanned = await scanIndex((root: root, targets: <String>{}));
  final store = LibraryStore(root);
  try {
    final songs = scanned.catalog.tracks;
    final ids = songs.map(LibraryModel.idOf).toList();
    final personal = Collections(store.db);
    final list = personal.saveName('清晨');
    personal.replace(list, ids.reversed);
    personal.like(ids, true);
    final journal = PlaybackJournal(store.db);
    for (final song in songs) {
      journal
        ..save(song.id, '前奏', 250)
        ..record(song.id, 2000, 700);
      store.edit(song.id, song.title, '歌手', '专辑', cover, lyric);
      store.rate(song.id, 4);
    }
    PlaybackStore(store.db).checkpoint(
      PlayQueue(ids: ids),
      ids.last,
      ListeningRound(positionMs: 1250),
      33,
      true,
      {},
      null,
      journal,
    );
    final library = store.snapshot();
    return (
      root: root,
      parent: parent,
      tracks: library.tracks.take(2).toList(),
      covers: library.covers,
      lyrics: library.lyrics,
    );
  } finally {
    store.close();
  }
}

// 校验未导出的原断点已回退，同时原库播放会话未被修改。
Future<void> selection() async {
  final plan = await fixture();
  final result = await exportProject(plan);
  expect(result.files, 4);
  final ids = plan.tracks.map(LibraryModel.idOf).toList();
  final exported = LibraryStore(result.folder);
  final original = LibraryStore(plan.root);
  try {
    final session = PlaybackStore(exported.db).restore()!;
    expect(session.queue.order, ids);
    expect(session.id, ids.first);
    expect(session.round.positionMs, 0);
    expect(PlaybackStore(original.db).restore()!.round.positionMs, 1250);
    final library = exported.snapshot();
    expect(library.tracks.first.rating, 4);
    expect(library.tracks.first.cover(library.covers).file, isNotNull);
    expect(library.tracks.first.lyric(library.lyrics).file, isNotNull);
    expect(
      Collections(exported.db).lists.values.single.ids,
      ids.reversed.toList(),
    );
    expect(Collections(exported.db).favorites.length, 2);
    final journal = PlaybackJournal(exported.db);
    expect(
      journal.events(0, 3000).map((event) => event.trackId).toSet(),
      ids.toSet(),
    );
    expect(exported.db.select('SELECT * FROM playback_marks'), hasLength(2));
    expect(journal.marks(ids.first).single.start, 250);
    expect(exported.db.select('PRAGMA foreign_key_check'), isEmpty);
  } finally {
    exported.close();
    original.close();
  }
}

// 复制过程中源文件变化必须被摘要校验捕获，原项目和目标中的既有文件均保留。
Future<void> interrupted() async {
  final plan = await fixture();
  expect(
    () => checkedFile(plan.root, path.join('music', '..', 'x.wav')),
    throwsStateError,
  );
  await expectLater(
    exportProject((
      root: plan.root,
      parent: plan.root,
      tracks: plan.tracks,
      covers: plan.covers,
      lyrics: plan.lyrics,
    )),
    throwsStateError,
  );
  File(
    path.join(plan.root, plan.tracks.first.file),
  ).writeAsStringSync('changed');
  await expectLater(exportProject(plan), throwsStateError);
  expect(Directory(plan.parent).listSync(), hasLength(1));
}

// 模拟配置项局部损坏，原始记录仍保留，便于后续手动恢复。
Future<void> recovery() async {
  final plan = await fixture();
  expect(protectStartup(plan.root), isNull);
  expect(protectStartup(plan.root), isNull);
  final store = LibraryStore(plan.root);
  try {
    final db = store.db;
    expect(DatabaseBackups(plan.root, db).list(), hasLength(1));
    db.execute("INSERT OR REPLACE INTO view_settings VALUES('view:', '{')");
    db.execute("INSERT OR REPLACE INTO lyric_settings VALUES(1,'{}')");
    expect(TableSettings.load(db, 'view:').columns, contains('歌名'));
    expect(LyricStore(db).read().size, 38);
  } finally {
    store.close();
  }
}

// 验证重复通知只复用已有结果，重新筛选仍返回正确的曲目及顺序。
Future<void> largeLibrary() async {
  MediaKit.ensureInitialized(
    libmpv: File('build/windows/x64/runner/Release/libmpv-2.dll').absolute.path,
  );
  final model = LibraryModel(workspace().path);
  try {
    for (int id = 1; id <= 10000; id++) {
      model.tracksById[id] = Track(
        'music/$id.wav',
        '曲目$id',
        '成员${id % 20}',
        '唱片${id % 40}',
      )..id = id;
    }
    model.query = '成员15';
    final clock = Stopwatch()..start();
    final first = model.visible;
    expect(first, hasLength(500));
    final cold = clock.elapsedMicroseconds;
    clock.reset();
    for (int pass = 0; pass < 100; pass++) {
      expect(identical(first, model.visible), isTrue);
    }
    print(
      '10000 tracks: first=${cold}us repeated100=${clock.elapsedMicroseconds}us',
    );
    model.descending = !model.descending;
    expect(model.visible.first.id, first.last.id);
    model.choose('成员1');
    expect(model.visible, hasLength(500));
    model.query = '不存在';
    expect(model.visible, isEmpty);
  } finally {
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

// 只在隔离目录扫描样本，重新打开新库核对每首歌的摘要、歌词和封面。
Future<void> sampleExport() async {
  final parent = workspace().path;
  final root = path.join(parent, 'samples');
  for (final folder in formats.keys) {
    final source = Directory(path.join('..', folder));
    Directory(path.join(root, folder)).createSync(recursive: true);
    for (final file
        in source
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      final relative = path.relative(file.path, from: '..');
      if (!supported(relative)) continue;
      final copy = File(path.join(root, relative));
      copy.parent.createSync(recursive: true);
      await file.copy(copy.path);
    }
  }
  final original = (await scanIndex((root: root, targets: <String>{}))).catalog;
  final result = await exportProject((
    parent: parent,
    root: root,
    tracks: original.tracks,
    covers: original.covers,
    lyrics: original.lyrics,
  ));
  final migrated = (await scanIndex((
    root: result.folder,
    targets: <String>{},
  ))).catalog;
  expect(migrated.tracks, isNotEmpty);
  expect(migrated.tracks.length, original.tracks.length);
  for (final (index, song) in migrated.tracks.indexed) {
    final before = original.tracks[index];
    expect(song.digest, before.digest);
    expect(song.lyric(migrated.lyrics), before.lyric(original.lyrics));
    expect(song.cover(migrated.covers), before.cover(original.covers));
  }
  print(
    'export=${result.files} tracks=${migrated.tracks.length} covers=${migrated.covers.files.length} lyrics=${migrated.lyrics.files.length}',
  );
}

// 实际检查仅查询公开仓库元数据，不携带项目内容或令牌。
Future<void> liveRelease() async {
  final version = await latestVersion();
  print('GitHub latest=$version');
  expect(isNewer(version, appVersion), isA<bool>());
}
