// 文件名：library_test.dart。功能：验证真实目录监听、旧项目升级和智能库交互。用途：仅修改本次测试创建的临时项目。
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:diylisten/library_monitor.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/smart_library.dart';
import 'package:diylisten/smart_editor.dart';

// 注册规则、迁移和Windows文件系统回归验证。
void main() {
  test('自定义库按来源、合唱、格式、评分和全部或任一条件筛选', matchRules);
  testWidgets('实际录入多条条件并保存，支持中文输入和实时预览', editRules);
  test('旧JSON只导入一次，属性、评分、规则和改名在重开后保留', migration);
  test(
    '真实目录通知驱动歌曲、歌词、封面及子目录增删改名',
    liveChanges,
    skip: !Directory('../music').existsSync(),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

// 测试目录在系统临时目录下独立生成，永远不在原目录中做改名或写入测试。
Directory workspace() {
  final folder = Directory.systemTemp.createTempSync('diylisten-monitor-');
  for (final name in formats.keys) {
    Directory(path.join(folder.path, name)).createSync();
  }
  // 临时项目通过固定引用清理，避免根据用户目录推算删除路径。
  Future<void> cleanup() async {
    await folder.delete(recursive: true);
  }

  addTearDown(cleanup);
  return folder;
}

// 确保目录“收藏”不匹配“收藏夹”，合唱拆分后仍可同时要求格式和评分。
void matchRules() {
  final source = path.join('music', '收藏');
  final song = Track(path.join(source, '专辑', '测试.flac'), '星河', '甲、乙', '深夜')
    ..rating = 4;
  final rules = [
    const Criterion(Field.artist, Comparison.equal, '乙'),
    const Criterion(Field.format, Comparison.equal, 'flac'),
    const Criterion(Field.rating, Comparison.atLeast, '4'),
  ];
  final library = SmartLibrary('偏好', rules, folder: source);
  expect(library.matches(song), isTrue);
  expect(
    library.matches(
      Track(path.join('music', '收藏夹', '测试.flac'), '星河', '甲、乙', '深夜')
        ..rating = 5,
    ),
    isFalse,
  );
  song.rating = 3;
  expect(library.matches(song), isFalse);
  expect(SmartLibrary('任一', rules, matchAll: false).matches(song), isTrue);
  expect(
    const Criterion(Field.album, Comparison.contains, '夜').matches(song),
    isTrue,
  );
}

// 用组件测试操作真实对话框，保证条件输入和保存回传有效。
Future<void> editRules(WidgetTester tester) async {
  SmartLibrary? result;
  // 在测试路由上打开智能库编辑器，收集确认结果。
  Widget host(BuildContext context) {
    return TextButton(
      onPressed: () async {
        result = await showDialog<SmartLibrary>(
          context: context,
          builder: (_) => SmartEditor(
            tracks: [Track(path.join('music', '测试.flac'), '月亮', '甲、乙', '故乡')],
            libraries: const [],
          ),
        );
      },
      child: const Text('打开'),
    );
  }

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: Builder(builder: host)),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, '合唱收藏');
  await tester.enterText(find.byType(TextFormField).first, '乙');
  await tester.pumpAndSettle();
  await tester.tap(find.text('添加条件'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextFormField).last, '故乡');
  await tester.pumpAndSettle();
  expect(find.textContaining('当前匹配1首歌曲'), findsOneWidget);
  await tester.tap(find.text('保存'));
  await tester.pumpAndSettle();
  expect(result?.name, '合唱收藏');
  expect(result?.criteria.length, 2);
}

// 使用临时文件模拟缺失标签、旧配置和用户改名，检查完整性及持久化。
Future<void> migration() async {
  final root = workspace().path;
  final song = path.join('music', '秋-甲.mp3'),
      picture = path.join('cover', '图.jpg');
  final legacy = File(path.join(root, 'DIYListen.settings.json'));
  final original = jsonEncode({
    song: {
      'title': '秋日',
      'artist': '甲',
      'album': '金色',
      'rating': 3,
      'cover': picture,
    },
  });
  legacy.writeAsStringSync(original);
  File(path.join(root, song)).writeAsStringSync('test-audio');
  File(path.join(root, picture)).writeAsStringSync('test-cover');
  final first = await scanIndex((root: root, targets: <String>{}));
  final track = first.catalog.tracks.single;
  expect(track.title, '秋日');
  expect(track.rating, 3);
  expect(track.manualCover, picture);
  final store = LibraryStore(root);
  final id = store.saveLibrary(
    const SmartLibrary('我的库', [
      Criterion(Field.title, Comparison.contains, '秋'),
    ]),
  );
  store.edit(track.id, '秋夜', '甲', '金色', picture, null);
  store.rate(track.id, 5);
  store.close();
  final renamed = path.join('music', '新文件.mp3');
  File(path.join(root, song)).renameSync(path.join(root, renamed));
  File(path.join(root, picture)).renameSync(path.join(root, 'cover', '新图.png'));
  final next = await scanIndex((root: root, targets: <String>{}));
  expect(next.renamed, 2);
  final updated = next.catalog.tracks.single;
  expect(updated.id, track.id);
  expect(updated.rating, 5);
  expect(updated.title, '秋夜');
  expect(updated.manualCover, path.join('cover', '新图.png'));
  final reopened = LibraryStore(root);
  try {
    expect(reopened.libraries().single.matches(updated), isTrue);
    reopened.saveLibrary(
      SmartLibrary('已修改', const [
        Criterion(Field.rating, Comparison.atLeast, '4'),
      ], id: id),
    );
    expect(reopened.libraries().single.name, '已修改');
    reopened.removeLibrary(id);
    expect(reopened.libraries(), isEmpty);
    expect(reopened.track(track.id).rating, 5);
    expect(
      reopened.db.select('PRAGMA integrity_check').single.values.first,
      'ok',
    );
    expect(legacy.readAsStringSync(), original);
  } finally {
    reopened.close();
  }
}

