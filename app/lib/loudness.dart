// 文件名：loudness.dart。功能：在独立隔离区静音采样。用途：为音量标准化、歌词对齐与频谱提供PCM数据。
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

// 每400毫秒计算一块双声道均方能量。忽略长静音和比平均能量低10分贝的块，避免放大前奏噪声。
double estimateGain(Int16List samples) {
  const block = 44100 * 2 * 400 ~/ 1000;
  final levels = <double>[];
  int peak = 0;
  for (int start = 0; start < samples.length; start += block) {
    final end = math.min(start + block, samples.length);
    double energy = 0;
    for (int index = start; index < end; index++) {
      final value = samples[index];
      peak = math.max(peak, value.abs());
      energy += value * value;
    }
    final mean = energy / (end - start) / (32768 * 32768);
    if (mean > 1e-6) levels.add(mean);
  }
  if (levels.isEmpty) return 0;
  final average = levels.reduce((sum, value) => sum + value) / levels.length;
  final active = levels.where((value) => value >= average * .1).toList();
  final power = active.reduce((sum, value) => sum + value) / active.length;
  final target = -18 - 10 * math.log(power) / math.ln10;
  // 至多提升6分贝，并为样本峰值保留约1分贝余量。此处估计的是均方根电平。
  final ceiling = 20 * math.log(32768 / peak) / math.ln10 - 1;
  return math.min(target, ceiling).clamp(-18.0, 6.0).toDouble();
}

typedef SampleRequest = ({String library, String file, int durationMs});

// 使用单独的libmpv实例输出限长原始PCM。隔离区只返回增益，不向主界面传递大块音频。
double analyzeSong(SampleRequest request) {
  return estimateGain(decodeSamples(request));
}

// 音量分析只取中段；波形与歌词对齐需要从零点开始的16kHz单声道，复用同一套静音解码及资源释放。
Int16List decodeSamples(
  SampleRequest request, {
  bool lyrics = false,
  int? spectrumStart,
}) {
  final library = DynamicLibrary.open(request.library);
  // 每个频谱片段都单独打开动态库。解码器销毁后归还本次引用，避免长时间播放时持续累积。
  try {
    return _readSamples(library, request, lyrics, spectrumStart);
  } finally {
    library.close();
  }
}

// 在调用者持有的动态库引用内完成查找和解码，先销毁上下文，再允许上层释放库。
Int16List _readSamples(
  DynamicLibrary library,
  SampleRequest request,
  bool lyrics,
  int? spectrumStart,
) {
  final create = library
      .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
        'mpv_create',
      );
  final initialize = library
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('mpv_initialize');
  final option = library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
      >('mpv_set_option_string');
  final command = library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Pointer<Utf8>>),
        int Function(Pointer<Void>, Pointer<Pointer<Utf8>>)
      >('mpv_command');
  final wait = library
      .lookupFunction<
        Pointer<Int32> Function(Pointer<Void>, Double),
        Pointer<Int32> Function(Pointer<Void>, double)
      >('mpv_wait_event');
  final close = library
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('mpv_terminate_destroy');
  final folder = Directory.systemTemp.createTempSync('DIYListen-level-');
  final pcm = File(path.join(folder.path, 'sample.pcm'));
  try {
    final context = create();
    if (context == nullptr) throw StateError('无法创建音量分析器');
    try {
      using((arena) {
        // 取歌曲中部最多45秒。禁用自动加载、视频和音频设备，以免分析过程发声。
        final offset = math.max(0, (request.durationMs - 45000) ~/ 2000);
        // 频谱只解码当前位置附近的短片段。额外采样覆盖最后一帧的窗宽。
        final mono = lyrics || spectrumStart != null;
        final options = {
          'config': 'no',
          'load-scripts': 'no',
          'audio-file-auto': 'no',
          'sub-auto': 'no',
          'vid': 'no',
          'sid': 'no',
          'idle': 'yes',
          'keep-open': 'no',
          'gapless-audio': 'no',
          'ao': 'pcm',
          'ao-pcm-waveheader': 'no',
          'ao-pcm-file': pcm.path,
          'audio-format': 's16',
          'audio-channels': mono ? 'mono' : 'stereo',
          'audio-samplerate': mono ? '16000' : '44100',
          'start': spectrumStart != null
              ? '$spectrumStart'
              : lyrics
              ? '0'
              : '$offset',
          'length': spectrumStart != null
              ? '21'
              : lyrics
              ? '1201'
              : '45',
          'volume': '100',
          'replaygain': 'no',
        };
        for (final entry in options.entries) {
          if (option(
                context,
                entry.key.toNativeUtf8(allocator: arena),
                entry.value.toNativeUtf8(allocator: arena),
              ) <
              0) {
            throw StateError('分析器不支持${entry.key}');
          }
        }
        if (initialize(context) < 0) throw StateError('分析器初始化失败');
        final args = arena<Pointer<Utf8>>(3);
        args[0] = 'loadfile'.toNativeUtf8(allocator: arena);
        args[1] = request.file.toNativeUtf8(allocator: arena);
        args[2] = nullptr;
        if (command(context, args) < 0) throw StateError('无法打开采样文件');
        final clock = Stopwatch()..start();
        // mpv_event的首字段是事件类型。只等当前文件结束，损坏文件或设备异常时限制等待时间。
        const endFile = 7;
        while (wait(context, .15).value != endFile) {
          if (clock.elapsed.inSeconds >= (lyrics ? 90 : 20))
            throw StateError('静音采样超时');
        }
      });
    } finally {
      close(context);
    }
    if (!pcm.existsSync() || pcm.lengthSync() < 4) throw StateError('没有可分析的音频');
    final bytes = pcm.readAsBytesSync();
    return Int16List.view(bytes.buffer, bytes.offsetInBytes, bytes.length ~/ 2);
  } finally {
    if (pcm.existsSync()) pcm.deleteSync();
    folder.deleteSync();
  }
}
