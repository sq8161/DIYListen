// 文件名：audio_system_test.dart。功能：验证变调、响度标签、声道与双路交接。用途：用静音合成曲和只读样本的副本回归实际Windows后端。
import 'dart:convert';
import 'dart:io';
import 'package:diylisten/audio_engine.dart';
import 'package:diylisten/crossfade.dart';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/playback_tools.dart';
import 'package:diylisten/playback.dart';
import 'package:diylisten/tag_header.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit, NativePlayer;
import 'package:path/path.dart' as path;
import 'native_playback_test.dart' show waitUntil, writeSilence;

final backend = File('build/windows/x64/runner/Release/libmpv-2.dll').absolute;

// 平台无关的规则始终执行。实际播放用例要求Windows构建，真实歌曲须显式开启。
void main() {
  test('随机换轮可以预载，接管前不改变顺序，编辑后重新预排', shufflePreview);
  test('个人曲线独立保存，损坏音效参数安全回退', preferences);
  test('独立音调、单声道与均衡器生成同一滤镜链', filters);
  final native = Platform.isWindows && backend.existsSync();
  test(
    '两路实际同时播放，交接不重复统计并响应暂停、定时与队列编辑',
    crossfade,
    skip: !native,
    timeout: const Timeout(Duration(seconds: 60)),
  );
  test(
    '真实FLAC标签增益与MP3混合交接、输出格式及音效还原',
    realMusic,
    skip: !native || !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 1)),
  );
}

// 模拟无缝、交叉淡化、普通回退及临时插播，确保预排不漏歌、不提前换轮。
void shufflePreview() {
  final queue = PlayQueue(ids: [1, 2, 3, 4], mode: PlayMode.shuffle);
  final next = queue.previewNext(4)!;
  expect(next, isNot(4));
  expect(queue.peek(4), isNull);
  expect(queue.previewNext(4), next);
  expect(queue.order, [1, 2, 3, 4]);
  queue.acceptNext(4, next);
  expect(queue.order.first, next);
  expect(queue.order.toSet(), {1, 2, 3, 4});
  final last = queue.order.last;
  final proposed = queue.previewNext(last);
  expect(queue.step(last, 1, natural: true), proposed);
  final tail = queue.order.last;
  final removed = queue.previewNext(tail)!;
  queue.remove(removed);
  expect(queue.previewNext(tail), isNot(removed));
  queue.enqueue(6, tail, next: true);
  expect(queue.previewNext(tail), 6);
  expect(const StopPlan(StopMode.queue).next(queue, 6), isNull);
}

// 持久化独立曲线并模拟非法设置，避免异常数值进入解码器。
void preferences() {
  final folder = Directory.systemTemp.createTempSync('diylisten-pref17-');
  final store = LibraryStore(folder.path);
  try {
    final settings = AudioSettings()
      ..equalizer = true
      ..mono = true
      ..balance = -30
      ..semitones = 5
      ..pauseOnDisconnect = false
      ..mode = TransitionMode.crossfade
      ..crossfadeMs = 5500
      ..replay = ReplayMode.album;
    settings.bands[0] = 7;
    settings.saveCurve('自用');
    settings.bands[0] = 1;
    expect(() => settings.saveCurve('电子'), throwsFormatException);
    settings.save(store.db);
    final actual = AudioSettings.load(store.db);
    expect(actual.curves['自用']!.first, 7);
    expect(actual.bands.first, 1);
    expect(actual.mono, isTrue);
    expect(actual.pauseOnDisconnect, isFalse);
    expect(actual.replay, ReplayMode.album);
    expect(actual.balance, -30);
    expect(actual.semitones, 5);
    expect(actual.crossfadeMs, 5500);
    expect(actual.mode, TransitionMode.crossfade);
    store.db.execute(
      "UPDATE view_settings SET preferences=? WHERE scope='audio'",
      [
        '{"replay":"track","normalize":true,"balance":-178,"semitones":99,"crossfadeMs":0,"curves":{"平直":[],"坏":[1]}}',
      ],
    );
    final repaired = AudioSettings.load(store.db);
    expect(repaired.normalize, isFalse);
    expect(repaired.balance, -100);
    expect(repaired.semitones, 12);
    expect(repaired.crossfadeMs, 500);
    expect(repaired.curves, isEmpty);
  } finally {
    store.close();
    folder.deleteSync(recursive: true);
  }
}

