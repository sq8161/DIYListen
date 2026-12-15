// 文件名：playlist_drag_test.dart。功能：验证歌单列表真实鼠标手势。用途：确保拖动改变数据库顺序且不会改动原有播放队列。
import 'dart:io';
import 'package:diylisten/collections.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/library_table.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path/path.dart' as path;
import 'native_playback_test.dart' show writeSilence;

// 需要真实音频后端进行初始化，桌面构建完成后再启用此项测试。
void main() {
  final backend = File('build/windows/x64/runner/Release/libmpv-2.dll');
  testWidgets('鼠标拖动歌单手柄后持久化顺序，原播放队列保持不变', (tester) async {
    late LibraryModel model;
    late Directory root;
    final search = TextEditingController();
    await tester.runAsync(() async {
      MediaKit.ensureInitialized(libmpv: backend.absolute.path);
      root = Directory.systemTemp.createTempSync('diylisten-drag-');
      for (final name in ['music', 'lyric', 'cover']) {
        Directory(path.join(root.path, name)).createSync();
      }
      for (final name in ['A', 'B', 'C']) {
        writeSilence(File(path.join(root.path, 'music', '$name.wav')), 5);
      }
      model = LibraryModel(root.path);
      await model.initialize();
    });
    try {
      final original = List.of(model.queue.order);
      expect(original.length, 3);
      final list = model.savePlaylistName('测试歌单');
      model.collections!.replace(list, original);
      model.choose('', section: CollectionView.playlist, list: list);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: model,
              builder: (context, child) => LibraryTable(
                model,
                search,
                (song, width) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      final handles = find.byIcon(Icons.drag_indicator);
      expect(handles, findsNWidgets(3));
      final origin = tester.getCenter(handles.first);
      final gesture = await tester.startGesture(
        origin,
        kind: PointerDeviceKind.mouse,
      );
      for (int step = 1; step <= 8; step++) {
        await gesture.moveTo(origin + Offset(0, step * 15));
        await tester.pump(const Duration(milliseconds: 60));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(Collections(model.store!.db).lists[list]!.ids, [
        original[1],
        original[2],
        original[0],
      ]);
      expect(model.queue.order, original);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      search.dispose();
      await tester.runAsync(() async {
        model.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 600));
        root.deleteSync(recursive: true);
      });
    }
  }, skip: !Platform.isWindows || !backend.existsSync());
}
