// 文件名：lyric_alignment.dart。功能：解码波形并在本地将中文文本与音频强制对齐。用途：编辑器按需加载独立模型，避免上传音乐。
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;
import 'loudness.dart';
import 'vocal_separation.dart';
import 'dart:isolate';
import 'lyrics.dart';

// 每个区间只取绝对峰值，跨隔离区仅传递绘制所需的少量浮点数。
List<double> songWave(SampleRequest request) {
  final samples = decodeSamples(request, lyrics: true);
  final step = (samples.length / 800).ceil();
  return [
    for (int i = 0; i < samples.length; i += step)
      samples
              .getRange(i, math.min(samples.length, i + step))
              .fold<int>(0, (peak, sample) => math.max(peak, sample.abs())) /
          32768,
  ];
}

// 使用个人应用缓存，防止从导入曲库中执行未知DLL。
String alignmentHome() => path.join(
  Platform.environment['LOCALAPPDATA']!,
  'DIYListenTools',
  'alignment-2.0.4',
);
const acousticFolder = 'zh-aishell3-pinyin';
const runtimeFolder = 'sherpa-onnx-v2.0.4-win-x64-shared-MD-Release-no-tts';
const kitFiles = {
  'onnxruntime.dll':
      '422d776ab0e3218260f7f628fcb84606aaa5c21116f720c8619a6da5e0b2e0f9',
  'onnxruntime_providers_shared.dll':
      '0190137dee4933261c065c5d030c3568a68c7aa43cad942b4726a07011738bc2',
  'sherpa-onnx-c-api.dll':
      'ea2b0a61d57160b737360d27431921c5b306beb42215684ffe4494c9aee07e72',
  'zh-aishell3-pinyin/final.alimdl':
      '0c236b494bf485b2f893a171741d2de244f9560f0e312c5694be32a0ff3d28e3',
  'zh-aishell3-pinyin/lda.mat':
      '14bfaa7cbed77703cf811d2277fd8dbc15a4d3e776d784a39e40f62d56957b95',
  'zh-aishell3-pinyin/lexicon.txt':
      'cb6edc9956ca051ea1a6d593461c95ccd8f87074163b4bd18bd44375ce69b183',
  'zh-aishell3-pinyin/meta.json':
      '42f8f0d4f9f9c2d01028af64bb006347f162eeef7c9903078053457895418f02',
  'zh-aishell3-pinyin/phones.txt':
      '1d3b32c35580392757c7344471a6f7f926e48d1db4f0d12d02446567a3ed8686',
  'zh-aishell3-pinyin/tree':
      '10345787bd652ad1cb0ef48741d57187d4e90f01f6d900557093845073856b06',
};

// 解压前验证归档，运行前逐文件校验，拒绝截断、替换或版本不匹配。
bool validAlignmentKit(String directory) => verifyModels(directory, kitFiles);
// 单独检查可选组件，让未启用分离的用户只下载对齐器。
bool validVocals(String directory) => verifyModels(directory, vocalFiles);
// 每次启用时逐项验证，不仅凭目录是否存在判断安装成功。
bool verifyModels(String directory, Map<String, String> files) {
  for (final entry in files.entries) {
    final file = File(path.join(directory, entry.key));
    if (!file.existsSync() ||
        sha256.convert(file.readAsBytesSync()).toString() != entry.value)
      return false;
  }
  return true;
}

