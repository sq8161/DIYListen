// 文件名：lyric_browser_test.dart。功能：验证两个歌词区域的预览手势和桌面双行绘制。用途：防止未确认跳转和窗口换行回归。
import 'dart:typed_data';
import 'package:diylisten/lyric_browser.dart';
import 'package:diylisten/lyric_painter.dart';
import 'package:diylisten/lyric_settings.dart';
import 'package:diylisten/lyrics.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// 同时覆盖窄侧栏和放大播放页，测试独立于音频设备。
void main() {
  for (final expanded in [false, true]) {
    final page = expanded ? '播放页' : '首页';
    testWidgets(
      '$page滚轮跨越视区，仅确认才按校准时间跳转',
      (tester) => wheelPreview(tester, expanded),
    );
    testWidgets(
      '$page鼠标拖动松手不跳转，允许取消和超时恢复',
      (tester) => dragPreview(tester, expanded),
    );
  }
  testWidgets('点击只预选，换歌、校准与重新绑定不会遗留确认动作', replaceLyrics);
  testWidgets('时间标记空行不可选，首尾越界安全', emptyAndEdges);
  test('前奏、间奏及末尾的预读跳过空行且不重复首句', followingLine);
  test('旧项目默认单行，新增布局持久化且不破坏原样式', layoutSettings);
  test('像素验证双行居中、上左下右及末句无残留', doublePixels);
}

// 每行相隔两秒，使用非整秒偏移确保不会误用画面上取整的时间。
List<LyricLine> samples() =>
    List.generate(30, (index) => LyricLine(index * 2000, '歌词第$index句'));

// 固定边界、样式和校准信息，允许播放时钟继续行进而不替换歌词列表。
Widget previewPage(
  List<LyricLine> lines,
  List<Duration> seeks,
  bool expanded, {
  int position = 6300,
  int delay = 250,
}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: expanded ? 500 : 232,
        height: expanded ? 500 : 162,
        child: LyricBrowser(
          lines: lines,
          frame: lyricFrame(lines, position, delay),
          delay: delay,
          expanded: expanded,
          style: LyricSettings(),
          onConfirm: seeks.add,
        ),
      ),
    ),
  ),
);

// 在真实组件范围派发鼠标滚轮事件，检验指针信号与手势共存。
Future<void> wheel(WidgetTester tester, double delta) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      position: tester.getCenter(find.byType(LyricBrowser)),
      scrollDelta: Offset(0, delta),
    ),
  );
  await tester.pump();
}

// 多次滚动后实际播放已经换句，确认仍指向预览行且只回调一次。
Future<void> wheelPreview(WidgetTester tester, bool expanded) async {
  final lines = samples();
  final seeks = <Duration>[];
  await tester.pumpWidget(previewPage(lines, seeks, expanded));
  for (int pass = 0; pass < 8; pass++) {
    await wheel(tester, 100);
  }
  await tester.pumpWidget(previewPage(lines, seeks, expanded, position: 14000));
  expect(seeks, isEmpty);
  expect(find.text('歌词第11句'), findsOneWidget);
  final action = find.byTooltip('确认跳转到00:22');
  expect(
    tester.getCenter(action).dx,
    greaterThan(tester.getCenter(find.text('歌词第11句')).dx),
  );
  await tester.tap(action);
  await tester.pump();
  expect(seeks, [const Duration(milliseconds: 22250)]);
  expect(find.byIcon(Icons.check_rounded), findsNothing);
}

// 拖动和释放只定位。取消、超时都不该触发播放器命令。
Future<void> dragPreview(WidgetTester tester, bool expanded) async {
  final seeks = <Duration>[];
  await tester.pumpWidget(previewPage(samples(), seeks, expanded));
  final origin = tester.getCenter(find.byType(LyricBrowser));
  final pointer = await tester.startGesture(
    origin,
    kind: PointerDeviceKind.mouse,
  );
  for (int move = 1; move <= 7; move++) {
    await pointer.moveTo(origin - Offset(0, move * 19));
    await tester.pump();
  }
  await pointer.up();
  await tester.pump();
  expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  expect(find.text('00:06'), findsNothing);
  expect(seeks, isEmpty);
  await tester.tap(find.byIcon(Icons.close_rounded));
  await tester.pump();
  expect(find.byIcon(Icons.check_rounded), findsNothing);
  await wheel(tester, -100);
  await tester.pump(const Duration(seconds: 8));
  expect(find.byIcon(Icons.check_rounded), findsNothing);
  expect(seeks, isEmpty);
}

