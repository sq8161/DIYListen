// 文件名：library_tools_test.dart。功能：验证高级筛选、动态智能库与歌单交换。用途：在临时项目和只读样本上防止误配、覆盖及播放队列变化。
import 'dart:io';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/collections.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/playback.dart';
import 'package:diylisten/playlist_files.dart';
import 'package:diylisten/smart_editor.dart';
import 'package:diylisten/smart_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path/path.dart' as path;
import 'stable_test.dart' show fixture, workspace;

// 有本机媒体后端时额外验证临时筛选，真实歌曲只读路径，不修改标签或曲库。
void main() {
  test('数值边界、排除合唱成员与动态资源状态', matchFields);
  test('歌单匹配拒绝远程地址，同名候选不自动写入，首次出现顺序去重', paths);
  test('新增规则重开后保留，导入歌单失败不留下空歌单', transactions);
  testWidgets('临时筛选分别预览当前结果和建库结果', filterEditor);
  final backend = File('build/windows/x64/runner/Release/libmpv-2.dll');
  test(
    '叠加搜索和筛选，切换来源后清除，保留播放快照',
    () => filterModel(backend),
    skip: !Platform.isWindows || !backend.existsSync(),
  );
  test(
    '用户曲目M3U8导出再导入完整保持顺序，重名不覆盖',
    sampleLists,
    skip: !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
  );
}

// 对同一首歌修改统计、收藏与绑定，验证规则读取最新索引。
void matchFields() {
  final song = Track(path.join('music', '实验.flac'), '实验', '甲、乙', '')
    ..id = 7
    ..raw = {
      'genre': '流行、摇滚',
      'duration': '120003',
      'year': '2022-08',
      'art': '1',
    };
  final context = RuleContext(
    catalog: Catalog([song], ResourceIndex({}), ResourceIndex({}), []),
    favorites: {7: 22},
    stats: {7: TrackStats(plays: 4)},
  );
  const library = SmartLibrary('精选', [
    Criterion(Field.year, Comparison.atLeast, '2020'),
    Criterion(Field.duration, Comparison.atMost, '120'),
    Criterion(Field.genre, Comparison.equal, '摇滚'),
    Criterion(Field.favorite, Comparison.equal, 'yes'),
    Criterion(Field.plays, Comparison.atLeast, '4'),
    Criterion(Field.lyrics, Comparison.equal, 'no'),
    Criterion(Field.cover, Comparison.equal, 'yes'),
    Criterion(Field.album, Comparison.empty, ''),
    Criterion(Field.filename, Comparison.contains, '实验'),
  ]);
  expect(library.matches(song, context), isTrue);
  expect(
    const Criterion(Field.artist, Comparison.excludes, '甲').matches(song),
    isFalse,
  );
  expect(
    const Criterion(Field.genre, Comparison.notEqual, '流行').matches(song),
    isFalse,
  );
  expect(const Criterion(Field.rating, Comparison.atMost, '6').valid, isFalse);
  expect(const Criterion(Field.plays, Comparison.atLeast, '-1').valid, isFalse);
  context.stats[7]!.plays = 3;
  expect(library.matches(song, context), isFalse);
  context.stats[7]!.plays = 4;
  song.manualCover = '';
  expect(library.matches(song, context), isFalse);
  song.manualCover = null;
  context.favorites.clear();
  expect(library.matches(song, context), isFalse);
}

// 使用含空格和中文的嵌套路径，验证注释、BOM、跨目录路径及歧义回退。
void paths() {
  final root = workspace().path;
  final first = Track(path.join('music', '甲', '同名 1.flac'), '首曲', '甲', '')
    ..id = 1;
  final second = Track(path.join('music', '乙', '同名 1.flac'), '次曲', '乙', '')
    ..id = 2;
  final uri = Uri.file(path.join(root, first.file));
  final parsed = parsePlaylist(
    '\ufeff#EXTM3U\r\n#EXTINF:3,歌曲\r\n..\\music\\乙\\同名 1.flac\n$uri\nmusic/甲/同名 1.flac\n同名 1.flac\n缺失.mp3\nhttps://example.org/同名 1.flac\n//server/music/同名 1.flac',
    path.join(root, 'lists', '例子.m3u'),
    root,
    [first, second],
  );
  expect(parsed.ignored, 2);
  expect(parsed.entries, hasLength(5));
  expect(parsed.entries[3].choices, hasLength(2));
  expect(parsed.entries[3].selected, isNull);
  expect(parsed.entries.last.choices, isEmpty);
  expect(parsed.selected, [second, first]);
  parsed.entries.first.selected = null;
  parsed.entries[3].selected = second;
  expect(parsed.selected, [first, second]);
}