// 仅在用户确认后调用。使用Windows自带tar解出白名单内的文件，失败不改动已下载的内容。
Future<void> installAlignmentKit(
  HttpClient client,
  String home,
  void Function(String) status, {
  bool vocals = false,
}) async {
  final files = vocals ? vocalFiles : kitFiles;
  final directory = Directory(home);
  await directory.parent.create(recursive: true);
  final staging = await directory.parent.createTemp('align-');
  final tar = path.join(
    Platform.environment['SystemRoot']!,
    'System32',
    'tar.exe',
  );
  try {
    for (final model in vocals ? [true] : [true, false]) {
      final name = vocals
          ? vocalFolder
          : model
          ? acousticFolder
          : runtimeFolder;
      final tag = vocals
          ? 'source-separation-models'
          : model
          ? 'fa-models'
          : 'v2.0.4';
      final uri = Uri.https(
        'github.com',
        '/k2-fsa/sherpa-onnx/releases/download/$tag/$name.tar.bz2',
      );
      final response = await (await client.getUrl(
        uri,
      )).close().timeout(const Duration(seconds: 45));
      if (response.statusCode != 200)
        throw HttpException('下载失败（${response.statusCode}）');
      final archive = File(path.join(staging.path, '$name.tar.bz2'));
      final sink = archive.openWrite();
      int size = 0;
      try {
        await for (final chunk in response.timeout(
          const Duration(seconds: 60),
        )) {
          size += chunk.length;
          if (size > 36000000) throw const FormatException('下载大小异常');
          sink.add(chunk);
          status(
            '下载${vocals
                ? "人声模型"
                : model
                ? "中文模型"
                : "对齐引擎"} · ${(size / 1e6).toStringAsFixed(1)}MB',
          );
        }
      } finally {
        await sink.close();
      }
      final checksum = vocals
          ? 'd54561979bd2e08a51e7dbd99ac36bb47564e089eefd403636dbca93e811bba2'
          : model
          ? 'ed74fc6ab0bd051c24765dd79f5b28e83b95684e98940a3c42c86713c699d333'
          : '1499cb2ef70798fec2cd9061ef7d632b4cd437bb6505d253d19f8fa4156bba24';
      if ((await sha256.bind(archive.openRead()).first).toString() != checksum)
        throw const FormatException('对齐包校验失败');
      final result = await Process.run(tar, [
        '-xf',
        archive.path,
        '-C',
        staging.path,
        if (!model) ...['--strip-components', '2'],
        for (final file in files.keys)
          if (file.contains('/') == model) model ? file : '$name/lib/$file',
      ]);
      if (result.exitCode != 0) throw StateError('Windows解压失败，请检查系统tar工具');
    }
    if (!verifyModels(staging.path, files)) throw StateError('模型文件不完整');
    for (final file in files.keys) {
      final dest = File(path.join(directory.path, file));
      await dest.parent.create(recursive: true);
      await File(path.join(staging.path, file)).copy(dest.path);
    }
  } finally {
    await staging.delete(recursive: true);
  }
}

// 以下结构与固定版本的sherpa-onnx C接口对应，所有指针只在本次调用内有效。
final class _Config extends Struct {
  external Pointer<Utf8> folder;
  external Pointer<Utf8> lexicon;
  @Array(5)
  external Array<Float> options;
  @Int32()
  external int debug;
}

final class _Interval extends Struct {
  @Float()
  external double begin;
  @Float()
  external double end;
  external Pointer<Utf8> text;
}

final class _Tier extends Struct {
  external Pointer<Utf8> name;
  @Int32()
  external int count;
  external Pointer<_Interval> intervals;
}

final class _Result extends Struct {
  @Float()
  external double duration;
  external Pointer<Utf8> grid;
  @Int32()
  external int count;
  external Pointer<_Tier> tiers;
}

