// 文件名：spectrum.dart。功能：分析当前音频的短时频谱。用途：在曲库、播放页与小窗共享按播放时间定位的频带数据。
import 'dart:async';
import 'dart:typed_data' show Int16List;
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'library_model.dart';
import 'loudness.dart';

const bands = 48, frameMs = 40, segmentMs = 20000;
const _size = 1024, _rate = 16000;

// 低频至少分配一个FFT频点，高频按对数展开以突出旋律和人声变化。
final bandEdges = List<int>.generate(
  bands + 1,
  (i) =>
      i +
      2 +
      (((_size ~/ 2) - bands - 2) * (math.pow(64, i / bands) - 1) / 63).round(),
);

// 每个工作隔离区复用旋转因子、汉宁窗和实虚部数组，避免逐帧分配。
class SpectrumTransform {
  final real = Float64List(_size), imag = Float64List(_size);
  final cosine = List.generate(
    _size ~/ 2,
    (i) => math.cos(-2 * math.pi * i / _size),
  );
  final sine = List.generate(
    _size ~/ 2,
    (i) => math.sin(-2 * math.pi * i / _size),
  );
  final window = List.generate(
    _size,
    (i) => (.5 - .5 * math.cos(2 * math.pi * i / (_size - 1))) / 32768,
  );

  // 单声道PCM按固定步长切窗，末尾不足一帧时补零。压缩为每频带一字节返回。
  Uint8List analyze(Int16List pcm) {
    const hop = _rate * frameMs ~/ 1000;
    final count = math.min(segmentMs ~/ frameMs, (pcm.length + hop - 1) ~/ hop);
    final output = Uint8List(count * bands);
    for (int frame = 0; frame < count; frame++) {
      final start = frame * hop;
      // 位逆序填充后使用基二蝶形运算，得到0至8kHz的正频率部分。
      for (int i = 0, j = 0; i < _size; i++) {
        real[j] = start + i < pcm.length ? pcm[start + i] * window[i] : 0;
        imag[j] = 0;
        int mask = _size >> 1;
        while (mask > 0 && (j & mask) != 0) {
          j ^= mask;
          mask >>= 1;
        }
        j ^= mask;
      }
      for (int half = 1; half < _size; half *= 2) {
        final stride = _size ~/ (half * 2);
        for (int base = 0; base < _size; base += 2 * half) {
          for (int k = 0; k < half; k++) {
            final a = base + k, b = a + half, twiddle = k * stride;
            final x = real[b] * cosine[twiddle] - imag[b] * sine[twiddle];
            final y = real[b] * sine[twiddle] + imag[b] * cosine[twiddle];
            real[b] = real[a] - x;
            imag[b] = imag[a] - y;
            real[a] += x;
            imag[a] += y;
          }
        }
      }
      for (int i = 0; i < bands; i++) {
        double peak = 0;
        for (int bin = bandEdges[i]; bin < bandEdges[i + 1]; bin++) {
          peak = math.max(peak, real[bin] * real[bin] + imag[bin] * imag[bin]);
        }
        final db = 10 * math.log(math.max(1e-12, peak / 65536)) / math.ln10;
        output[frame * bands + i] = ((db + 78) * 255 / 78).round().clamp(
          0,
          255,
        );
      }
    }
    return output;
  }
}

typedef SpectrumJob = ({SampleRequest request, int start, String digest});
// 只静音解码所需片段，不采集麦克风或系统其他应用的声音。
Uint8List analyzeSpectrum(SpectrumJob job) => SpectrumTransform().analyze(
  decodeSamples(job.request, spectrumStart: job.start ~/ 1000),
);

// 共享两段频谱和一个后台任务。连续跳转只保留最近请求，旧歌的结果绝不绘制在新歌上。
class SpectrumCache extends ChangeNotifier {
  final _blocks = <SpectrumJob, Uint8List>{};
  SpectrumJob? _pending, _active;
  bool _closed = false;
  // 当前片段优先，临近结尾时提前计算下一段。
  Uint8List? frame(SampleRequest request, int position, String digest) {
    final start = position ~/ segmentMs * segmentMs;
    final job = (request: request, digest: digest, start: start);
    final bytes = _blocks[job];
    if (bytes == null) {
      _queue(job);
      return null;
    }
    if (position - start > segmentMs - 3500 &&
        start + segmentMs < request.durationMs) {
      _queue((request: request, digest: digest, start: start + segmentMs));
    }
    final offset = ((position - start) ~/ frameMs) * bands;
    return offset + bands > bytes.length
        ? null
        : Uint8List.sublistView(bytes, offset, offset + bands);
  }

  // 对损坏片段缓存空结果，防止播放期间反复启动失败的解码器。
  Future<void> _queue(SpectrumJob job) async {
    if (_closed || _blocks.containsKey(job) || _active == job) return;
    _pending = job;
    if (_active != null) return;
    while (!_closed && _pending != null) {
      final next = _pending!;
      _pending = null;
      _active = next;
      Uint8List result;
      try {
        result = await compute(analyzeSpectrum, next);
      } catch (_) {
        result = Uint8List(0);
      }
      if (_closed) return;
      _active = null;
      if (_blocks.length >= 2) _blocks.remove(_blocks.keys.first);
      _blocks[next] = result;
      notifyListeners();
    }
  }

  // 退出应用时忽略迟到的片段，不再向界面发通知。
  @override
  void dispose() {
    _closed = true;
    _pending = null;
    _blocks.clear();
    super.dispose();
  }
}

