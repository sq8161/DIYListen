// 文件名：desktop_settings.dart。功能：管理项目外观、窗口位置和全局快捷键。用途：让曲库与播放页共享偏好，并隔离Windows原生调用。
import 'dart:async';
import 'dart:convert';
import 'playback_backend.dart';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';
import 'library_model.dart';
import 'appearance.dart';
import 'lyric_controller.dart';
import 'sync_host.dart';

const accents = [
  ('薄荷', Color(0xff64e4bf), Color(0xff007859)),
  ('海蓝', Color(0xff8abfff), Color(0xff1759ac)),
  ('鸢尾', Color(0xffc3a7ff), Color(0xff6741ad)),
  ('玫瑰', Color(0xffffa4be), Color(0xffb02958)),
  ('琥珀', Color(0xffffcb76), Color(0xff925200)),
  ('松石', Color(0xff70dce2), Color(0xff006973)),
  ('珊瑚', Color(0xffffaa92), Color(0xffa73d20)),
  ('青柠', Color(0xffc0e580), Color(0xff446800)),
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

const stageNames = ['经典图文', '黑胶唱片', '歌词专注'];
const meterNames = ['关闭', '频谱柱', '频谱曲线'];

class DesktopSettings {
  Appearance look = Appearance();
  int stage = 0, meter = 1;
  bool miniPinned = true;
  int accent = 0, group = 0;
  double? left, right;
  bool remember = true;
  bool followArtwork = false, closeToTray = false, mediaControls = true;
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
      settings.look = Appearance.restore(saved['appearance']);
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
      final stage = saved['stage'], meter = saved['meter'];
      if (stage is int && stage >= 0 && stage < stageNames.length)
        settings.stage = stage;
      if (meter is int && meter >= 0 && meter < meterNames.length)
        settings.meter = meter;
      settings.miniPinned = saved['miniPinned'] != false;
      settings.followArtwork = saved['followArtwork'] == true;
      settings.closeToTray = saved['closeToTray'] == true;
      settings.mediaControls = saved['mediaControls'] != false;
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
        'appearance': look.toJson(),
        'stage': stage,
        'meter': meter,
        'miniPinned': miniPinned,
        'followArtwork': followArtwork,
        'closeToTray': closeToTray,
        'mediaControls': mediaControls,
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

enum WindowMode { normal, fullscreen, mini }

class DesktopController extends ChangeNotifier {
  SyncHost? sharing;
  // 设备列表跟随主窗口，切换设置标签时传输继续。
  void refreshDevices() {
    if (!closed) notifyListeners();
  }

  final LibraryModel model;
  final LyricController lyrics;
  static const channel = DesktopHost.controls;
  DesktopSettings settings = DesktopSettings();
  Uint8List? wallpaper;
  List<int> conflicts = [];
  bool loaded = false, closed = false;
  int revision = 0;
  WindowMode mode = WindowMode.normal;
  bool switching = false, mediaAvailable = true;
  StreamSubscription<bool>? playback;
  (bool, bool, String, String, String)? published;

  // 合并重复的曲库通知，只有元数据或播放状态改变时才更新系统面板。
  Future<void> publishMedia() async {
    if (!loaded || closed || !DesktopHost.available) return;
    final track = model.current;
    final update = (
      settings.mediaControls,
      model.player.state.playing,
      track == null
          ? ''
          : track.title.isEmpty
          ? '未知歌曲'
          : track.title,
      track?.artist ?? '',
      track?.album ?? '',
    );
    if (published == update) return;
    published = update;
    bool available;
    try {
      available =
          await channel.invokeMethod<bool>('media', [
            update.$1,
            update.$2,
            update.$3,
            update.$4,
            update.$5,
          ]) ==
          true;
    } catch (_) {
      available = false;
    }
    if (!closed && published == update && mediaAvailable != available) {
      mediaAvailable = available;
      notifyListeners();
    }
  }

  // 图标必须先添加成功，才能把关闭按钮改成隐藏窗口。
  Future<void> setTray(bool enabled) async {
    if (!DesktopHost.available || closed) return;
    try {
      if (await channel.invokeMethod<bool>('tray', [enabled ? 1 : 0]) != true) {
        throw StateError('通知区域不可用');
      }
      if (closed) return;
      if (settings.closeToTray != enabled) {
        settings.closeToTray = enabled;
        save();
      }
    } catch (error) {
      if (closed) return;
      settings.closeToTray = false;
      save();
      model.showError('无法启用托盘：$error');
    }
  }

  // 等待宿主完成尺寸切换再确认模式，快速重复点击不会覆盖普通窗口布局。
  Future<void> setMode(WindowMode next) async {
    if (!DesktopHost.available || closed || switching || next == mode) return;
    switching = true;
    try {
      if (await channel.invokeMethod<bool>('mode', [
            next.index,
            settings.miniPinned ? 1 : 0,
          ]) !=
          true) {
        throw StateError('当前屏幕不支持该模式');
      }
      mode = next;
    } catch (error) {
      if (!closed) model.showError('切换窗口失败：$error');
    } finally {
      switching = false;
      if (!closed) notifyListeners();
    }
  }

  // 仅在迷你状态修改原生置顶属性，成功后记住该项目的偏好。
  Future<void> togglePin() async {
    if (!DesktopHost.available ||
        closed ||
        switching ||
        mode != WindowMode.mini)
      return;
    final next = !settings.miniPinned;
    try {
      if (await channel.invokeMethod<bool>('pin', [next ? 1 : 0]) != true)
        throw StateError('窗口置顶切换失败');
      if (closed) return;
      settings.miniPinned = next;
      save();
    } catch (error) {
      if (!closed) model.showError(error);
    }
  }

  // 监听首次成功建库，之后切换智能库无需重新注册系统快捷键。
  DesktopController(this.model, this.lyrics) {
    model.addListener(load);
    if (DesktopHost.available) channel.setMethodCallHandler(handleKey);
  }

  // 启动时按项目恢复窗口，不在每次更新封面或评分时移动主窗口。
  void load() {
    if (loaded) {
      unawaited(publishMedia());
      return;
    }
    if (model.store == null) return;
    loaded = true;
    settings = DesktopSettings.load(model.store!.db);
    wallpaper = readWallpaper(model.store!.db);
    if (wallpaper == null && settings.look.mode == BackgroundMode.picture) {
      settings.look.mode = BackgroundMode.gradient;
    }
    if (!DesktopHost.available) return;
    playback = model.playingEvents.listen((_) => publishMedia());
    unawaited(publishMedia());
    unawaited(setTray(settings.closeToTray));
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
    if (!DesktopHost.available) return;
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
        (call.method != 'mediaKey' &&
            (call.method != 'shortcut' || settings.group == 0)) ||
        model.restoring ||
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
      case 7:
      case 8:
        // 播放与暂停是独立命令，重复收到相同按键不能反转状态。
        if (model.player.state.playing != (call.arguments == 7)) {
          await model.toggle();
        }
      case 6:
        lyrics.toggleDesktop();
    }
  }

  // 正常退出或创建快照时获取最新位置，拖动窗口期间不反复访问数据库。
  Future<void> capture() async {
    if (!loaded || closed || !DesktopHost.available || !settings.remember)
      return;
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

  // 拖动时仅刷新界面，放手再持久化，避免每个像素都写数据库。
  void previewAppearance() {
    if (!closed) notifyListeners();
  }

  // 导入和清除只操作当前曲库内的图片副本，不更改用户选取的原图。
  void replaceWallpaper(Uint8List? picture) {
    if (!loaded || closed || model.restoring) throw StateError('曲库暂不可用');
    final db = model.store!.db;
    final previous = settings.look.mode;
    settings.look.mode = picture != null
        ? BackgroundMode.picture
        : previous == BackgroundMode.picture
        ? BackgroundMode.plain
        : previous;
    try {
      writeWallpaper(db, picture, () => settings.save(db));
    } catch (_) {
      settings.look.mode = previous;
      rethrow;
    }
    wallpaper = picture;
    notifyListeners();
  }

  // 外观选项即时生效，拖动分隔条只在松开时提交。
  void save({bool keysChanged = false}) {
    if (!loaded || closed) return;
    try {
      settings.save(model.store!.db);
    } catch (error) {
      model.showError('保存设置失败：$error');
    }
    unawaited(publishMedia());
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
    sharing?.close();
    model.removeListener(load);
    playback?.cancel();
    if (DesktopHost.available) {
      channel.setMethodCallHandler(null);
      unawaited(channel.invokeMethod<void>('keys', [0]).catchError((_) {}));
    }
    super.dispose();
  }
}
