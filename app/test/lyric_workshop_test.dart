// 文件名：lyric_workshop_test.dart。功能：测试候选、打轴、导出和绑定。用途：离线验证工坊不覆盖文件或改动原队列。
import 'dart:io';
import 'package:diylisten/lyric_studio.dart';
import 'package:diylisten/audio_engine.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/lyric_workshop.dart';
import 'package:diylisten/lyrics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path/path.dart' as path;
import 'native_playback_test.dart' show writeSilence;

// 常规测试使用合成数据，有原生后端时再验证项目数据库。
void main() {
  testWidgets('右键编辑重复歌词时按原时间定位，保留时间与源文件', editSpecificLine);
  testWidgets('工坊在小窗口预览、键盘打轴和显式确认后才保存', studio);
  test('版本差异和时长参与排序，跳过纯音乐和重复结果', ranking);
  test('打轴、连续撤销、重做、插入未标记行和校验', stamps);
  test('逐字歌词经过微调后可按两种精度导出', enhanced);
  test('另存保留原文件并过滤路径分隔符', copies);
  final backend = File('build/windows/x64/runner/Release/libmpv-2.dll');
  test(
    '另存绑定即时生效并可从数据库恢复，不改变评分和封面',
    () => persist(backend.absolute.path),
    skip: !Platform.isWindows || !backend.existsSync(),
  );
}

// 使用不同语言的艺名，优先匹配正确的录音版本。
void ranking() {
  final song = Track('demo', '甲', '乙', '丙')..raw = {'duration': '205000'};
  final base = {
    'artistName': 'Another',
    'trackName': '甲',
    'duration': 205,
    'plainLyrics': '示例',
  };
  final results = rankLyrics([
    {...base, 'id': 7, 'trackName': '甲（Live）', 'artistName': '乙'},
    {...base, 'id': 8, 'duration': 180, 'artistName': '乙'},
    {...base, 'id': 9, 'instrumental': true},
    {...base, 'id': 6, 'syncedLyrics': '[00:01]示例'},
    {...base, 'id': 6, 'syncedLyrics': '[00:01]示例'},
    null,
  ], song);
  expect(results.length, 3);
  expect(results.first.id, 6);
  expect(results.first.synced, isTrue);
}

// 未完成或逆序打点必须被挡在保存之前。
void stamps() {
  final draft = LyricDraft()..replace(draftLines('甲\n乙'), origin: 123);
  draft.stamp(1200);
  expect(draft.frame.cursor, 1);
  expect(() => draft.stamp(1190), throwsFormatException);
  expect(() => exportLyrics(draft.frame, 8000), throwsFormatException);
  draft.stamp(1800);
  draft.history(true);
  expect(draft.frame.lines.last.start, -1);
  draft.history(false);
  expect(() => exportLyrics(draft.frame, 1500), throwsFormatException);
  final result = exportLyrics(draft.frame, 8000);
  expect(parseLrc(result).map((l) => l.start), [1200, 1800]);
  expect(draftLines('${result}丙').length, 3);
  draft.history(true);
  draft.stamp(1900);
  expect(draft.future, isEmpty);
}

// 改时间只平移当前句的逐字标记，导出普通格式不损坏原草稿。
void enhanced() {
  final draft = LyricDraft()
    ..replace(draftLines('[00:01]甲<00:01.500>乙\n[00:03]丙'));
  draft.stamp(1100, advance: false);
  expect(
    parseLrc(exportLyrics(draft.frame, 8000)).first.parts.last.start,
    1600,
  );
  expect(
    parseLrc(exportLyrics(draft.frame, 8000, enhanced: false)).first.text,
    '甲乙',
  );
  expect(draft.frame.lines.first.parts.length, 2);
  draft.stamp(2900, advance: false);
  expect(() => exportLyrics(draft.frame, 8000), throwsFormatException);
}

// 仅清理本用例生成的临时目录。
Directory workspace() {
  final root = Directory.systemTemp.createTempSync('diylisten-lyrics-');
  for (final name in formats.keys) {
    Directory(path.join(root.path, name)).createSync();
  }
  addTearDown(() => root.deleteSync(recursive: true));
  return root;
}

// 模拟两个同名录音，确保文件均落在指定目录。
void copies() {
  final root = workspace().path;
  final song = Track('demo', '../单曲', '甲/乙', '');
  final one = saveLyricCopy(root, song, '原件');
  final two = saveLyricCopy(root, song, '新版');
  expect(one, isNot(two));
  expect(path.dirname(two), 'lyric');
  expect(File(path.join(root, one)).readAsStringSync(), '原件');
}

