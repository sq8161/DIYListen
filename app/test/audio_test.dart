// 文件名：audio_test.dart。功能：验证音效配置、音量估算和真实的原生连续播放。用途：隔离临时项目，防止测试改变个人播放记录。
import 'dart:io';
import 'dart:typed_data';
import 'package:diylisten/audio_engine.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/loudness.dart';
import 'package:diylisten/playback.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show NativePlayer, MediaKit;
import 'package:path/path.dart' as path;
import 'native_playback_test.dart' show writeSilence, waitUntil;

final backend = File('build/windows/x64/runner/Release/libmpv-2.dll').absolute;

// 纯逻辑测试可以独立运行，依赖原生音频库的部分仅在构建完毕后运行。
void main() {
  test('标准化忽略静音，限制放大倍数并保护峰值', levels);
  test('倍速按真实时间统计，队列预览不消耗随机轮次', timing);
  test('均衡器、输出设备和过渡设置重开后保留，异常数据安全降级', preferences);
  final enabled = Platform.isWindows && backend.existsSync();
  test(
    '原生预载、插播更新、连续衔接、倍速和淡出暂停',
    nativeEffects,
    skip: !enabled,
    timeout: const Timeout(Duration(seconds: 55)),
  );
  test(
    '只读静音采样本地MP3和FLAC，核对估算增益',
    samples,
    skip: !enabled || !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

// 通过定幅信号隔离门限、增益上限和峰值限制的影响。
void levels() {
  final signal = Int16List(88200);
  expect(estimateGain(signal), 0);
  signal.fillRange(0, signal.length, 1000);
  expect(estimateGain(signal), 6);
  signal[100] = 32767;
  expect(estimateGain(signal), closeTo(-1, .01));
  signal.fillRange(0, signal.length, 16384);
  expect(estimateGain(signal), closeTo(-11.98, .05));
}

// 验证不同速度下的计次阈值依旧以媒体内容长度为准。
void timing() {
  final round = ListeningRound();
  round.sample(0, 4000, 0, playing: true, rate: 2);
  expect(round.sample(2000, 4000, 1000, playing: true, rate: 2), (
    elapsed: 1000,
    increment: true,
  ));
  expect(round.sample(3500, 4000, 1010, playing: true, rate: 2).elapsed, 0);
  final queue = PlayQueue(ids: [4, 8, 9]);
  expect(queue.peek(9), isNull);
  queue.changeMode(PlayMode.loop, 9);
  expect(queue.peek(9), 4);
  queue.changeMode(PlayMode.single, 9);
  expect(queue.peek(9), 9);
  queue.changeMode(PlayMode.shuffle, 4);
  final before = List.of(queue.order);
  expect(queue.peek(before.last), isNull);
  expect(queue.order, before);
}

// 只在本测试创建的目录读写SQLite，确保错误的滤镜参数无法进入原生后端。
void preferences() {
  final root = Directory.systemTemp.createTempSync('diylisten-eq-');
  final store = LibraryStore(root.path);
  try {
    final settings = AudioSettings()
      ..bands = List.of(presets['人声']!)
      ..equalizer = true
      ..normalize = true
      ..rate = 1.5
      ..mode = TransitionMode.fade
      ..device = 'example';
    settings.save(store.db);
    final saved = AudioSettings.load(store.db);
    expect(saved.preset, '人声');
    expect(saved.filters, contains('equalizer=f=1000'));
    expect(saved.headroom, 4);
    expect(saved.rate, 1.5);
    expect(saved.device, 'example');
    expect(saved.mode, TransitionMode.fade);
    expect(saved.normalize, isTrue);
    store.db.execute(
      "UPDATE view_settings SET preferences=? WHERE scope='audio'",
      ['{"rate":90,"bands":["oops"],"equalizer":true}'],
    );
    final repaired = AudioSettings.load(store.db);
    expect(repaired.rate, 2);
    expect(repaired.filters, isEmpty);
  } finally {
    store.close();
    root.deleteSync(recursive: true);
  }
}

// 实际解码三首静音音频，观察原生列表推进及曲目信息交接，避免仅凭界面状态判断衔接。
Future<void> nativeEffects() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend.path);
  final root = Directory.systemTemp.createTempSync('diylisten-effects-');
  for (final folder in ['music', 'lyric', 'cover']) {
    Directory(path.join(root.path, folder)).createSync();
  }
  for (final name in ['A', 'B', 'C']) {
    writeSilence(File(path.join(root.path, 'music', '$name.wav')), 4);
  }
  final model = LibraryModel(root.path, libraryPath: backend.path);
  try {
    await model.initialize();
    await waitUntil(
      () => model.player.state.duration.inSeconds == 4,
      model,
      '加载',
    );
    final audio = model.audio;
    final native = model.player.platform as NativePlayer;
    await model.setVolume(40, silence: true);
    final songs = model.visible;
    audio.settings
      ..rate = 1.5
      ..mode = TransitionMode.gapless
      ..normalize = true
      ..equalizer = true
      ..bands = List.of(presets['人声']!);
    await audio.update(transition: true);
    await waitUntil(() => !audio.analyzing, model, '静音分析');
    expect(audio.cached(songs.first), 0);
    expect(await native.getProperty('gapless-audio'), 'yes');
    expect(await native.getProperty('af'), contains('equalizer'));
    expect(model.player.state.rate, 1.5);
    await waitUntil(
      () => model.player.state.playlist.medias.length == 2,
      model,
      '预载第二首',
    );
    model.enqueue(songs.last.id, next: true);
    await model.preparing;
    expect(model.preparedId, songs.last.id);
    expect(
      model.player.state.playlist.medias.last.extras?['file'],
      songs.last.file,
    );
    // 原生列表推进时模型不应重新进入打开文件状态。
    final reopened = <int>[];
    model.addListener(() {
      if (model.opening && model.current != null)
        reopened.add(model.current!.id);
    });
    await model.toggle();
    await waitUntil(() => model.current?.id == songs.last.id, model, '原生衔接');
    await model.preparing;
    await waitUntil(() => model.preparedId == songs[1].id, model, '预载第三首');
    expect(model.stats[songs.first.id]?.plays, 1);
    expect(model.player.state.playing, isTrue);
    await waitUntil(() => model.current?.id == songs[1].id, model, '第三首');
    await model.preparing;
    expect(model.preparedId, isNull);
    expect(model.stats[songs.last.id]?.plays, 1);
    await waitUntil(() => model.finished, model, '自然停止');
    expect(reopened, isEmpty);
    audio.settings
      ..mode = TransitionMode.fade
      ..fadeMs = 200
      ..equalizer = false
      ..rate = 1;
    await audio.update(transition: true);
    expect(await native.getProperty('af'), isEmpty);
    await model.play(songs.first);
    await waitUntil(() => model.round.heardMs > 400, model, '淡入');
    expect(audio.envelope, 1);
    await model.toggle();
    await waitUntil(() => !model.player.state.playing, model, '淡出暂停');
    expect(audio.envelope, 0);
    expect(model.volume, 40);
    expect(model.muted, isTrue);
    await model.toggle();
    expect(audio.envelope, 1);
    expect(audio.outputVolume, 0);
  } finally {
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    root.deleteSync(recursive: true);
  }
}

// 开发机上只读抽样真实歌曲。解码器输出受限的临时PCM，不连接扬声器。
void samples() {
  final results = <double>[];
  for (final file in Directory(
    '../music',
  ).listSync(recursive: true).whereType<File>()) {
    if (!['.mp3', '.flac'].contains(path.extension(file.path).toLowerCase()))
      continue;
    final value = analyzeSong((
      library: backend.path,
      file: file.absolute.path,
      durationMs: 0,
    ));
    expect(value, inInclusiveRange(-18, 6));
    results.add(value);
  }
  expect(results, isNotEmpty);
  print(
    '静音采样${results.length}首，增益为${results.map((value) => value.toStringAsFixed(1)).join('、')}dB',
  );
}