// 在后台隔离区按真实音频进行声学对齐，只传入用户已有的字，不猜测未提供的歌词。
List<int> alignCharacters(String home, Int16List samples, String text) {
  final runtime = DynamicLibrary.open(path.join(home, 'onnxruntime.dll'));
  final api = DynamicLibrary.open(path.join(home, 'sherpa-onnx-c-api.dll'));
  final create = api
      .lookupFunction<
        Pointer<Void> Function(Pointer<_Config>),
        Pointer<Void> Function(Pointer<_Config>)
      >('SherpaOnnxCreateForcedAligner');
  final streamFor = api
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('SherpaOnnxForcedAlignerCreateStream');
  final accept = api
      .lookupFunction<
        Void Function(Pointer<Void>, Int32, Pointer<Float>, Int32),
        void Function(Pointer<Void>, int, Pointer<Float>, int)
      >('SherpaOnnxAcceptWaveformOffline');
  final run = api
      .lookupFunction<
        Pointer<_Result> Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>),
        Pointer<_Result> Function(Pointer<Void>, Pointer<Void>, Pointer<Utf8>)
      >('SherpaOnnxForcedAlignerCompute');
  // 资源按结果、流、对齐器的逆序释放，原生库最后关闭。
  void destroy(String name, Pointer<Void> pointer) =>
      api.lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('SherpaOnnxDestroy$name')(pointer);
  try {
    return using((arena) {
      final folder = path.join(home, acousticFolder);
      final config = arena<_Config>();
      // 歌曲中的长前奏和背景伴奏容易导致候选路径过早被剪枝，允许扩大搜索范围。
      config.ref.options[0] = 36;
      config.ref.options[1] = 52;
      config.ref.options[4] = 0.018;
      config.ref.folder = folder.toNativeUtf8(allocator: arena);
      config.ref.lexicon = path
          .join(folder, 'lexicon.txt')
          .toNativeUtf8(allocator: arena);
      final aligner = create(config);
      if (aligner == nullptr) throw StateError('中文模型加载失败');
      try {
        final stream = streamFor(aligner);
        if (stream == nullptr) throw StateError('无法启动对齐');
        try {
          final pcm = arena<Float>(samples.length);
          final floats = pcm.asTypedList(samples.length);
          for (int i = 0; i < samples.length; i++) {
            floats[i] = samples[i] / 32768;
          }
          accept(stream, 16000, pcm, samples.length);
          final result = run(
            aligner,
            stream,
            text.toNativeUtf8(allocator: arena),
          );
          if (result == nullptr) return <int>[];
          try {
            if (result.ref.count < 2) throw StateError('没有字级对齐数据');
            final tier = result.ref.tiers[1];
            return [
              for (int i = 0; i < tier.count; i++)
                if (tier.intervals[i].text.toDartString().isNotEmpty)
                  (tier.intervals[i].begin * 1000).round(),
            ];
          } finally {
            destroy('ForcedAlignmentResult', result.cast());
          }
        } finally {
          destroy('OfflineStream', stream);
        }
      } finally {
        destroy('ForcedAligner', aligner);
      }
    });
  } finally {
    api.close();
    runtime.close();
  }
}

typedef AlignmentJob = ({
  SampleRequest audio,
  String home,
  List<String> lines,
  int start,
  int? end,
  Map<int, int> anchors,
});

