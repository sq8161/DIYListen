// 文件名：management_test.dart。功能：验证属性修改、备份写回与列表配置。用途：所有可写测试限定在独立临时项目中。
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/table_settings.dart';
import 'package:diylisten/tag_header.dart';
import 'package:diylisten/tag_write.dart';

// 只有显式启用样本测试时才复制本地音频，测试不会向来源项目写入数据。
void main() {
  test('标签和序号校验、手动解绑与自动回退', bindings);
  test('分库列配置、批量局部更新、重复打开与事务回退', project);
  test(
    '使用真实MP3和FLAC副本写回中文字段并验证完整性',
    roundTrip,
    skip: !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

// 仅测试创建的目录可以在本次用例结束时清除。
Directory workspace() {
  final folder = Directory.systemTemp.createTempSync('diylisten-management-');
  for (final kind in formats.keys) {
    Directory(path.join(folder.path, kind)).createSync();
  }
  addTearDown(() => folder.deleteSync(recursive: true));
  return folder;
}

// 空串表示显式解绑，空值才允许再次自动匹配。
void bindings() {
  expect(() => validateTags({'year': 'abc'}), throwsFormatException);
  expect(() => validateTags({'track': 'abc'}), throwsFormatException);
  expect(() => validateTags({'title': ''}), throwsFormatException);
  validateTags({'disc': '1/2', 'year': '2026'});
  final track = Track('music/a.mp3', 'A', 'B', 'C')..raw = {'art': '1'};
  final empty = ResourceIndex({});
  expect(track.cover(empty).reason, '内嵌封面');
  track.manualCover = '';
  expect(track.cover(empty).reason, '已解除');
  track.manualCover = null;
  expect(track.cover(ResourceIndex({'cover/C.png'})).file, 'cover/C.png');
  expect(
    track.cover(ResourceIndex({'cover/C.png', 'cover/C.jpg'})).reason,
    contains('重名'),
  );
}

// 同一批操作只改流派，保留原有歌名、手动歌词以及评分。
Future<void> project() async {
  final root = workspace().path;
  for (final name in ['A', 'B']) {
    File(path.join(root, 'music', '$name.mp3')).writeAsStringSync('invalid');
  }
  final result = await scanIndex((root: root, targets: <String>{}));
  final songs = result.catalog.tracks;
  final store = LibraryStore(root);
  store.rate(songs.first.id, 4);
  store.edit(songs.first.id, '第一首', '甲', '一', null, '');
  store.editMany(songs, {'genre': '民谣'});
  final layout = TableSettings()
    ..sort = '评分'
    ..grouped = true
    ..descending = true;
  layout.columns.add('年份');
  layout.widths['歌名'] = 320;
  layout.move('年份', '歌手');
  layout.save(store.db, 'rule:1');
  expect(
    () => store.editMany(
      [songs.first, Track('gone', '', '', '')],
      {'genre': '流行'},
    ),
    throwsStateError,
  );
  store.close();
  final reopened = LibraryStore(root);
  addTearDown(reopened.close);
  final tracks = reopened.snapshot().tracks;
  expect(tracks.map((t) => t.value('genre')), ['民谣', '民谣']);
  expect(tracks.first.title, '第一首');
  expect(tracks.first.rating, 4);
  expect(tracks.first.manualLyric, '');
  expect(tracks.last.title, 'B');
  final view = TableSettings.load(reopened.db, 'rule:1');
  expect(view.columns[1], '年份');
  expect(view.width('歌名'), 320);
  expect(view.grouped && view.descending, isTrue);
  expect(view.sort, '评分');
  expect(TableSettings.load(reopened.db, 'rule:2').sort, '歌名');
}

// 分别使用独立解析库和原始字节验证写入结果，测试过期文件时整批拒绝提交。
Future<void> roundTrip() async {
  final folder = workspace();
  for (final ext in ['.flac', '.mp3']) {
    final source = Directory('../music')
        .listSync()
        .whereType<File>()
        .firstWhere((file) => path.extension(file.path).toLowerCase() == ext);
    await source.copy(path.join(folder.path, 'music', '中文副本$ext'));
  }
  final root = folder.path;
  final songs = (await scanIndex((
    root: root,
    targets: <String>{},
  ))).catalog.tracks;
  const patch = {
    'title': '山河与海',
    'artist': '甲、乙',
    'album': '旅途',
    'albumArtist': '甲',
    'lyricist': '作词人',
    'composer': '作曲人',
    'genre': '民谣',
    'year': '2025',
    'track': '3',
    'disc': '1',
  };
  final changes = [
    for (final song in songs)
      (file: song.file, digest: song.digest, patch: patch),
  ];
  for (final song in songs) {
    expect(song.raw['writable'], '1', reason: song.raw['writeError']);
    expect(song.raw['art'], '1');
    expect(readArtwork(path.join(root, song.file)), isNotEmpty);
    expect(int.parse(song.raw['duration']!), greaterThan(0));
  }
  await expectLater(
    writeTags((
      root: root,
      changes: [
        changes.first,
        (file: songs.last.file, digest: 'stale', patch: patch),
      ],
    )),
    throwsStateError,
  );
  for (final song in songs) {
    expect(await fileDigest(File(path.join(root, song.file))), song.digest);
  }
  // 让第二首临时歌曲只读，验证第一首提交之后发生异常也能恢复原始字节。
  if (Platform.isWindows) {
    final locked = path.join(root, songs.last.file);
    expect(Process.runSync('attrib.exe', ['+R', locked]).exitCode, 0);
    try {
      await expectLater(
        writeTags((root: root, changes: changes)),
        throwsA(
          isA<StateError>().having(
            (error) => error.toString(),
            '错误详情',
            contains('替换失败'),
          ),
        ),
      );
      for (final song in songs) {
        expect(await fileDigest(File(path.join(root, song.file))), song.digest);
      }
    } finally {
      expect(Process.runSync('attrib.exe', ['-R', locked]).exitCode, 0);
    }
  }
  final backup = await writeTags((root: root, changes: changes));
  for (final song in songs) {
    final original = File(path.join(backup, song.file)),
        written = File(path.join(root, song.file));
    final ext = path.extension(song.file);
    expect(await fileDigest(original), song.digest);
    final header = TagHeader(written, ext);
    final before = TagHeader(original, ext);
    expect(
      await fileDigest(original, before.audioStart),
      await fileDigest(written, header.audioStart),
    );
    expect(readMetadata(written, getImage: false).title, patch['title']);
    expect(
      readArtwork(written.path),
      orderedEquals(readArtwork(original.path)!),
    );
    for (final key in patch.keys) {
      expect(header.values[key], patch[key]);
    }
  }
  final rescanned = await scanIndex((root: root, targets: <String>{}));
  expect(
    rescanned.catalog.tracks.map((song) => song.id),
    songs.map((song) => song.id),
  );
  expect(
    rescanned.catalog.tracks.every((song) => song.title == '山河与海'),
    isTrue,
  );
}
