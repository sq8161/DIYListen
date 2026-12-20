// 文件名：lyric_controller.dart。功能：同步播放时钟、歌词偏移和桌面图层。用途：保持主窗口与独立悬浮窗口的显示一致。
import 'dart:async';
import 'playback_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'library_model.dart';
import 'lyric_painter.dart';
import 'lyric_settings.dart';
import 'lyrics.dart';

class LyricController extends ChangeNotifier {
  final LibraryModel model;
  static const channel = DesktopHost.lyrics;
  LyricSettings style = LyricSettings();
  LyricStore? store;
  int? songId;
  int delay = 0;
  int width = 860, height = 106, revision = 0;
  double scale = 1;
  bool rendering = false, pending = false, disposed = false, ready = false;
  Timer? saveTimer;
  late final StreamSubscription<Duration> subscription;
  DesktopRows? lastFrame;
  DesktopTimeline? timeline;
  final VoidCallback? openSettings;
  int configuredWidth = 860;
  int configuredHeight = 106;

  // 订阅真实播放进度，播放页关闭或主窗口最小化时仍可独立更新桌面。
  LyricController(this.model, {this.openSettings}) {
    model.addListener(sync);
    if (DesktopHost.available) channel.setMethodCallHandler(handleNative);
    subscription = model.positionEvents.listen((_) => render());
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
  int get positionMs =>
      model.opening || (!model.player.state.playing && !model.finished)
      ? model.round.positionMs
      : model.player.state.position.inMilliseconds;

  // 主窗口保留原始行索引，便于浏览器定位带时间标签的空行。
  LyricFrame get frame => frameAt(positionMs);

  // 计算指定播放时间的高亮，加载新歌时忽略旧歌时长。
  LyricFrame frameAt(int position) => lyricFrame(
    model.lines,
    position,
    delay,
    durationMs: model.opening ? 0 : model.player.state.duration.inMilliseconds,
  );

  // 两个行位共享同一次采样，避免在换句边界同时读到两次不同的播放时间。
  DesktopRows desktopRows({bool preview = false}) {
    final position = positionMs;
    final lines = model.lines;
    final active = frameAt(position);
    final fallback = preview
        ? '听见每一个音符'
        : (model.current?.title ?? 'DIYListen');
    if (style.layout == DesktopLayout.single) {
      final blank = active.text.trim().isEmpty;
      return (
        top: (
          text: blank ? fallback : active.text,
          progress: preview
              ? .54
              : blank
              ? 0.0
              : active.progress,
        ),
        bottom: (text: '', progress: 0.0),
      );
    }
    if (!identical(timeline?.source, lines)) timeline = DesktopTimeline(lines);
    if (preview && timeline!.sentences.isEmpty) {
      return (
        top: (text: fallback, progress: .54),
        bottom: (text: '下一句歌词将在这里显示', progress: 0.0),
      );
    }
    return timeline!.rows(position - delay, active, fallback: fallback);
  }

  // 按毫秒保存整首偏移，立即刷新两处歌词，同时保留音频位置。
  void calibrate(int milliseconds) {
    if (songId == null) return;
    try {
      final value = milliseconds.clamp(-lyricDelayLimit, lyricDelayLimit);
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
    if (window ||
        (style.enabled &&
            (style.windowHeight != configuredHeight ||
                style.windowWidth != configuredWidth))) {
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

  // 恢复外观和主屏默认位置，保留显示开关、锁定状态及每首歌独立的校准。
  void resetDefaults() {
    final previous = style;
    style = LyricSettings()
      ..enabled = previous.enabled
      ..locked = previous.locked;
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

  // 缩放过程中仅刷新画布，松手后才保存。跨屏移动不改变原本的逻辑大小。
  Future<void> handleNative(MethodCall call) async {
    if (disposed || !style.enabled) return;
    if (call.method == 'edit') {
      if (!style.locked) openSettings?.call();
      return;
    }
    if (call.method != 'moved' &&
        call.method != 'sizing' &&
        call.method != 'resized')
      return;
    if (!ready || (style.locked && call.method != 'moved')) return;
    metrics(call.arguments);
    if (call.method == 'resized') {
      style.customWidth = configuredWidth = (width / scale).round().clamp(
        280,
        2000,
      );
      style.customHeight = configuredHeight = (height / scale).round().clamp(
        90,
        360,
      );
      notifyListeners();
    }
    if (call.method != 'sizing') flush();
    render(force: true);
  }

  // 序列号阻止较慢的旧请求在用户关闭歌词后再次显示窗口。
  Future<void> configure() async {
    if (!DesktopHost.available || disposed) return;
    final ticket = ++revision;
    ready = false;
    try {
      if (!style.enabled || songId == null) {
        await channel.invokeMethod<void>('hide');
        return;
      }
      configuredWidth = style.windowWidth;
      configuredHeight = style.windowHeight;
      final values = await channel.invokeListMethod<int>('configure', [
        style.locked,
        style.left == null || style.top == null,
        style.left ?? 0,
        style.top ?? 0,
        configuredHeight,
        configuredWidth,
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
    final next = desktopRows();
    if (lastFrame == next) return;
    lastFrame = next;
    final ticket = revision;
    rendering = true;
    try {
      final w = width, h = height;
      final bytes = await desktopPixels(
        style,
        next.top.text,
        next.top.progress,
        w,
        h,
        scale,
        following: next.bottom.text,
        followingProgress: next.bottom.progress,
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
    if (DesktopHost.available) channel.setMethodCallHandler(null);
    super.dispose();
  }
}
