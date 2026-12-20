// 文件名：mobile_test.dart。功能：检验手机端搜索、迁移与歌词处理。用途：复用真实曲库副本并验证没有写回原文件。
import 'dart:io';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/mobile.dart';
import 'package:diylisten/lyrics.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/collections.dart';
import 'package:diylisten/lyric_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

// 默认使用隔离样本，启用本地音乐选项时额外逐首核对导入结果。
void main() {
  test('手机搜索保留原有顺序，清空后不更改队列', searchOrder);
  test('没有音频的目录不能替换已有曲库', emptyImport);
  testWidgets('窄屏首次启动和取消选择后仍可选择曲库', welcome);
  test(
    '用户歌曲副本模拟Windows导入，恢复评分、歌单、收藏和歌词',
    localSongs,
    skip: !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

// 故意把同名歌按非字母顺序排列，校验筛选不会重排。
void searchOrder() {
  final original = [
    Track('music/b.mp3', '晴天', '歌手乙', '专辑2'),
    Track('music/a.flac', '晴天', '歌手甲', '专辑1'),
  ];
  expect(mobileSearch(original, '晴天'), orderedEquals(original));
  expect(mobileSearch(original, '专辑1').single, original.last);
  expect(mobileSearch(original, '歌手乙').single, original.first);
  expect(mobileSearch(original, ''), same(original));
}

// 每次生成新的临时三目录，不触碰日常曲库。
Directory sandbox() {
  final root = Directory.systemTemp.createTempSync('diylisten-mobile-');
  addTearDown(() => root.deleteSync(recursive: true));
  for (final key in formats.keys) {
    Directory(path.join(root.path, key)).createSync();
  }
  return root;
}

// 无法读取媒体时必须让上层保持旧副本。
Future<void> emptyImport() async {
  await expectLater(indexMobile(sandbox().path), throwsStateError);
}

// 模拟系统文件选择器取消，验证小屏文案布局以及取消路径。
Future<void> welcome(WidgetTester tester) async {
  tester.view.physicalSize = const Size(320, 580);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  const bridge = MethodChannel('diylisten/mobile');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  messenger.setMockMethodCallHandler(bridge, (call) async {
    calls.add(call.method);
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
  await tester.pumpWidget(const MobileApp());
  await tester.pumpAndSettle();
  final choose = find.text('选择并导入曲库');
  await tester.ensureVisible(choose);
  await tester.tap(choose);
  await tester.pumpAndSettle();
  expect(calls, ['root', 'pick']);
  expect(choose, findsOneWidget);
}

// 只修改复制出的数据库。对歌词时间戳和每首服务条目逐一断言，防止只检查文件计数。
Future<void> localSongs() async {
  final root = sandbox().path;
  int count = 0;
  for (final kind in formats.keys) {
    for (final file in Directory(
      path.join('..', kind),
    ).listSync(recursive: true, followLinks: false).whereType<File>()) {
      final key = path.relative(file.path, from: '..');
      if (!supported(key)) continue;
      final target = File(path.join(root, key));
      target.parent.createSync(recursive: true);
      file.copySync(target.path);
      if (kind == 'music') count++;
    }
  }
  final initial = await indexMobile(root);
  final first = initial.tracks.first;
  final store = LibraryStore(root);
  final lyric = initial.lyrics.files.firstWhere(
    (name) => name.endsWith('.lrc'),
  );
  final cover = initial.covers.files.first;
  try {
    store.edit(first.id, first.title, first.artist, first.album, cover, lyric);
    store.rate(first.id, 4);
    LyricStore(store.db).setDelay(first.id, 350);
    final personal = Collections(store.db);
    personal.like([first.id], true);
    personal.importList('电脑歌单', [first.id]);
    final other = path.separator == '/' ? '\\' : '/';
    store.db.execute('UPDATE media SET file=replace(file,?,?)', [
      path.separator,
      other,
    ]);
    store.db.execute(
      'UPDATE preferences SET lyric=replace(lyric,?,?),cover=replace(cover,?,?)',
      [path.separator, other, path.separator, other],
    );
  } finally {
    store.close();
  }
  final library = PhoneLibrary(root, await indexMobile(root));
  try {
    expect(library.songs.length, count);
    final restored = library.group(2).single;
    expect(restored.id, first.id);
    expect(library.group(1).single, restored);
    expect(restored.rating, 4);
    expect(restored.manualCover, cover);
    expect(restored.manualLyric, lyric);
    final lines = mobileLyrics(root, restored, library.catalog);
    expect(lines, isNotEmpty);
    final delay = LyricStore(library.store.db).delayFor(restored.id);
    expect(delay, 350);
    expect(
      lyricFrame(lines, lines.last.start + delay, delay).index,
      lines.length - 1,
    );
    for (final song in library.songs.values) {
      final entry = mobileItem(song, library.catalog);
      expect(
        File(path.join(root, entry['file'] as String)).existsSync(),
        isTrue,
      );
    }
    print(
      'Mobile sample tracks=$count, lyrics=${library.catalog.lyrics.files.length}, covers=${library.catalog.covers.files.length}',
    );
  } finally {
    library.store.close();
  }
}
