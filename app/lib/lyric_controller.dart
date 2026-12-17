// 文件名：lyric_controller.dart。功能：同步播放时钟、歌词偏移和桌面图层。用途：保持主窗口与独立悬浮窗口的显示一致。
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'library_model.dart';
import 'lyric_painter.dart';
import 'lyric_settings.dart';
import 'lyrics.dart';

class LyricController extends ChangeNotifier {
  final LibraryModel model;
  static const channel = MethodChannel('diylisten/desktop_lyrics');
  LyricSettings style = LyricSettings();
  LyricStore? store;
  int? songId;
  int delay = 0;
  int width = 860, height = 106, revision = 0;
  double scale = 1;
  bool rendering = false, pending = false, disposed = false, ready = false;
  Timer? saveTimer;
  late final StreamSubscription<Duration> subscription;
  LyricFrame? lastFrame;
  List<LyricLine>? renderedLines;
  int configuredHeight = 106;

  // 订阅真实播放进度，播放页关闭或主窗口最小化时仍可独立更新桌面。
  LyricController(this.model) {
    model.addListener(sync);
    if (Platform.isWindows) channel.setMethodCallHandler(handleNative);
    subscription = model.player.stream.position.listen((_) => render());
  }

  // 切歌只读取新曲目的校准值，扫描和换页不会重设歌词样式。
  void sync() {
    if (disposed || model.store == null) return;
    final initial = store == null;
    if (initial) {
      store = LyricStore(model.store!.db);
      try {
        style = store!.read();
      } catch (error) {
        model.showError('歌词设置读取失败，已恢复默认值：$error');
      }
    }
    final changed = songId != model.current?.id;
    if (changed) {
      songId = model.current?.id;
      delay = songId == null ? 0 : store!.delayFor(songId!);
    }
    if (initial || changed) notifyListeners();
    if ((initial || changed) && style.enabled) {
      unawaited(configure());
    } else {
      render();
    }
  }

  // 暂停跳转时，解码器可能回报略早于行首的帧时间。使用已确认的断点，
  // 播放恢复后再跟随真实时钟，保持首页、播放页和桌面指向同一句。
  LyricFrame get frame => lyricFrame(
    model.lines,
    model.opening || (!model.player.state.playing && !model.finished)
        ? model.round.positionMs
        : model.player.state.position.inMilliseconds,
    delay,
    durationMs: model.opening ? 0 : model.player.state.duration.inMilliseconds,
  );

  // 用户每次调整100毫秒，立即刷新两处歌词，同时保留音频位置。
  void calibrate(int milliseconds) {
    if (songId == null) return;
    try {
      final value = milliseconds.clamp(-10000, 10000);
      store!.setDelay(songId!, value);
      delay = value;
      notifyListeners();
      render(force: true);
    } catch (error) {
      model.showError('歌词校准保存失败：$error');
    }
  }

  // 外观调整实时预览，只有最后一次连续拖动结果需要落盘。
  void changed({bool window = false}) {
    notifyListeners();
    saveTimer?.cancel();
    if (window || (style.enabled && style.windowHeight != configuredHeight)) {
      flush();
      unawaited(configure());
    } else {
      saveTimer = Timer(const Duration(milliseconds: 250), flush);
      render(force: true);
    }
  }

  // 仅在已有配置变动时调用，退出前补写仍在等待合并的操作。
  void flush() {
    saveTimer?.cancel();
    saveTimer = null;
    try {
      store?.write(style);
    } catch (error) {
      model.showError('歌词设置保存失败：$error');
    }
  }

  // 退出时无需为从未改动的默认设置创建记录。
  void finish() {
    if (saveTimer != null) flush();
  }

  // 开关独立于锁定状态，重新打开仍沿用上次的操作方式。
  void toggleDesktop() {
    style.enabled = !style.enabled;
    changed(window: true);
  }

  // 主窗口始终保留解锁操作，避免透明穿透状态下无法找回悬浮窗。
  void toggleLock() {
    style.locked = !style.locked;
    changed(window: true);
  }

  // 使用主屏工作区恢复默认位置并解除锁定。
  void resetPosition() {
    style
      ..left = null
      ..top = null
      ..enabled = true
      ..locked = false;
    changed(window: true);
  }

  // 将显示器物理坐标与DPI转换为绘制尺寸，支持负坐标和小屏幕。
  void metrics(List<dynamic> values) {
    style.left = values[0];
    style.top = values[1];
    scale = (values[2] as int) / 96;
    if (scale <= 0) scale = 1;
    // 使用Windows裁到工作区后的实际尺寸，防止合成时重新撑出屏幕。
    width = values[3] as int;
    height = values[4] as int;
  }

  // 原生拖动完成后写回位置，下一帧按新显示器的像素比例输出。
  Future<void> handleNative(MethodCall call) async {
    if (disposed || call.method != 'moved' || !style.enabled) return;
    metrics(call.arguments);
    flush();
    render(force: true);
  }

  // 序列号阻止较慢的旧请求在用户关闭歌词后再次显示窗口。
  Future<void> configure() async {
    if (!Platform.isWindows || disposed) return;
    final ticket = ++revision;
    ready = false;
    try {
      if (!style.enabled || songId == null) {
        await channel.invokeMethod<void>('hide');
        return;
      }
      configuredHeight = style.windowHeight;
      final values = await channel.invokeListMethod<int>('configure', [
        style.locked,
        style.left == null || style.top == null,
        style.left ?? 0,
        style.top ?? 0,
        configuredHeight,
      ]);
      if (disposed || revision != ticket) return;
      metrics(values!);
      ready = true;
      render(force: true);
    } catch (error) {
      if (ticket == revision) failure(error);
    }
  }

  // 通道出错时关闭悬浮层，主播放器仍然可以继续工作并提示用户。
  void failure(Object error) {
    if (disposed) return;
    ready = false;
    style.enabled = false;
    notifyListeners();
    model.showError('桌面歌词显示失败：$error');
    unawaited(channel.invokeMethod<void>('hide').catchError((_) {}));
  }

  // 同一时间仅处理一帧，绘制积压时直接读取最新播放位置，避免切歌后回放旧字幕。
  Future<void> render({bool force = false}) async {
    if (!ready || disposed) return;
    if (force) lastFrame = null;
    if (rendering) {
      pending = true;
      return;
    }
    final next = frame;
    // 同一句的下一行也可能因重新绑定而变化，不能只比较当前帧。
    if (lastFrame == next && identical(renderedLines, model.lines)) return;
    renderedLines = model.lines;
    lastFrame = next;
    final ticket = revision;
    rendering = true;
    try {
      final label = next.text.trim().isEmpty
          ? (model.current?.title ?? 'DIYListen')
          : next.text;
      final w = width, h = height;
      final bytes = await desktopPixels(
        style,
        label,
        next.text.trim().isEmpty ? 0 : next.progress,
        w,
        h,
        scale,
        following: style.layout == DesktopLayout.single
            ? ''
            : nextLyric(model.lines, next.index),
      );
      if (!disposed && ready && ticket == revision && lastFrame == next) {
        await channel.invokeMethod<void>('frame', [w, h, bytes]);
      }
    } catch (error) {
      if (ticket == revision) failure(error);
    } finally {
      rendering = false;
      if (pending) {
        pending = false;
        unawaited(render());
      }
    }
  }

  // 解除通道监听并使等待中的异步帧失效，避免向已释放的窗口发送消息。
  @override
  void dispose() {
    finish();
    disposed = true;
    model.removeListener(sync);
    subscription.cancel();
    if (Platform.isWindows) channel.setMethodCallHandler(null);
    super.dispose();
  }
}
