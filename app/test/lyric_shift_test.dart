// 文件名：lyric_shift_test.dart。功能：验证全曲同步。用途：覆盖时间边界、偏移精度和真实歌词只读检查。
import 'dart:io';
import 'package:diylisten/lyric_shift.dart';
import 'package:diylisten/lyric_timeline.dart';
import 'package:diylisten/lyric_workshop.dart';
import 'package:diylisten/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// 默认运行离线样例，用户曲库测试只在显式开启时运行。
void main() {
  test('全曲前移跨过零秒时保留间距，逐字、标记和结束点一起移动', shiftEnhanced);
  test('整首偏移拒绝越界及未标记内容，原稿不变', boundaries);
  testWidgets('播放校准可累加、撤回、归零，拒绝负数和越界', calibrate);
  test(
    '项目LRC只读验证前移、后移及逐字时间',
    localLyrics,
    skip: !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
  );
}

// 另存后重新解析，避免只验证编辑器内存中的时间。
void shiftEnhanced() {
  final lines = draftLines(
    '[dl:1,4000,1]\n[00:00]曲名\n[00:02]前<00:03>后\n[00:05]尾声',
  );
  final draft = LyricDraft()..replace(lines);
  draft.replace(shiftSong(lines, -350, 6000));
  final moved = parseLrc(exportLyrics(draft.frame, 6000));
  expect(moved.map((line) => line.start), [-350, 1650, 4650]);
  expect(moved[1].parts.last.start, 2650);
  expect(moved[1].estimated, isTrue);
  expect(moved[1].end, 3650);
  draft.history(true);
  expect(draft.frame.lines, same(lines));
  draft.history(false);
  expect(draft.frame.lines.last.start, 4650);
  expect(shiftSong(lines, 125, 0).first.start, 125);
}

// 检验整曲超出音频、时间相差仅一毫秒和未打轴行的区别。
void boundaries() {
  final lines = draftLines('[00:00]标题\n[00:01]甲\n[00:03]乙');
  expect(() => shiftSong(lines, -3500, 4000), throwsFormatException);
  final original = draftLines('[offset:1]\n[00:00]标题\n[00:03]乙');
  expect(original.first.start, -1);
  expect(original.first.timed, isTrue);
  expect(shiftSong(original, 500, 4000).first.start, 499);
  expect(() => shiftSong(lines, 1000, 4000), throwsFormatException);
  expect(
    () => shiftSong([LyricLine(-1, '未打轴')], 500, 4000),
    throwsFormatException,
  );
  expect(lines.map((line) => line.start), [0, 1000, 3000]);
  expect(offsetLabel(-10500), '前移10.5秒');
  expect(offsetLabel(10000), '后移10秒');
  expect(shiftMillis('0.0001'), isNull);
}

// 以窄屏打开实际弹窗，确认前后移动方向和反复校准时的累计值。
Future<void> calibrate(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 730);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  int delay = 0;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              delay =
                  await showLyricShift(context, '测试曲目', current: delay) ??
                  delay;
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  // 每次点击等弹窗动画完成再读取状态。
  Future<void> press(String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  await press('打开');
  await tester.enterText(find.byType(TextField), '-1');
  await press('后移');
  expect(find.textContaining('请输入正数'), findsOneWidget);
  await tester.enterText(find.byType(TextField), '0.375');
  await press('前移');
  expect(delay, -375);
  await press('打开');
  await press('1秒');
  await press('后移');
  expect(delay, 625);
  await press('打开');
  await tester.enterText(find.byType(TextField), '60');
  await press('后移');
  expect(find.textContaining('不能超过'), findsOneWidget);
  await press('取消');
  expect(delay, 625);
  await press('打开');
  await press('归零');
  expect(delay, 0);
}

// 只在内存中移动时间轴。区分原文件未打轴和可移动的时间，不记录任何歌词正文。
void localLyrics() {
  final files = Directory('../lyric')
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((file) => file.path.toLowerCase().endsWith('.lrc'));
  int count = 0, ahead = 0, later = 0, unreadable = 0;
  for (final file in files) {
    count++;
    List<LyricLine> lines;
    try {
      lines = draftLines(file.readAsStringSync());
    } on FormatException {
      unreadable++;
      continue;
    }
    if (lines.isEmpty || lines.any((line) => !line.timed)) continue;
    final result = shiftSong(lines, 350, 0);
    later++;
    for (final (index, line) in lines.indexed) {
      expect(result[index].start, line.start + 350);
      expect(
        result[index].parts.map((part) => part.start),
        line.parts.map((part) => part.start + 350),
      );
    }
    if (lines.last.start < 350) continue;
    final forward = shiftSong(lines, -350, 0);
    expect(forward.last.start, lines.last.start - 350);
    final reopened = draftLines(lyricText(forward));
    expect(
      reopened.map((line) => line.start),
      lines.map((line) => line.start - 350),
    );
    ahead++;
  }
  debugPrint(
    'LRC=$count, earlier=$ahead, later=$later, unreadable=$unreadable',
  );
  expect(ahead, greaterThan(0));
  expect(later, greaterThanOrEqualTo(ahead));
}
