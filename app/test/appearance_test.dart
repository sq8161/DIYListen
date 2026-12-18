// 文件名：appearance_test.dart。功能：验证主题、壁纸与布局数据。用途：在独立曲库检查外观迁移、兼容性和图片解码，不修改原始文件。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:diylisten/appearance.dart';
import 'package:diylisten/appearance_panel.dart';
import 'package:diylisten/desktop_settings.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/lyric_browser.dart';
import 'package:diylisten/lyric_painter.dart';
import 'package:diylisten/lyric_settings.dart';
import 'package:diylisten/lyrics.dart';
import 'package:diylisten/portable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'desktop_test.dart' show project;
import 'stable_test.dart' show fixture;

// 默认使用临时库，开发机显式开启真实图片测试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('旧偏好、未知背景和越界配置均可恢复', legacy);
  test('自选颜色输入格式与深浅模式可读性', contrast);
  test('图片写入失败时旧副本保留，快照恢复图片和布局', rollback);
  test('部分导出带走壁纸与布局，不在资源目录创建额外图片', portable);
  testWidgets('十六进制输入、RGB滑块、取消和应用相互隔离', picker);
  testWidgets('背景模糊与透明度不影响前景点击', backdrop);
  testWidgets('浅色主题下默认歌词自适应，手动配色优先', lyricColors);
  test(
    '本地封面仅只读导入，输出为限长PNG',
    realPictures,
    skip: !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
  );
}

// 旧版颜色、窗口和频谱设置与新增偏好互不干扰。
void legacy() {
  final db = project().db;
  db.execute("INSERT INTO view_settings VALUES('desktop',?)", [
    '{"accent":2,"stage":1,"meter":2}',
  ]);
  final old = DesktopSettings.load(db);
  expect([old.accent, old.stage, old.meter], [2, 1, 2]);
  expect(old.look.toJson(), Appearance().toJson());
  final invalid = Appearance.restore({
    'mode': 'future',
    'blur': -1,
    'transparency': 90,
    'rgb': -1,
    'coverShare': 200,
    'focusWidth': 100,
  });
  expect(invalid.mode, BackgroundMode.plain);
  expect(
    [
      invalid.blur,
      invalid.transparency,
      invalid.coverShare,
      invalid.focusWidth,
    ],
    [0, 55, 60, 480],
  );
  expect(invalid.customColor, isNull);
}

// 纯黑、纯白等颜色用于背景相似的主题时应自动调整明度。
void contrast() {
  expect(parseAccent(' #00aBcD '), const Color(0xff00abcd));
  expect(accentHex(parseAccent('000001')!), '#000001');
  for (final invalid in ['#ABC', 'FF112233', '00xx00', 'FF FF FF']) {
    expect(parseAccent(invalid), isNull);
  }
  for (final dark in [true, false]) {
    for (final custom in [
      Colors.black,
      Colors.white,
      const Color(0xff6584fc),
    ]) {
      final scheme = listenPalette(
        dark: dark,
        preset: accents.first,
        custom: custom,
      );
      final values = [
        scheme.primary.computeLuminance(),
        scheme.surface.computeLuminance(),
      ]..sort();
      expect(
        (values.last + .05) / (values.first + .05),
        greaterThanOrEqualTo(4.5),
      );
    }
  }
}

// 使用模拟字节分离数据库完整性和图片解码两项检查。
void rollback() {
  final backup = project(), db = backup.db;
  final settings = DesktopSettings();
  settings.look
    ..mode = BackgroundMode.picture
    ..coverRight = true
    ..focusWidth = 640;
  final original = Uint8List.fromList(List.generate(32, (i) => i));
  writeWallpaper(db, original, () => settings.save(db));
  final snapshot = backup.create();
  expect(
    () => writeWallpaper(db, Uint8List(20), () => throw StateError('保存失败')),
    throwsStateError,
  );
  expect(readWallpaper(db), original);
  writeWallpaper(db, null, () => DesktopSettings().save(db));
  expect(readWallpaper(db), isNull);
  backup.restore(snapshot);
  expect(readWallpaper(db), original);
  expect(DesktopSettings.load(db).look.toJson(), settings.look.toJson());
}

