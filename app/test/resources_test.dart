// 文件名：resources_test.dart。功能：验证多源评分、时间轴、草稿、资源清单与音频分段。用途：不联网即可复现编辑和分类的边界条件。
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:diylisten/catalog.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/cover_search.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/lyrics.dart';
import 'package:diylisten/lyric_workshop.dart';
import 'package:diylisten/lyric_timeline.dart';
import 'package:diylisten/resource_center.dart';
import 'package:diylisten/resource_search.dart';
import 'package:diylisten/vocal_separation.dart';

// 分类用合成数据，窗口测试不加载实际播放器或发起联网。
void main() {
  testWidgets('批量封面和管理中心可在小窗口使用', pages);
  test('匹配简繁、英文别名与版本后缀', matching);
  test('时间轴边缘缩放、批量偏移、拆句和增强LRC往返', timing);
  test('纯文本、低可信度、失效与闲置资源独立核对', resources);
  test('重开数据库恢复未打轴和逐字草稿，替换音频后忽略', persist, skip: !Platform.isWindows);
  test('排除长前奏和间奏，保留短停顿', segments);
  testWidgets('拖动歌词块主体及边缘时单次提交', drag);
}

// 只有同一歌手的别名能够补回歌手分，保留版本后缀惩罚。
void matching() {
  final song = Track('a', '夜空', '歌手', '专辑')..raw = {'duration': '138000'};
  const hit = LyricMatch(
    11,
    '夜空',
    'Singer',
    '专辑',
    138,
    '[00:00]甲<00:01>乙',
    true,
  );
  expect(hit.precision, '逐字');
  expect(hit.score(song, ['Singer']), greaterThan(hit.score(song)));
  expect(similarity('夜空', '夜空（Live）'), lessThan(1));
  if (Platform.isWindows) expect(similarity('專輯', '专辑'), 1);
}

// 校验微调不会丢失内嵌的字级时间或人工设置的句尾。
void timing() {
  final initial = LyricLine(1000, '甲乙', [
    (start: 1000, text: '甲'),
    (start: 2000, text: '乙'),
  ]);
  final scaled = stretchLine(initial, 3000, 500, 1500);
  expect(scaled.parts.last.start, 1000);
  final lines = [scaled, LyricLine(3000, '丙', [], 4100, true)];
  final moved = moveRange(lines, 0, 1, 300, 5000);
  expect(moved.first.end, 1800);
  expect(() => moveRange(lines, 0, 0, 2500, 5000), throwsFormatException);
  final source = exportLyrics((lines: moved, cursor: 0, origin: 1), 5000);
  final restored = draftLines(source);
  expect(restored.first.end, 1800);
  expect(restored.first.parts.last.start, 1300);
  expect(restored.last.estimated, isTrue);
  expect(splitLine(restored, 0, 1, 5000).length, 3);
  expect(restored.first.progress(1810, 3300), 1);
}

// 资源检查必须区分不同来源和状态，不能把未用文件自动删除。
void resources() {
  final track = Track('music/a.mp3', '单曲', '歌手', '');
  final files = ResourceIndex({'歌手-单曲.lrc', '歌手-单曲.txt'});
  expect(track.lyric(files).file, '歌手-单曲.lrc');
  track.manualLyric = '歌手-单曲.txt';
  expect(track.lyric(files).file, '歌手-单曲.txt');
  final dir = Directory.systemTemp.createTempSync('resources-');
  addTearDown(() => dir.deleteSync(recursive: true));
  File(path.join(dir.path, 'a.txt')).writeAsStringSync('未打轴');
  File(
    path.join(dir.path, 'b.lrc'),
  ).writeAsStringSync('[dl:0,0,1]\n[00:01]待检查');
  final songs = [
    for (int i = 1; i <= 3; i++)
      Track('$i', '$i', '', '')
        ..id = i
        ..manualLyric = ['a.txt', 'b.lrc', 'gone.lrc'][i - 1],
  ];
  final snapshot = inventory((
    root: dir.path,
    catalog: Catalog(
      songs,
      ResourceIndex({'unbound.png'}),
      ResourceIndex({'a.txt', 'b.lrc'}),
      [],
    ),
  ));
  expect(snapshot.groups['纯文本歌词'], [1]);
  expect(snapshot.groups['待校正歌词'], [2]);
  expect(snapshot.groups['失效绑定'], [3]);
  expect(snapshot.unused, ['unbound.png']);
}