// 变调只改变重采样比，补偿后保持实际速度，短曲按倍速缩短重叠时长。
void filters() {
  final settings = AudioSettings()
    ..rate = 1.5
    ..semitones = 12
    ..mono = true
    ..equalizer = true
    ..bands = List.of(presets['电子']!);
  expect(settings.pitchRatio, 2);
  expect(settings.filters, contains('scaletempo=scale=0.75000000'));
  expect(settings.filters, contains('equalizer=f=31'));
  expect(settings.filters, startsWith('format=channels=mono'));
  expect(overlapLength(3000, 4000, 2), 1000);
  expect(overlapLength(3000, 90000, 1), 3000);
  settings
    ..mono = false
    ..equalizer = false
    ..semitones = 0;
  expect(settings.filters, isEmpty);
}

// 每次测试使用独立的空项目，不加载日常播放断点。
Directory workspace() {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend.path);
  final folder = Directory.systemTemp.createTempSync('diylisten-crossfade-');
  for (final name in ['music', 'lyric', 'cover']) {
    Directory(path.join(folder.path, name)).createSync();
  }
  addTearDown(() => folder.deleteSync(recursive: true));
  return folder;
}

// 等双路输出完全释放后再清理临时项目，避免文件仍被Windows解码器占用。
Future<void> shutdown(LibraryModel model) async {
  model.dispose();
  await model.audio.overlap.released;
  await Future<void>.delayed(const Duration(milliseconds: 600));
}

// 用三首静音PCM验证音量曲线、提前预载和插播，覆盖暂停与本曲结束停止优先级。
Future<void> crossfade() async {
  final folder = workspace();
  for (final name in ['A', 'B', 'C']) {
    writeSilence(File(path.join(folder.path, 'music', '$name.wav')), 5);
  }
  final model = LibraryModel(folder.path, libraryPath: backend.path);
  try {
    await model.initialize();
    await waitUntil(
      () => model.player.state.duration.inSeconds == 5 && !model.opening,
      model,
      '曲库可用',
    );
    final first = model.player, songs = model.visible;
    final audio = model.audio, mix = audio.overlap;
    audio.settings
      ..mode = TransitionMode.crossfade
      ..crossfadeMs = 1800;
    await model.setVolume(45);
    await audio.update(transition: true);
    await model.toggle();
    await waitUntil(() => mix.ready != null, model, '预载B');
    expect(mix.target, songs[1].id);
    model.enqueue(songs.last.id, next: true);
    await waitUntil(
      () => mix.ready != null && mix.target == songs.last.id,
      model,
      '改为预载C',
    );
    await waitUntil(
      () =>
          mix.outgoing != null &&
          mix.fraction > .2 &&
          model.player.state.playing,
      model,
      '双路交叉',
    );
    expect(model.current!.id, songs.last.id);
    expect(mix.outgoing, same(first));
    expect(model.player, isNot(same(first)));
    expect(first.state.playing, isTrue);
    expect(first.state.volume, inExclusiveRange(0, 45));
    expect(model.player.state.volume, inExclusiveRange(0, 45));
    await model.setVolume(45, silence: true);
    // media_kit在属性事件到达后才更新内存状态，先直接读取两台解码器，再核对事件回传。
    for (final player in [first, model.player]) {
      expect(
        double.parse(
          await (player.platform as NativePlayer).getProperty('volume'),
        ),
        0,
      );
    }
    await waitUntil(
      () => first.state.volume == 0 && model.player.state.volume == 0,
      model,
      '双路静音事件',
    );
    expect(mix.outgoing, same(first));
    expect(first.state.volume, 0);
    expect(model.player.state.volume, 0);
    await model.toggle();
    await waitUntil(
      () => mix.outgoing == null && !model.player.state.playing,
      model,
      '暂停取消尾音',
    );
    await model.seek(const Duration(milliseconds: 3050));
    model.setStop(const StopPlan(StopMode.song));
    await model.toggle();
    await waitUntil(() => model.finished, model, '本曲结束停止');
    expect(model.current!.id, songs.last.id);
    expect(model.stats[songs.first.id]?.plays, 1);
    expect(model.stats[songs[1].id], isNull);
    expect(
      model.journal.events(0, DateTime.now().millisecondsSinceEpoch),
      hasLength(2),
    );
  } finally {
    await shutdown(model);
  }
}

