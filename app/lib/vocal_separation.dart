// 文件名：vocal_separation.dart。功能：分离歌声音轨并检测演唱区间。用途：在本地为强制对齐排除前奏和间奏。
import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

const vocalFolder = 'sherpa-onnx-spleeter-2stems-fp16';
const vocalFiles = {
  '$vocalFolder/vocals.fp16.onnx':
      '24cef84aedcd1fe87c0b743ef3370ad34dc1fabf6c9014d6128a75a538c7b668',
  '$vocalFolder/accompaniment.fp16.onnx':
      'd14cea55793cc531a5875f5f4da08207d1c5ab9292e8e0099a104eecb014fcc0',
};

// 与固定版本C接口保持相同的字段顺序和指针对齐。
final class _SeparatorConfig extends Struct {
  external Pointer<Utf8> vocals;
  external Pointer<Utf8> accompaniment;
  external Pointer<Utf8> uvr;
  @Int32()
  external int threads;
  @Int32()
  external int debug;
  external Pointer<Utf8> provider;
}

final class _Stem extends Struct {
  external Pointer<Pointer<Float>> channels;
  @Int32()
  external int count;
  @Int32()
  external int length;
}

final class _Output extends Struct {
  external Pointer<_Stem> stems;
  @Int32()
  external int count;
  @Int32()
  external int rate;
}

// 调用前由对齐器校验运行库和模型。分块限制内存占用，边缘多取半秒以减轻拼接噪声。
Int16List separateVocals(
  String home,
  Int16List samples,
  void Function(double) progress,
) {
  final runtime = DynamicLibrary.open(path.join(home, 'onnxruntime.dll'));
  final api = DynamicLibrary.open(path.join(home, 'sherpa-onnx-c-api.dll'));
  final create = api
      .lookupFunction<
        Pointer<Void> Function(Pointer<_SeparatorConfig>),
        Pointer<Void> Function(Pointer<_SeparatorConfig>)
      >('SherpaOnnxCreateOfflineSourceSeparation');
  final run = api
      .lookupFunction<
        Pointer<_Output> Function(
          Pointer<Void>,
          Pointer<Pointer<Float>>,
          Int32,
          Int32,
          Int32,
        ),
        Pointer<_Output> Function(
          Pointer<Void>,
          Pointer<Pointer<Float>>,
          int,
          int,
          int,
        )
      >('SherpaOnnxOfflineSourceSeparationProcess');
  final release = api
      .lookupFunction<
        Void Function(Pointer<_Output>),
        void Function(Pointer<_Output>)
      >('SherpaOnnxDestroySourceSeparationOutput');
  final close = api
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('SherpaOnnxDestroyOfflineSourceSeparation');
  try {
    return using((arena) {
      final config = arena<_SeparatorConfig>();
      config.ref.vocals = path
          .join(home, vocalFiles.keys.first)
          .toNativeUtf8(allocator: arena);
      config.ref.accompaniment = path
          .join(home, vocalFiles.keys.last)
          .toNativeUtf8(allocator: arena);
      config.ref.threads = 2;
      final handle = create(config);
      if (handle == nullptr) throw StateError('人声分离模型加载失败');
      try {
        const span = 16000 * 20;
        final buffer = arena<Float>(span + 16000);
        final channels = arena<Pointer<Float>>(2);
        channels[0] = buffer;
        channels[1] = buffer;
        final vocals = Int16List(samples.length);
        for (int start = 0; start < samples.length; start += span) {
          progress(start / samples.length);
          final left = math.max(0, start - 8000),
              end = math.min(samples.length, start + span),
              right = math.min(samples.length, end + 8000);
          final chunk = buffer.asTypedList(right - left);
          for (int j = 0; j < chunk.length; j++) {
            chunk[j] = samples[left + j] / 32768;
          }
          final output = run(handle, channels, 2, chunk.length, 16000);
          if (output == nullptr) throw StateError('未能分离人声');
          try {
            if (output.ref.count < 2 || output.ref.rate <= 0)
              throw StateError('模型未返回双轨');
            final stem = output.ref.stems[0];
            if (stem.count == 0 || stem.length == 0) throw StateError('没有人声数据');
            final voice = stem.channels[0].asTypedList(stem.length);
            // 以返回的实际采样率映射时间，避免分块累积漂移。
            for (int j = start; j < end; j++) {
              final k = math.min(
                voice.length - 1,
                (j - left) * output.ref.rate ~/ 16000,
              );
              vocals[j] = (voice[k] * 32768).round().clamp(-32768, 32767);
            }
          } finally {
            release(output);
          }
        }
        return vocals;
      } finally {
        close(handle);
      }
    });
  } finally {
    api.close();
    runtime.close();
  }
}

// 将持续的低能量区间排除在时间分配外，保留短停顿，不切断连读音节。
List<int> singingFrames(Int16List audio, int start, int end) {
  final energies = <double>[];
  for (int i = start * 16; i + 1600 <= end * 16; i += 1600) {
    double energy = 0;
    for (int j = i; j < i + 1600; j += 4) {
      energy += audio[j].abs();
    }
    energies.add(energy / 400);
  }
  if (energies.length < 20) return [];
  final sorted = [...energies]..sort();
  final threshold = math.max(18.0, sorted[sorted.length * 9 ~/ 10] * 0.105);
  final active = <int>[];
  int last = -100;
  for (int i = 1; i < energies.length - 1; i++) {
    if (energies[i] < threshold ||
        math.max(energies[i - 1], energies[i + 1]) < threshold)
      continue;
    for (int j = i - last <= 15 ? last + 1 : i; j <= i; j++) {
      active.add(start + j * 100);
    }
    last = i;
  }
  return active;
}