// 对齐器按汉字建立时间轴，标点和空格附在相邻字上，保留用户输入的原始行和重复副歌。
List<LyricLine> alignSong(
  AlignmentJob job, {
  bool vocals = false,
  SendPort? updates,
  String? cancel,
}) {
  // 在模型分段边界检查取消信号，原生句柄始终通过finally正常释放。
  void report(double progress) {
    if (cancel != null && File(cancel).existsSync()) throw StateError('对齐已取消');
    updates?.send(progress);
  }

  report(0);
  final han = RegExp(r'[\u3400-\u9fff]');
  if (job.lines.isEmpty || job.lines.any((line) => !han.hasMatch(line)))
    throw const FormatException('中文对齐要求每行含汉字，请移除空行、纯英文和说明行');
  final text = han.allMatches(job.lines.join()).map((m) => m[0]!).join();
  if (text.length > 3000) throw const FormatException('请分段处理，每次最多3000字');
  if (!validAlignmentKit(job.home)) throw StateError('中文对齐组件缺失或损坏，请重新下载');
  var samples = decodeSamples(job.audio, lyrics: true);
  if (vocals) {
    if (!validVocals(job.home)) throw StateError('请先安装人声模型');
    samples = separateVocals(job.home, samples, (ratio) => report(ratio * .45));
  }
  final estimated = <int>{};
  final first = job.start * 16,
      last = math.min(samples.length, (job.end ?? 1200000) * 16);
  if (first < 0 || last - first < 16000 || last - first < text.length * 640)
    throw const FormatException('选定区间过短，请核对起止时间');
  // 手动标记的行首是可靠锚点。相邻锚点之间按字数估计短片段边界，避免长间奏耗尽解码路径。
  final limits = {0: job.start, ...job.anchors, job.lines.length: last ~/ 16};
  if (limits[0]! < job.start) limits[0] = job.start;
  final indices = limits.keys.toList()..sort();
  final marks = <int>[];
  for (int k = 1; k < indices.length; k++) {
    final left = indices[k - 1], right = indices[k];
    final start = limits[left]!, end = limits[right]!;
    final counts = job.lines
        .sublist(left, right)
        .map((s) => han.allMatches(s).length)
        .toList();
    final total = counts.reduce((a, b) => a + b);
    if (start < job.start || end - start < total * 50 || end > last ~/ 16)
      throw const FormatException('标记区间过短或顺序错误，请检查起止时间和手动标记');
    final active = singingFrames(samples, start, end);
    final enough = active.length >= total;
    // 按实际有声区间分配字数。用户给出的行首仍是确定的约束。
    int boundary(int count) {
      if (!enough || count == 0 && job.anchors.containsKey(left))
        return start + count * (end - start) ~/ total;
      if (count == total) return math.min(end, active.last + 200);
      return active[count * active.length ~/ total];
    }

    int taken = 0, chunk = 0, firstLine = left;
    for (int i = 0; i < counts.length; i++) {
      chunk += counts[i];
      if (chunk < 32 &&
          i < counts.length - 1 &&
          chunk * (end - start) < 18000 * total)
        continue;
      report(
        (vocals ? 0.45 : 0) + (vocals ? 0.55 : 1) * marks.length / text.length,
      );
      final begin = boundary(taken);
      taken += chunk;
      final finish = boundary(taken);
      final local = finish - begin < 350
          ? <int>[]
          : alignCharacters(
              job.home,
              Int16List.sublistView(samples, begin * 16, finish * 16),
              text.substring(marks.length, marks.length + chunk),
            );
      // 伴奏和拖音可能导致某段无法解码或大量汉字挤在片段末尾。
      // 只在失败片段内按字数估算，并把时间拉到附近能量上升的位置，其他片段仍保留声学结果。
      if (local.length != chunk ||
          local.last >= finish - begin ||
          local.last - local.first < (finish - begin) * .35) {
        for (int row = firstLine; row <= i + left; row++) {
          estimated.add(row);
        }
        local.clear();
        for (int n = 0; n < chunk; n++) {
          final center = enough
              ? boundary(taken - chunk + n)
              : begin + (finish - begin) * n ~/ chunk;
          final radius = math.min(40, (finish - begin) ~/ (chunk * 3));
          var best = center;
          var score = 0.0;
          for (
            int t = math.max(begin + 20, center - radius);
            t <= math.min(finish - 20, center + radius);
            t += 10
          ) {
            double change = 0;
            for (int j = 0; j < 320; j += 4) {
              change +=
                  samples[t * 16 + j].abs() - samples[t * 16 + j - 320].abs();
            }
            if (change > score) {
              best = t;
              score = change;
            }
          }
          local.add(math.max(local.isEmpty ? 0 : local.last + 1, best - begin));
        }
      }
      if (taken == chunk && job.anchors.containsKey(left)) local[0] = 0;
      marks.addAll(local.map((value) => value + begin));
      firstLine = left + i + 1;
      chunk = 0;
    }
  }
  int cursor = 0;
  final output = <LyricLine>[];
  for (final line in job.lines) {
    final letters = han.allMatches(line).toList();
    final words = <TimedPart>[];
    for (int i = 0; i < letters.length; i++) {
      final from = i == 0 ? 0 : letters[i].start;
      final to = i + 1 == letters.length ? line.length : letters[i + 1].start;
      words.add((start: marks[cursor++], text: line.substring(from, to)));
    }
    output.add(
      LyricLine(
        words.first.start,
        line,
        words,
        null,
        estimated.contains(output.length),
      ),
    );
  }
  report(1);
  return output;
}