// 仅在新副本中注入已知的Vorbis增益标签，原文件只作为字节流来源，便于复现跨格式测试。
Future<void> realMusic() async {
  final folder = workspace();
  final files = Directory(
    '../music',
  ).listSync(recursive: true, followLinks: false).whereType<File>();
  final source = files.firstWhere(
    (file) => file.path.toLowerCase().endsWith('.flac'),
  );
  final tags = TagHeader(source, '.flac');
  tags.entries.removeWhere(
    (entry) => utf8
        .decode(entry, allowMalformed: true)
        .toLowerCase()
        .startsWith('replaygain_'),
  );
  for (final value in [
    'TRACK_GAIN=-4.5 dB',
    'ALBUM_GAIN=-2.5 dB',
    'TRACK_PEAK=0.90',
    'ALBUM_PEAK=0.95',
  ]) {
    tags.entries.add(utf8.encode('REPLAYGAIN_$value'));
  }
  final sink = File(path.join(folder.path, 'music', 'A.flac')).openWrite();
  sink.add(tags.rewrite({}));
  await sink.addStream(source.openRead(tags.audioStart));
  await sink.close();
  await files
      .firstWhere((file) => file.path.toLowerCase().endsWith('.mp3'))
      .copy(path.join(folder.path, 'music', 'B.mp3'));
  final model = LibraryModel(folder.path, libraryPath: backend.path);
  try {
    await model.initialize();
    await waitUntil(
      () => model.player.state.duration.inSeconds > 10 && !model.opening,
      model,
      '加载真实样本',
    );
    await model.setVolume(0, silence: true);
    final audio = model.audio;
    final flac = model.visible.firstWhere(
      (song) => song.file.endsWith('.flac'),
    );
    final mp3 = model.visible.firstWhere((song) => song.file.endsWith('.mp3'));
    model.queue.replace([flac.id, mp3.id], flac.id);
    audio.settings
      ..equalizer = true
      ..bands = List.of(presets['电子']!)
      ..mode = TransitionMode.crossfade
      ..crossfadeMs = 1500
      ..replay = ReplayMode.track
      ..semitones = 4
      ..mono = true
      ..rate = 1.25;
    await audio.update(transition: true);
    await model.play(flac);
    await waitUntil(
      () => model.round.heardMs > 450 && audio.outputInfo.isNotEmpty,
      model,
      '真实输出格式',
    );
    final native = model.player.platform as NativePlayer;
    print(
      'output=${audio.outputInfo} replay=${audio.replayInfo} af=${await native.getProperty('af')}',
    );
    expect(audio.outputInfo, contains('Hz'));
    expect(await native.getProperty('replaygain'), 'track');
    expect(audio.replayInfo, contains('-4.50'));
    expect(await native.getProperty('af'), contains('scaletempo'));
    expect(
      double.parse(await native.getProperty('speed')),
      closeTo(audio.settings.pitchRatio, .001),
    );
    audio.settings.replay = ReplayMode.album;
    await audio.update();
    await waitUntil(() => audio.replayInfo.contains('-2.50'), model, '切换专辑增益');
    await model.seek(model.player.state.duration - const Duration(seconds: 4));
    await waitUntil(
      () => audio.overlap.outgoing != null && model.current?.id == mp3.id,
      model,
      'FLAC与MP3交接',
    );
    expect(audio.overlap.outgoing!.state.volume, 0);
    await waitUntil(
      () => audio.overlap.outgoing == null && model.round.heardMs > 900,
      model,
      'MP3继续播放',
    );
    expect(model.player.state.volume, 0);
    final second = model.player.platform as NativePlayer;
    expect(await second.getProperty('af'), contains('equalizer'));
    expect(await second.getProperty('replaygain'), 'album');
    audio.settings = AudioSettings();
    await audio.update(transition: true);
    expect(await second.getProperty('af'), isEmpty);
    expect(await second.getProperty('audio-pitch-correction'), 'yes');
    expect(double.parse(await second.getProperty('speed')), 1);
    expect(await second.getProperty('replaygain'), 'no');
    expect(model.muted, isTrue);
    audio.settings.device = 'wasapi/unplugged';
    audio.devicesChanged([]);
    await waitUntil(
      () => !model.player.state.playing && audio.settings.device == 'auto',
      model,
      '指定设备断开暂停',
    );
    expect(model.notice, contains('断开'));
    await audio.applying;
  } finally {
    await shutdown(model);
  }
}