// 模拟成员写入异常并重开SQLite库，检查歌单和规则边界。
Future<void> transactions() async {
  final plan = await fixture();
  final store = LibraryStore(plan.root);
  final ids = plan.tracks.map((song) => song.id).toList();
  try {
    store.saveLibrary(
      const SmartLibrary('从未播放', [
        Criterion(Field.plays, Comparison.equal, '0'),
      ]),
    );
    final lists = Collections(store.db);
    final id = lists.importList('  导入  ', [...ids, ids.first]);
    expect(lists.lists[id]!.ids, ids);
    expect(() => lists.importList('导入', ids), throwsFormatException);
    expect(
      () => lists.importList('失败', [ids.first, -999]),
      throwsA(isA<Exception>()),
    );
    expect(
      Collections(store.db).lists.values.any((list) => list.name == '失败'),
      isFalse,
    );
  } finally {
    store.close();
  }
  final reopened = LibraryStore(plan.root);
  try {
    expect(reopened.libraries().last.matches(plan.tracks.first), isTrue);
    expect(Collections(reopened.db).lists.values.last.ids, ids);
  } finally {
    reopened.close();
  }
}

// 直接操作界面，确认应用不需要名称，保存为独立智能库时需要名称。
Future<void> filterEditor(WidgetTester tester) async {
  final songs = [
    for (final name in ['甲', '乙']) Track('music/$name.mp3', name, '歌手', ''),
  ];
  SmartLibrary? result;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<SmartLibrary>(
                context: context,
                builder: (_) => SmartEditor(
                  tracks: songs,
                  currentTracks: [songs.first],
                  libraries: const [],
                ),
              );
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextFormField).first, '歌手');
  await tester.pumpAndSettle();
  expect(find.textContaining('当前列表匹配1首 · 另存为智能库匹配2首'), findsOneWidget);
  await tester.tap(find.text('应用筛选'));
  await tester.pumpAndSettle();
  expect(result!.name, isEmpty);
  expect(result!.criteria.single.value, '歌手');
}

// 模拟已有搜索和已开始播放的列表，筛选仅改变展示的曲目。
Future<void> filterModel(File backend) async {
  MediaKit.ensureInitialized(libmpv: backend.absolute.path);
  final model = LibraryModel(workspace().path);
  try {
    for (int id = 1; id <= 3; id++) {
      model.tracksById[id] =
          Track('music/$id.mp3', '标题', id == 1 ? '甲' : '乙', '')
            ..id = id
            ..rating = id;
    }
    model.queue.replace([1, 2, 3], 1);
    model.query = '乙';
    model.applyFilter(
      const SmartLibrary('', [Criterion(Field.rating, Comparison.atMost, '2')]),
    );
    expect(model.visible.single.id, 2);
    expect(model.filteredSongs(ignoreTemporary: true), hasLength(2));
    model.choose('');
    expect(model.visible, hasLength(3));
    expect(model.queue.order, [1, 2, 3]);
  } finally {
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 450));
  }
}

// 不触碰原始数据库，只向临时目录导出两次并核对歌曲路径。
Future<void> sampleLists() async {
  final root = Directory('..').absolute.path, folder = workspace().path;
  final tracks = <Track>[];
  for (final file in Directory(
    '../music',
  ).listSync(recursive: true, followLinks: false).whereType<File>()) {
    final relative = path.relative(file.path, from: '..');
    if (supported(relative))
      tracks.add(readTrack('..', relative, [])..id = tracks.length + 1);
  }
  expect(tracks, isNotEmpty);
  final songs = tracks.reversed.toList();
  final output = await exportPlaylist(root, folder, '测试/往返', songs);
  final second = await exportPlaylist(root, folder, '测试/往返', tracks);
  expect(second.path, isNot(output.path));
  final preview = parsePlaylist(
    await readPlaylist(output),
    output.path,
    root,
    tracks,
  );
  expect(preview.selected, songs);
  expect(preview.ignored, 0);
  print('playlist checked=${songs.length}');
}
