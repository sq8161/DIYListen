// 文件名：music_wall_test.dart。功能：验证分组、卡片点击和动态取色。用途：防止合唱重复、队列顺序丢失或无色封面覆盖手动主题。
import 'dart:typed_data';
import 'package:diylisten/artwork_color.dart';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/music_wall.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// 使用内存标签和模拟像素验证浏览逻辑，不依赖个人曲库。
void main() {
  test('合唱按成员去重，缺失标签保留，分组继承浏览顺序', grouping);
  test('忽略透明、灰度与极暗像素，按主色聚类', colors);
  testWidgets('专辑卡片区分查看和播放，缺图时使用组内其他封面', cardActions);
  testWidgets('损坏的封面回退手动主题', invalidImage);
}

// 用反序曲目确保分类过程不会按文件名重新排序。
void grouping() {
  final duet = Track('z', '第三首', '甲、乙 & 甲', '合辑');
  final solo = Track('a', '第一首', '甲', '合辑');
  final missing = Track('n', '', '', '');
  final tracks = [duet, missing, solo];
  final artists = groupTracks(tracks, BrowseView.artists);
  expect(artists['甲'], [duet, solo]);
  expect(artists['乙'], [duet]);
  expect(artists[''], [missing]);
  expect(groupTracks(tracks, BrowseView.albums)['合辑'], [duet, solo]);
}

// 透明红色不能参与统计，蓝色主色应优先于单个绿色像素。
void colors() {
  final blank = [255, 0, 0, 0, 200, 200, 200, 255, 20, 0, 0, 255];
  expect(dominantColor(Uint8List.fromList(blank)), isNull);
  final pixels = Uint8List.fromList([
    ...blank,
    0,
    255,
    0,
    255,
    0,
    0,
    255,
    255,
    0,
    12,
    239,
    255,
  ]);
  expect(dominantColor(pixels), const Color(0xff0000ff));
}

// 小宽度下验证按钮手势不会同时触发父卡片的打开操作。
Future<void> cardActions(WidgetTester tester) async {
  final tracks = [
    Track('b', '首曲', '乙', '同名'),
    Track('a', '次曲', '甲', '同名')..manualCover = 'cover/p.png',
  ];
  List<Track>? played;
  String? opened;
  Track? shown;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 358,
          child: MusicWall(
            view: BrowseView.albums,
            groups: groupTracks(tracks, BrowseView.albums),
            covers: ResourceIndex({'cover/p.png'}),
            cover: (song, size) {
              shown = song;
              return const Icon(Icons.album);
            },
            open: (name) => opened = name,
            play: (songs) => played = songs,
          ),
        ),
      ),
    ),
  );
  expect(shown, tracks.last);
  await tester.tap(find.byTooltip('播放同名'));
  expect(played, tracks);
  expect(opened, isNull);
  await tester.tap(find.text('同名'));
  expect(opened, '同名');
}

// 解码错误只能影响配色，不能传递到播放和界面回调。
Future<void> invalidImage(WidgetTester tester) async {
  final value = await tester.runAsync(
    () => extractColor(Future.value(Uint8List.fromList([1, 2, 3]))),
  );
  expect(value, isNull);
}