// 选中期间重新载入文件和修改延迟均使旧时间失效。
Future<void> replaceLyrics(WidgetTester tester) async {
  final lines = samples();
  final seeks = <Duration>[];
  await tester.pumpWidget(previewPage(lines, seeks, false));
  await tester.tap(find.text('歌词第4句'));
  await tester.pump();
  expect(find.byTooltip('确认跳转到00:08'), findsOneWidget);
  await tester.pumpWidget(previewPage(lines, seeks, false, delay: 1200));
  expect(find.byIcon(Icons.check_rounded), findsNothing);
  await wheel(tester, 100);
  await tester.pumpWidget(previewPage(samples(), seeks, false, delay: 1200));
  expect(find.byIcon(Icons.check_rounded), findsNothing);
  expect(seeks, isEmpty);
}

// 只显示有文字的行，滚动到底部后仍可回到首句，负偏移不越过零点。
Future<void> emptyAndEdges(WidgetTester tester) async {
  final seeks = <Duration>[];
  final lines = parseLrc('[00:00]第一句\n[00:02]\n[00:03]末句');
  await tester.pumpWidget(previewPage(lines, seeks, false, delay: -300));
  await wheel(tester, 5000);
  expect(find.byTooltip('确认跳转到00:02'), findsOneWidget);
  await wheel(tester, -5000);
  await tester.tap(find.byTooltip('确认跳转到00:00'));
  await tester.pump();
  expect(seeks, [Duration.zero]);
  await tester.pumpWidget(previewPage([LyricLine(0, '')], seeks, false));
  await wheel(tester, 100);
  expect(find.byIcon(Icons.check_rounded), findsNothing);
}

// 不使用歌词文本反查索引，重复副歌按时间顺序预读。
void followingLine() {
  final lines = parseLrc('[00:01]甲\n[00:02]\n[00:03]乙\n[00:04]甲');
  expect(nextLyric(lines, -1), '乙');
  expect(nextLyric(lines, 0), '乙');
  expect(nextLyric(lines, 2), '甲');
  expect(nextLyric(lines, 3), isEmpty);
  expect(nextLyric([], -1), isEmpty);
}

// 历史JSON缺少布局字段时必须保留原字号和锁定状态。
void layoutSettings() {
  final old =
      (LyricSettings()
            ..size = 64
            ..locked = true)
          .toJson()
        ..remove('layout');
  final style = LyricSettings.restore(old);
  expect(style.layout, DesktopLayout.single);
  expect(style.windowHeight, 106);
  expect(style.size, 64);
  expect(style.locked, isTrue);
  for (final layout in DesktopLayout.values) {
    style.layout = layout;
    expect(LyricSettings.restore(style.toJson()).layout, layout);
  }
  expect(style.windowHeight, greaterThan(170));
  expect(
    LyricSettings.restore({...old, 'layout': 'future'}).layout,
    DesktopLayout.single,
  );
}

// 统计每一行可见像素的左右边界，锁定模式下没有背景干扰。
double? midpoint(Uint8List pixels, int width, int start, int end) {
  int left = width, right = -1;
  for (int y = start; y < end; y++) {
    for (int x = 0; x < width; x++) {
      if (pixels[(width * y + x) * 4 + 3] == 0) continue;
      if (x < left) left = x;
      if (x > right) right = x;
    }
  }
  return right < 0 ? null : (left + right) / 2;
}

// 同一组文字在两种双行模式下应落在不同水平位置，末句下方恢复透明。
Future<void> doublePixels() async {
  final style = LyricSettings()
    ..locked = true
    ..layout = DesktopLayout.center;
  final height = style.windowHeight;
  final split = height ~/ 2 + 7;
  final center = await desktopPixels(
    style,
    'ABC',
    .5,
    600,
    height,
    1,
    following: 'DEF',
  );
  expect(midpoint(center, 600, 0, split), closeTo(300, 8));
  expect(midpoint(center, 600, split, height), closeTo(300, 8));
  style.layout = DesktopLayout.staggered;
  final sides = await desktopPixels(
    style,
    'ABC',
    .5,
    600,
    height,
    1,
    following: 'DEF',
  );
  expect(midpoint(sides, 600, 0, split), lessThan(150));
  expect(midpoint(sides, 600, split, height), greaterThan(450));
  final end = await desktopPixels(style, 'ABC', .5, 600, height, 1);
  expect(midpoint(end, 600, split, height), isNull);
}