// 使用现有数据库连接验证断点编辑不修改正式歌词。
void persist() {
  final folder = Directory.systemTemp.createTempSync('drafts-');
  addTearDown(() => folder.deleteSync(recursive: true));
  final store = LibraryStore(folder.path);
  DraftStore(store.db).write(2, 'abc', (
    lines: [
      LyricLine(-1, '待标记'),
      LyricLine(300, '甲', [(start: 300, text: '甲')], 450, true),
    ],
    cursor: 1,
    origin: -1,
  ));
  store.db.dispose();
  final reopened = LibraryStore(folder.path);
  try {
    final saved = DraftStore(reopened.db);
    expect(saved.read(2, 'abc')!.lines.first.start, -1);
    expect(saved.read(2, 'abc')!.lines.last.estimated, isTrue);
    expect(saved.read(2, 'abc')!.lines.last.parts.single.start, 300);
    expect(saved.read(2, 'new'), isNull);
    saved.clear(2);
    expect(saved.read(2, 'abc'), isNull);
  } finally {
    reopened.db.dispose();
  }
}

// 合成两个相隔三秒的演唱段落，验证间奏不参与字数分配。
void segments() {
  final pcm = Int16List(16000 * 10)
    ..fillRange(32000, 64000, 3000)
    ..fillRange(112000, 144000, 5000);
  final active = singingFrames(pcm, 0, 10000);
  expect(active.first, 2000);
  expect(active.last, 8900);
  expect(active.contains(5000), isFalse);
  expect(singingFrames(Int16List(160000), 0, 10000), isEmpty);
}

// 真实指针事件验证拖动方向、命中边界及回调数量。
Future<void> drag(WidgetTester tester) async {
  final changes = <LyricLine>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 600,
          height: 90,
          child: WaveTimeline(
            [],
            [LyricLine(1000, '第一句', [], 3000), LyricLine(6000, '第二句')],
            10000,
            0,
            0,
            (_) {},
            (i, l) => changes.add(l),
          ),
        ),
      ),
    ),
  );
  final center = tester.getCenter(find.text('第一句'));
  await tester.dragFrom(center, const Offset(60, 0));
  await tester.pumpAndSettle();
  expect(changes.single.start, greaterThan(1000));
  expect(changes.single.end! - changes.single.start, 2000);
  await tester.dragFrom(Offset(176, center.dy), const Offset(60, 0));
  await tester.pumpAndSettle();
  expect(changes.length, 2);
  expect(changes.last.start, 1000);
  expect(changes.last.end, greaterThan(3000));
}

// 最小模型只提供页面读取的属性，不启动真实播放器。
class _PanelLibrary extends Fake implements LibraryModel {
  @override
  final String root = '.';
  @override
  final Catalog catalog = Catalog(
    [Track('a', '甲', '歌手', '专辑')..id = 1, Track('b', '乙', '歌手', '专辑')..id = 2],
    ResourceIndex({}),
    ResourceIndex({}),
    [],
  );
}

// 通过普通窗口尺寸检查批量选择器和资源中心布局，不触发搜索。
Future<void> pages(WidgetTester tester) async {
  final model = _PanelLibrary();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Column(
            children: [
              TextButton(
                onPressed: () =>
                    coverSearch(context, model, model.catalog.tracks),
                child: const Text('图片'),
              ),
              TextButton(
                onPressed: () => resourceReport(context, model),
                child: const Text('资源'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('图片'));
  await tester.pumpAndSettle();
  expect(find.text('全部查找'), findsOneWidget);
  await tester.tap(find.text('关闭'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('资源'));
  await tester.pumpAndSettle();
  expect(find.text('资源管理中心'), findsOneWidget);
  await tester.tap(find.text('下载任务'));
  await tester.pumpAndSettle();
  expect(find.text('本次会话暂无任务'), findsOneWidget);
  await tester.tap(find.byTooltip('关闭'));
  await tester.pumpAndSettle();
}
