// 文件名：desktop_settings.dart。功能：管理项目外观、窗口位置和全局快捷键。用途：让曲库与播放页共享偏好，并隔离Windows原生调用。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';
import 'library_model.dart';
import 'lyric_controller.dart';

const accents = [
  ('薄荷', Color(0xff64e4bf), Color(0xff007859)),
  ('海蓝', Color(0xff8abfff), Color(0xff1759ac)),
  ('鸢尾', Color(0xffc3a7ff), Color(0xff6741ad)),
  ('玫瑰', Color(0xffffa4be), Color(0xffb02958)),
  ('琥珀', Color(0xffffcb76), Color(0xff925200)),
];
const keyGroups = ['关闭', 'Ctrl+Alt', 'Ctrl+Shift'];
const shortcuts = [
  ('空格', '播放或暂停'),
  ('←', '上一首'),
  ('→', '下一首'),
  ('↑', '音量增加5%'),
  ('↓', '音量减少5%'),
  ('M', '静音或取消静音'),
  ('L', '显示或隐藏桌面歌词'),
];

class DesktopSettings {
  int accent = 0, group = 0;
  double? left, right;
  bool remember = true;
  List<int>? bounds;

  // 不强制固定宽度。首次打开以及双击复位后，侧栏随窗口宽度自适应。
  DesktopSettings();
  // 允许单项无效值恢复默认，避免损坏的偏好阻止曲库打开。
  factory DesktopSettings.load(Database db) {
    final settings = DesktopSettings();
    final rows = db.select(
      "SELECT preferences FROM view_settings WHERE scope='desktop'",
    );
    if (rows.isEmpty) return settings;
    try {
      final saved = jsonDecode(rows.single['preferences'] as String);
      if (saved is! Map) return settings;
      final color = saved['accent'],
          keys = saved['group'],
          rect = saved['bounds'];
      if (color is int && color >= 0 && color < accents.length)
        settings.accent = color;
      if (keys is int && keys >= 0 && keys < keyGroups.length)
        settings.group = keys;
      if (saved['left'] case num width)
        settings.left = width.clamp(184, 350).toDouble();
      if (saved['right'] case num width)
        settings.right = width.clamp(260, 480).toDouble();
      settings.remember = saved['remember'] != false;
      if (settings.remember &&
          rect is List &&
          rect.length == 5 &&
          rect.every((value) => value is int && value.abs() <= 100000) &&
          rect[2] > 0 &&
          rect[3] > 0 &&
          (rect[4] == 0 || rect[4] == 1)) {
        settings.bounds = rect.cast<int>();
      }
    } on FormatException {
      return settings;
    }
    return settings;
  }

  // 三栏至少为列表预留390个逻辑像素。临时缩窗只改变显示宽度，保留原有偏好。
  ({double left, double right}) widths(double width, bool hasSong) {
    final side = width >= 740;
    final preview = width >= 960 && hasSong;
    final available = width - 390 - (side ? 8 : 0) - (preview ? 8 : 0);
    final start = side
        ? (left ?? (width > 1100 ? 220.0 : 184.0))
              .clamp(184.0, math.min(350.0, available - (preview ? 260 : 0)))
              .toDouble()
        : 0.0;
    final end = preview
        ? (right ?? math.min(370.0, width * .265))
              .clamp(260.0, math.min(480.0, available - start))
              .toDouble()
        : 0.0;
    return (left: start, right: end);
  }

  // 仅保存桌面作用域，不覆盖歌曲表格、深浅主题和歌词设置。
  void save(Database db) {
    db.execute("INSERT OR REPLACE INTO view_settings VALUES('desktop',?)", [
      jsonEncode({
        'accent': accent,
        'group': group,
        'left': left,
        'right': right,
        'remember': remember,
        'bounds': remember ? bounds : null,
      }),
    ]);
  }
}

class DesktopController extends ChangeNotifier {
  final LibraryModel model;
  final LyricController lyrics;
  static const channel = MethodChannel('diylisten/desktop');
  DesktopSettings settings = DesktopSettings();
  List<int> conflicts = [];
  bool loaded = false, closed = false;
  int revision = 0;
  // 监听首次成功建库，之后切换智能库无需重新注册系统快捷键。
  DesktopController(this.model, this.lyrics) {
    model.addListener(load);
    if (Platform.isWindows) channel.setMethodCallHandler(handleKey);
  }

  // 启动时按项目恢复窗口，不在每次更新封面或评分时移动主窗口。
  void load() {
    if (loaded || model.store == null) return;
    loaded = true;
    settings = DesktopSettings.load(model.store!.db);
    if (!Platform.isWindows) return;
    unawaited(register());
    if (settings.bounds != null) {
      unawaited(
        channel
            .invokeMethod<void>('restore', settings.bounds)
            .catchError(model.showError),
      );
    }
  }

  // 只有最新分组的冲突结果可以更新设置页，防止快速切换时显示旧提示。
  Future<void> register() async {
    final ticket = ++revision;
    if (!Platform.isWindows) return;
    try {
      final failed = await channel.invokeListMethod<int>('keys', [
        settings.group,
      ]);
      if (!closed && revision == ticket) {
        conflicts = failed ?? [];
        notifyListeners();
      }
    } catch (error) {
      if (!closed) model.showError('快捷键注册失败：$error');
    }
  }

  // 合并后的窗口位置在移动结束后落盘。快捷键复用播放器命令，保持队列和统计一致。
  Future<void> handleKey(MethodCall call) async {
    if (call.method == 'moved') {
      if (loaded &&
          !closed &&
          settings.remember &&
          !model.writing &&
          !model.restoring) {
        final bounds = (call.arguments as List).cast<int>();
        if (bounds.length == 5) {
          settings.bounds = bounds;
          save();
        }
      }
      return;
    }
    if (closed ||
        call.method != 'shortcut' ||
        settings.group == 0 ||
        model.writing ||
        model.current == null)
      return;
    switch (call.arguments) {
      case 0:
        await model.toggle();
      case 1:
        model.move(-1);
      case 2:
        model.move(1);
      case 3:
        await model.setVolume(model.volume + 5);
      case 4:
        await model.setVolume(model.volume - 5);
      case 5:
        model.toggleMute();
      case 6:
        lyrics.toggleDesktop();
    }
  }

  // 正常退出或创建快照时获取最新位置，拖动窗口期间不反复访问数据库。
  Future<void> capture() async {
    if (!loaded || closed || !Platform.isWindows || !settings.remember) return;
    try {
      final rect = await channel.invokeListMethod<int>('placement');
      if (!closed && !model.restoring && rect != null && rect.length == 5) {
        settings.bounds = rect;
        save();
      }
    } catch (error) {
      if (!closed) model.showError('保存窗口位置失败：$error');
    }
  }

  // 外观选项即时生效，拖动分隔条只在松开时提交。
  void save({bool keysChanged = false}) {
    if (!loaded || closed) return;
    try {
      settings.save(model.store!.db);
    } catch (error) {
      model.showError('保存设置失败：$error');
    }
    if (keysChanged) {
      conflicts = [];
      unawaited(register());
    }
    notifyListeners();
  }

  // 项目重载前释放当前快捷键和回调，防止旧窗口处理新库事件。
  @override
  void dispose() {
    closed = true;
    model.removeListener(load);
    if (Platform.isWindows) {
      channel.setMethodCallHandler(null);
      unawaited(channel.invokeMethod<void>('keys', [0]).catchError((_) {}));
    }
    super.dispose();
  }
}