class MusicSpectrum extends StatefulWidget {
  final LibraryModel model;
  final SpectrumCache cache;
  final int style;
  final double height;
  // 所有页面共享频谱缓存，零值关闭绘制。
  const MusicSpectrum(
    this.model,
    this.cache,
    this.style, {
    super.key,
    this.height = 44,
  });
  // 隔离高频重绘，不触发歌曲列表或歌词重新布局。
  @override
  State<MusicSpectrum> createState() => _SpectrumState();
}

class _SpectrumState extends State<MusicSpectrum> with WidgetsBindingObserver {
  final levels = ValueNotifier<List<double>>(List.filled(bands, 0));
  Timer? clock;
  StreamSubscription<bool>? player;
  bool visible = true, enabled = false;
  Object? songKey;
  int? lastTime;
  // 播放状态驱动绘制定时器，暂停和隐藏窗口后停止采样。
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    player = widget.model.player.stream.playing.listen((_) => schedule());
    widget.cache.addListener(update);
  }

  // 复用同一个窗口时，隐藏面板不能继续请求新片段。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    enabled = TickerMode.valuesOf(context).enabled;
    schedule();
  }

  // 切歌或关闭频谱时清空上首歌的残影。
  @override
  void didUpdateWidget(MusicSpectrum old) {
    super.didUpdateWidget(old);
    schedule();
  }

  // 最小化和托盘隐藏期间不再发起新请求。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    schedule();
  }

  // 只有可见且正在播放时才使用定时器。
  void schedule() {
    final state = widget.model.player.state;
    if (visible &&
        enabled &&
        widget.style != 0 &&
        state.playing &&
        widget.model.current != null) {
      clock ??= Timer.periodic(
        const Duration(milliseconds: frameMs),
        (_) => update(),
      );
      update();
    } else {
      clock?.cancel();
      clock = null;
      lastTime = null;
      if (levels.value.any((v) => v != 0)) levels.value = List.filled(bands, 0);
    }
  }

  // 实际播放器时钟负责倍速和拖动同步，跳转时跳过衰减过渡。
  void update() {
    if (clock == null) return;
    final model = widget.model, song = model.current;
    if (song == null) return;
    final state = model.player.state;
    final position = math.max(0, state.position.inMilliseconds);
    final key = (song.digest, song.file, model.request, model.seekTicket);
    final reset =
        songKey != key ||
        lastTime == null ||
        (position - lastTime!).abs() > 300;
    lastTime = position;
    songKey = key;
    final request = (
      library: model.audio.library,
      file: path.join(model.root, song.file),
      durationMs: state.duration.inMilliseconds,
    );
    final bytes = model.opening
        ? null
        : widget.cache.frame(request, position, song.digest);
    final previous = levels.value;
    levels.value = List.generate(bands, (i) {
      final value = bytes == null ? 0.0 : bytes[i] / 255;
      return reset || value >= previous[i]
          ? value
          : math.max(value, previous[i] - .085);
    });
  }

  // 移除定时器及全部订阅，保留由主窗口拥有的缓存。
  @override
  void dispose() {
    clock?.cancel();
    player?.cancel();
    widget.cache.removeListener(update);
    WidgetsBinding.instance.removeObserver(this);
    levels.dispose();
    super.dispose();
  }

  // 仅重绘画布，颜色随用户主题变化。
  @override
  Widget build(BuildContext context) {
    if (widget.style == 0) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return RepaintBoundary(
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: CustomPaint(
          painter: _SpectrumPaint(
            levels,
            colors.primary,
            colors.tertiary,
            widget.style,
          ),
        ),
      ),
    );
  }
}

class _SpectrumPaint extends CustomPainter {
  final ValueListenable<List<double>> levels;
  final Color primary, secondary;
  final int style;
  // 直接监听频带值，避免每帧重建组件。
  _SpectrumPaint(this.levels, this.primary, this.secondary, this.style)
    : super(repaint: levels);
  // 两种视觉样式使用完全相同的采样数据，静音时不添加随机振幅。
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final step = size.width / bands;
    final pathLine = Path();
    final ink = Paint()
      ..shader = LinearGradient(
        colors: [primary, secondary, primary],
      ).createShader(Offset.zero & size);
    final floor = size.height - 2;
    for (int i = 0; i < bands; i++) {
      final x = step * (i + .5), y = floor - (floor - 2) * levels.value[i];
      if (style == 1) {
        final width = math.min(10.0, step * .63);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(x - width / 2, y, x + width / 2, floor + 1.5),
            Radius.circular(width * .5),
          ),
          ink,
        );
      } else if (i == 0) {
        pathLine.moveTo(x, y);
      } else {
        final oldY = floor - (floor - 2) * levels.value[i - 1];
        pathLine.cubicTo(x - step * .5, oldY, x - step * .5, y, x, y);
      }
    }
    if (style == 2) {
      canvas.drawPath(
        pathLine,
        ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      pathLine.lineTo(size.width - step * .5, size.height);
      pathLine.lineTo(step * .5, size.height);
      pathLine.close();
      canvas.drawPath(
        pathLine,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              primary.withValues(alpha: .38),
              primary.withValues(alpha: .02),
            ],
          ).createShader(Offset.zero & size),
      );
    }
  }

  // 切换主题或形状后立即使用新画笔。
  @override
  bool shouldRepaint(_SpectrumPaint old) =>
      old.style != style ||
      old.primary != primary ||
      old.secondary != secondary ||
      old.levels != levels;
}