// 真正导出部分歌曲并重开新库，确保图片不依赖原路径。
Future<void> portable() async {
  final plan = await fixture();
  final original = LibraryStore(plan.root);
  final settings = DesktopSettings();
  settings.look
    ..mode = BackgroundMode.picture
    ..blur = 14
    ..transparency = 41
    ..details = false
    ..coverRight = true
    ..coverShare = 36
    ..customColor = const Color(0xff994f89);
  final bytes = Uint8List.fromList(List.generate(18, (i) => i));
  try {
    writeWallpaper(original.db, bytes, () => settings.save(original.db));
  } finally {
    original.close();
  }
  final result = await exportProject(plan);
  expect(result.files, 4);
  final copy = LibraryStore(result.folder);
  try {
    expect(readWallpaper(copy.db), bytes);
    expect(DesktopSettings.load(copy.db).look.toJson(), settings.look.toJson());
  } finally {
    copy.close();
  }
}

// 修改控件后取消不应改变曲库，非法色值不允许提交。
Future<void> picker(WidgetTester tester) async {
  Color? applied;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              applied = await showDialog<Color>(
                context: context,
                builder: (_) => const AccentPicker(Colors.white),
              );
            },
            child: const Text('选色'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('选色'));
  await tester.pumpAndSettle();
  await tester.tap(find.byType(Slider).first);
  await tester.pump();
  expect(
    tester.widget<TextField>(find.byType(TextField)).controller!.text,
    isNot('#FFFFFF'),
  );
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(applied, isNull);
  await tester.tap(find.text('选色'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), 'abc');
  await tester.pumpAndSettle();
  expect(
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '应用'))
        .onPressed,
    isNull,
  );
  await tester.enterText(find.byType(TextField), '#3366aa');
  await tester.pumpAndSettle();
  await tester.tap(find.text('应用'));
  await tester.pumpAndSettle();
  expect(applied, const Color(0xff3366aa));
}

// 真实背景绘制与前景手势共存，透明度为零时不绘制模糊层。
Future<void> backdrop(WidgetTester tester) async {
  var taps = 0;
  final look = Appearance()..mode = BackgroundMode.artwork;
  // 每次重建都复用相同设置对象，模拟滑块实时刷新。
  Widget scene() => MaterialApp(
    home: Stack(
      fit: StackFit.expand,
      children: [
        ListenBackdrop(look, artwork: const ColoredBox(color: Colors.red)),
        Center(
          child: TextButton(onPressed: () => taps++, child: const Text('控制')),
        ),
      ],
    ),
  );
  await tester.pumpWidget(scene());
  expect(find.byType(ImageFiltered), findsOneWidget);
  await tester.tap(find.text('控制'));
  expect(taps, 1);
  look.transparency = 0;
  await tester.pumpWidget(scene());
  expect(find.byType(ImageFiltered), findsNothing);
}

// 捕获真正绘制高亮行的画笔，确认仅主窗口在默认颜色下跟随主题。
Future<void> lyricColors(WidgetTester tester) async {
  final lyrics = [LyricLine(0, '示例')];
  final style = LyricSettings();
  final palette = listenPalette(dark: false, preset: accents[2]);
  // 两次复用同一套样式，模拟从歌词设置面板修改颜色后立即返回播放页。
  Future<LyricPainter> render() async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: palette),
        home: Scaffold(
          body: LyricBrowser(
            lines: lyrics,
            frame: lyricFrame(lyrics, 200, 0),
            style: style,
            delay: 0,
            expanded: true,
            onConfirm: (_) {},
          ),
        ),
      ),
    );
    final paint = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((widget) => widget.painter)
        .whereType<LyricPainter>()
        .single;
    return paint;
  }

  final adaptive = await render();
  expect(adaptive.sung, palette.primary);
  expect(adaptive.waiting, palette.onSurface);
  style.sung = 0xff887733;
  final manual = await render();
  expect(manual.sung, Color(style.sung));
  expect(manual.waiting, Color(style.waiting));
}

// 同时检验原图不变、最长边限制和编码格式，不要求曲库中存在特定文件名。
Future<void> realPictures() async {
  var checked = 0;
  for (final file in Directory('../cover').listSync().whereType<File>()) {
    if (!RegExp(
      r'\.(webp|png|jpg|jpeg|bmp)$',
      caseSensitive: false,
    ).hasMatch(file.path))
      continue;
    final before = await file.readAsBytes();
    final copy = await importWallpaper(file);
    expect(copy.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final buffer = await ui.ImmutableBuffer.fromUint8List(copy);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    expect(descriptor.width, lessThanOrEqualTo(1920));
    expect(descriptor.height, lessThanOrEqualTo(1920));
    descriptor.dispose();
    buffer.dispose();
    expect(await file.readAsBytes(), before);
    checked++;
  }
  expect(checked, greaterThan(0));
  print('wallpapers checked=$checked');
}