// 使用静音文件验证主播放器即时重载和下次打开时的持久化。
Future<void> persist(String backend) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend);
  final root = workspace().path;
  writeSilence(File(path.join(root, 'music', 'demo.wav')), 6);
  final model = LibraryModel(root, libraryPath: backend);
  try {
    await model.initialize();
    final song = model.catalog!.tracks.single;
    model.save(song, rating: 4);
    await model.updateTracks([song], {}, write: false, cover: '');
    final file = await model.bindLyrics(song, '[00:01]试听');
    expect(model.lines.single.text, '试听');
    final updated = model.store!.track(song.id);
    expect(updated.manualLyric, file);
    expect(updated.rating, 4);
    expect(updated.manualCover, '');
    await expectLater(model.bindLyrics(song, '[00:02]旧草稿'), throwsStateError);
    expect(File(path.join(root, file)).readAsStringSync(), '[00:01]试听');
  } finally {
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
}

// 仅替代试听库路径，本用例不加载原生播放器。
class _SilentAudio extends Fake implements AudioEngine {
  @override
  final String library = '';
}

// 记录用户主动保存的次数，无需访问真实曲库。
class _MemoryLibrary extends Fake implements LibraryModel {
  // 为右键编辑测试提供独立的歌词副本，普通工坊测试仍使用空目录索引。
  _MemoryLibrary([this.root = '.']);
  @override
  final String root;
  @override
  final bool closed = true;
  @override
  final AudioEngine audio = _SilentAudio();
  @override
  final Catalog catalog = Catalog([], ResourceIndex({}), ResourceIndex({}), []);
  String? output;
  // 只接收通过时间校验的内容，保持测试文件系统不变。
  @override
  Future<String> bindLyrics(Track original, String contents) async {
    output = contents;
    return 'lyric/sample.lrc';
  }
}

// 使用带空时间行的副歌，验证播放页原始索引与编辑器行号不同也能选对句子。
Future<void> editSpecificLine(WidgetTester tester) async {
  final folder = Directory.systemTemp.createTempSync('DIYListen-edit-');
  // 沿用正式曲库的相对路径约定，歌词编辑器只读取已登记的资源目录。
  final relative = path.join('lyric', 'song.lrc');
  final file = File(path.join(folder.path, relative));
  file.parent.createSync();
  const source = '[00:01]重复\n[00:02]\n[00:03]重复';
  file.writeAsStringSync(source);
  addTearDown(() {
    file.deleteSync();
    file.parent.deleteSync();
    folder.deleteSync();
  });
  final model = _MemoryLibrary(folder.path);
  model.catalog.lyrics.files.add(relative);
  final song = Track('music/song.mp3', '示例', '作者', '')
    ..manualLyric = relative
    ..raw = {'duration': '1200001'};
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showLyricStudio(
              context,
              model,
              song,
              initialLine: parseLrc(source).last,
              editImmediately: true,
            ),
            child: const Text('编辑这一句'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('编辑这一句'));
  await tester.pumpAndSettle();
  expect(find.text('编辑第2句'), findsOneWidget);
  await tester.enterText(find.byType(TextField).last, '已校正');
  await tester.tap(find.text('确定'));
  await tester.pumpAndSettle();
  expect(model.output, isNull);
  // 保持第二句选中，从工具栏调整整首，第一句也必须一起移动。
  await tester.tap(find.text('整首同步'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('前移'));
  await tester.pumpAndSettle();
  expect(model.output, isNull);
  await tester.tap(find.text('另存并绑定'));
  await tester.pumpAndSettle();
  final saved = parseLrc(model.output!);
  expect(saved.map((line) => (line.start, line.text)), [
    (500, '重复'),
    (2500, '已校正'),
  ]);
  expect(file.readAsStringSync(), source);
}

// 通过真实按键和按钮测试选取候选、时间标记与保存隔离。
Future<void> studio(WidgetTester tester) async {
  final model = _MemoryLibrary();
  final song = Track('music/a.mp3', '示例', '作者', '')
    ..raw = {'duration': '1200001'};
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showLyricStudio(
              context,
              model,
              song,
              matches: const [
                LyricMatch(1, '示例', '作者', '', 1201, '示例歌词', false),
              ],
            ),
            child: const Text('进入'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('进入'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('文本 · 示例'));
  await tester.pumpAndSettle();
  expect(find.text('示例歌词'), findsOneWidget);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pumpAndSettle();
  expect(find.text('待标记'), findsNothing);
  expect(model.output, isNull);
  await tester.tap(find.text('另存并绑定'));
  await tester.pumpAndSettle();
  expect(parseLrc(model.output!).single.text, '示例歌词');
  expect(find.text('歌词工坊'), findsNothing);
}
