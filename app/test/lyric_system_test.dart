// 文件名：lyric_system_test.dart。功能：验证校准、逐字时间轴和设置迁移。用途：为主窗口和桌面歌词提供同一组可重复的回归测试。
import 'dart:io';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/lyric_painter.dart';
import 'package:diylisten/lyric_settings.dart';
import 'package:diylisten/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';

// 校准规则、用户数据迁移和透明图层使用独立用例，便于定位失败阶段。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('普通LRC应用文件和单曲偏移，点击跳转反向换算，前奏与末行有界', checkTiming);
  test('尖括号、方括号、重复时间戳及空白行共用同一条时间轴', checkEnhanced);
  test('版本2升级保留旧表，重开后恢复外观、负屏幕坐标和独立单曲校准', checkSettings);
  test('桌面绘制输出随逐字进度变化，锁定后去除可拖动背景', checkPixels);
}

// 延后为正，源文件的offset遵循LRC定义，两者分开换算避免重复应用。
void checkTiming() {
  final lines = parseLrc('[offset:100]\n[00:01.10]甲乙丙丁\n[00:05.10]结束');
  expect(lyricFrame(lines, 1199, 200).index, -1);
  expect(lyricFrame(lines, 3200, 200).progress, .5);
  expect(lyricPosition(lines.first, 200).inMilliseconds, 1200);
  expect(lyricPosition(lines.first, -2000), Duration.zero);
  expect(lyricFrame(lines, 800, -200).index, 0);
  expect(lyricFrame(lines, 6200, 200, durationMs: 7200).progress, .5);
  expect(lyricFrame([], 900, 0).text, isEmpty);
}

// 相等时间、段落结束标记和重复副歌不能产生除零、反向高亮或多余标签。
void checkEnhanced() {
  final lines = parseLrc(
    '[00:01.00]<00:01.00>一<00:01.50>二<00:03.00>\n[00:04.00][00:08.00]副歌\n[00:10.00]',
  );
  expect(lines.first.text, '一二');
  expect(lyricFrame(lines, 1250, 0).progress, .25);
  expect(lyricFrame(lines, 2250, 0).progress, .75);
  expect(lyricFrame(lines, 3500, 0).progress, 1);
  expect(lyricFrame(lines, 8000, 0).text, '副歌');
  expect(lyricFrame(lines, 10000, 0).text, '');
  expect(lyricFrame(lines, 1250, 0).progress, .25);
}

// 在临时目录构造v0.3.0的既有表，确认迁移不改动历史统计。
void checkSettings() {
  final root = Directory.systemTemp.createTempSync('diylisten-lyric-');
  addTearDown(() => root.deleteSync(recursive: true));
  if (Platform.isWindows)
    open.overrideFor(OperatingSystem.windows, windowsSqlite);
  final old = sqlite3.open('${root.path}/DIYListen.sqlite3');
  old.execute(
    'CREATE TABLE media(id INTEGER PRIMARY KEY);INSERT INTO media VALUES (1),(2); CREATE TABLE play_stats(plays INTEGER);INSERT INTO play_stats VALUES (19);PRAGMA user_version=2;',
  );
  old.dispose();
  final library = LibraryStore(root.path);
  expect(library.db.userVersion, 5);
  final store = LyricStore(library.db);
  final settings = store.read();
  expect(settings.enabled, isFalse);
  settings
    ..enabled = true
    ..locked = true
    ..layout = DesktopLayout.staggered
    ..size = 48
    ..left = -1220
    ..top = 365
    ..font = 'KaiTi'
    ..stroke = 5
    ..opacity = 70
    ..sung = 0xff12ab34;
  store.write(settings);
  store.setDelay(1, 500);
  store.setDelay(2, -300);
  library.close();
  final reopened = LibraryStore(root.path);
  addTearDown(reopened.close);
  final saved = LyricStore(reopened.db);
  expect(saved.read().layout, DesktopLayout.staggered);
  expect(saved.read().toJson(), settings.toJson());
  expect(saved.delayFor(1), 500);
  expect(saved.delayFor(2), -300);
  saved.setDelay(1, 0);
  expect(saved.delayFor(1), 0);
  expect(saved.delayFor(2), -300);
  expect(reopened.db.select('SELECT plays FROM play_stats').first['plays'], 19);
}

// 验证实际像素而非仅检查布尔值，确保透明区域、文字和已唱颜色都能正确合成。
Future<void> checkPixels() async {
  final style = LyricSettings();
  final unlocked = await desktopPixels(style, 'ABC', 0, 480, 106, 1);
  expect(unlocked[(480 * 50 + 20) * 4 + 3], greaterThan(0));
  style.locked = true;
  final start = await desktopPixels(style, 'ABC', 0, 480, 106, 1);
  final middle = await desktopPixels(style, 'ABC', .5, 480, 106, 1);
  final end = await desktopPixels(style, 'ABC', 1, 480, 106, 1);
  expect(start[(480 * 50 + 20) * 4 + 3], 0);
  expect(start.any((v) => v > 0), isTrue);
  expect(middle, isNot(orderedEquals(start)));
  expect(middle, isNot(orderedEquals(end)));
}