// 通过真实目录通知而非调用刷新验证自动发现和移除。事件超时即失败。
Future<void> liveChanges() async {
  final root = workspace().path;
  final updates = <ScanResult>[], errors = <Object>[];
  // 记录监听器提交的实际快照和音频解析次数。
  Future<void> capture(ScanResult update) async {
    updates.add(update);
  }

  final monitor = LibraryMonitor(root, capture, errors.add);
  addTearDown(monitor.close);
  await monitor.start();
  expect(updates.single.catalog.tracks, isEmpty);
  final watch = Stopwatch()..start();
  // 等待新事件满足目标，定时兜底为两分钟，测试上限远低于该周期。
  Future<ScanResult> waitFor(
    String label,
    bool Function(ScanResult) matches,
  ) async {
    while (watch.elapsedMilliseconds < 12000) {
      if (errors.isNotEmpty) fail(errors.toString());
      if (matches(updates.last)) {
        final result = updates.last;
        print(
          '$label ${watch.elapsedMilliseconds}ms | checked=${result.checked}, reads=${result.tagReads}',
        );
        watch.reset();
        return result;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('$label未收到预期事件，实际收到${updates.length}批，错误为$errors');
  }

  final source = Directory('../music').listSync().whereType<File>().firstWhere(
    (file) => file.path.endsWith('.mp3'),
  );
  final file = await source.copy(path.join(root, 'music', '样本.mp3'));
  final first = await waitFor(
    '新增音频',
    (result) => result.catalog.tracks.length == 1,
  );
  expect(first.tagReads, 1);
  final id = first.catalog.tracks.first.id;
  final lyric = await Directory(
    '../lyric',
  ).listSync().whereType<File>().first.copy(path.join(root, 'lyric', '样本.lrc'));
  final picture = await Directory('../cover')
      .listSync()
      .whereType<File>()
      .first
      .copy(path.join(root, 'cover', '样本.webp'));
  final resources = await waitFor(
    '新增歌词和封面',
    (result) =>
        result.catalog.lyrics.files.length == 1 &&
        result.catalog.covers.files.length == 1,
  );
  expect(resources.tagReads, 0);
  await lyric.writeAsString('[00:01.00]临时测试');
  final change = await waitFor(
    '原位更新歌词',
    (result) =>
        result != resources &&
        result.changed.contains(path.join('lyric', '样本.lrc')),
  );
  expect(change.tagReads, 0);
  expect(change.checked, 1);
  final moved = await file.rename(path.join(root, 'music', '改名.mp3'));
  final rename = await waitFor(
    '音频改名',
    (result) =>
        result.catalog.tracks.firstOrNull?.file == path.join('music', '改名.mp3'),
  );
  expect(rename.catalog.tracks.first.id, id);
  final other = Directory('../music').listSync().whereType<File>().firstWhere(
    (item) => item.path.endsWith('.mp3') && item.path != source.path,
  );
  final before = rename.catalog.tracks.first.title;
  await other.copy(moved.path);
  final changed = await waitFor(
    '替换音频',
    (result) =>
        result.catalog.tracks.firstOrNull?.title != before &&
        result.tagReads == 1,
  );
  expect(changed.catalog.tracks.single.id, id);
  final nested = await Directory(path.join(root, 'music', '专辑')).create();
  await source.copy(path.join(nested.path, '第二首.mp3'));
  await waitFor('新增子目录', (result) => result.catalog.tracks.length == 2);
  await nested.rename(path.join(root, '移出'));
  await waitFor('移出子目录', (result) => result.catalog.tracks.length == 1);
  await picture.rename(path.join(root, '移出图片.webp'));
  await lyric.rename(path.join(root, '移出歌词.lrc'));
  await moved.rename(path.join(root, '移出歌曲.mp3'));
  await waitFor(
    '移出三类资源',
    (result) =>
        result.catalog.tracks.isEmpty &&
        result.catalog.covers.files.isEmpty &&
        result.catalog.lyrics.files.isEmpty,
  );
  expect(errors, isEmpty);
}
