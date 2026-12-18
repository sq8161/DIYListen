// 文件名：spectrum_test.dart。功能：检查短时频谱与分段读取。用途：用已知频率及本地音频验证播放时的频带与时间定位。
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:diylisten/catalog.dart';
import 'package:diylisten/spectrum.dart';
import 'package:diylisten/player_views.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

// 默认只测试合成信号，开发机显式开启后才访问本地曲库。
void main() {
  testWidgets('黑胶暂停或隐藏时保留角度，恢复播放后继续旋转', checkRecordAnimation);
  test('不同频率与音量的正弦波落在对应频带，静音和残帧正确补零', checkTones);
  test(
    '直接从非零时间解码本地歌曲，按实际位置取帧，切歌不复用旧结果',
    checkLocalSegments,
    skip:
        !Platform.isWindows || !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

// 采样频率与静音解码器一致，避免测试依赖声卡或外部文件。
Int16List tone(int frequency, int amplitude) => Int16List.fromList(
  List.generate(
    16000,
    (i) => (math.sin(i * frequency * 2 * math.pi / 16000) * amplitude).round(),
  ),
);

// 通过FFT频点反算峰值落点，覆盖低音、人声和高频。
void checkTones() {
  final transform = SpectrumTransform();
  for (final frequency in [80, 440, 2000, 6000]) {
    final frames = transform.analyze(tone(frequency, 21000));
    expect(frames, hasLength(25 * bands));
    final first = frames.take(bands).toList();
    final peak = first.indexOf(first.reduce(math.max));
    final bin = (frequency * 1024 / 16000).round();
    expect(bin, inInclusiveRange(bandEdges[peak], bandEdges[peak + 1] - 1));
    expect(
      transform.analyze(tone(frequency, 2000))[peak],
      lessThan(first[peak]),
    );
  }
  final tail = transform.analyze(Int16List(641));
  expect(tail, hasLength(2 * bands));
  expect(tail, everyElement(0));
}

// 读取真实MP3与FLAC，额外检查异步缓存与直接计算的结果一致，且同一位置换曲时不会串帧。
Future<void> checkLocalSegments() async {
  final library = File(
    'build/windows/x64/runner/Release/libmpv-2.dll',
  ).absolute;
  final cache = SpectrumCache();
  addTearDown(cache.dispose);
  final songs = Directory('../music').listSync().whereType<File>().where(
    (song) =>
        ['.flac', '.mp3'].contains(path.extension(song.path).toLowerCase()),
  );
  var checked = 0;
  for (final song in songs) {
    final track = readTrack('..', path.relative(song.path, from: '..'), []);
    final duration = int.parse(track.value('duration'));
    if (duration < 41000) continue;
    final request = (
      library: library.path,
      file: song.absolute.path,
      durationMs: duration,
    );
    final frames = analyzeSpectrum((
      request: request,
      start: segmentMs,
      digest: '',
    ));
    expect(frames, hasLength(bands * segmentMs ~/ frameMs));
    expect(frames.any((level) => level > 0), isTrue);
    if (checked < 2) {
      const position = segmentMs + frameMs * 20;
      expect(cache.frame(request, position, ''), isNull);
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return cache.frame(request, position, '') == null;
      }).timeout(const Duration(seconds: 10));
      expect(
        cache.frame(request, position, ''),
        frames.sublist(20 * bands, 21 * bands),
      );
    }
    checked++;
  }
  expect(checked, greaterThan(0));
  print('spectrum checked=$checked, $bands bands, $frameMs ms/frame');
}

// 用可控的播放状态与测试时钟检查真实唱片组件，避免暂停和返回曲库后动画继续消耗资源。
Future<void> checkRecordAnimation(WidgetTester tester) async {
  final playback = StreamController<bool>.broadcast(sync: true);
  addTearDown(playback.close);
  // 固定组件在树中的位置，以便观察同一动画控制器在窗口切换前后的表现。
  Widget panel(bool enabled) => MaterialApp(
    home: TickerMode(
      enabled: enabled,
      child: RecordSleeve(
        playback: playback.stream,
        playing: false,
        artwork: const SizedBox.shrink(),
      ),
    ),
  );
  await tester.pumpWidget(panel(true));
  final rotation = tester
      .widget<RotationTransition>(find.byType(RotationTransition))
      .turns;
  expect(rotation.value, 0);
  playback.add(true);
  await tester.pump();
  await tester.pump(const Duration(seconds: 2));
  final paused = rotation.value;
  expect(paused, greaterThan(0));
  playback.add(false);
  await tester.pump(const Duration(seconds: 1));
  expect(rotation.value, paused);
  await tester.pumpWidget(panel(false));
  playback.add(true);
  await tester.pump(const Duration(seconds: 1));
  expect(rotation.value, paused);
  await tester.pumpWidget(panel(true));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  expect(rotation.value, greaterThan(paused));
  await tester.pumpWidget(const SizedBox.shrink());
  expect(playback.hasListener, isFalse);
}
