// 文件名：native_playback_test.dart。功能：使用Windows原生音频后端验证播放。用途：使用临时静音曲库和可选只读样本进行集成测试。
import 'dart:io';
import 'dart:typed_data';
import 'package:diylisten/library_model.dart';
import 'package:diylisten/lyric_controller.dart';
import 'package:diylisten/playback.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart'
    show MediaKit, Media, Player, PlayerConfiguration;
import 'package:path/path.dart' as path;

// 在已完成Windows构建的开发机使用随程序分发的音频库，其他平台保留纯逻辑测试。
void main() {
  final backend = File('build/windows/x64/runner/Release/libmpv-2.dll');
  test(
    '原生播放、独立快照、静音、跳转、暂停恢复和自然切歌',
    () => playSilence(backend.absolute.path),
    skip: !Platform.isWindows || !backend.existsSync(),
    timeout: const Timeout(Duration(seconds: 50)),
  );
  test(
    '损坏音频跳过，循环队列全损坏时停止',
    () => skipInvalid(backend.absolute.path),
    skip: !Platform.isWindows || !backend.existsSync(),
    timeout: const Timeout(Duration(seconds: 30)),
  );
  test(
    '写回占用中的曲目后保留暂停、播放位置、队列、评分和计次',
    () => editPlayingCopy(backend.absolute.path),
    skip:
        !Platform.isWindows ||
        !backend.existsSync() ||
        !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    '只读抽听项目的MP3和FLAC，核对原生时长与播放进度',
    () => checkMusic(backend.absolute.path),
    skip:
        !Platform.isWindows ||
        !backend.existsSync() ||
        !const bool.fromEnvironment('CHECK_LOCAL_MUSIC'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

// 生成单声道16位静音PCM，测试不访问用户歌曲也不会产生听觉干扰。
void writeSilence(File song, int seconds) {
  final bytes = seconds * 16000;
  final wave = ByteData(bytes + 44);
  wave.buffer.asUint8List().setAll(0, 'RIFF'.codeUnits);
  wave.buffer.asUint8List().setAll(8, 'WAVEfmt '.codeUnits);
  wave.buffer.asUint8List().setAll(36, 'data'.codeUnits);
  wave.setUint32(4, bytes + 36, Endian.little);
  wave.setUint32(16, 16, Endian.little);
  wave.setUint16(20, 1, Endian.little);
  wave.setUint16(22, 1, Endian.little);
  wave.setUint32(24, 8000, Endian.little);
  wave.setUint32(28, 16000, Endian.little);
  wave.setUint16(32, 2, Endian.little);
  wave.setUint16(34, 16, Endian.little);
  wave.setUint32(40, bytes, Endian.little);
  song.writeAsBytesSync(wave.buffer.asUint8List());
}

// 轮询真实播放器状态，不假定特定设备的媒体打开时间。
Future<void> waitUntil(
  bool Function() ready,
  LibraryModel model,
  String step,
) async {
  for (int attempt = 0; attempt < 120; attempt++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 75));
  }
  fail(
    '$step超时，提示为${model.notice}，进度为${model.player.state.position}，曲长为${model.player.state.duration}，实听为${model.round.heardMs}',
  );
}

// 两次打开同一临时目录，核对恢复前后的歌曲、时间和统计是否一致。
Future<void> playSilence(String backend) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend);
  final root = Directory.systemTemp.createTempSync('diylisten-audio-');
  for (final folder in ['music', 'lyric', 'cover']) {
    Directory(path.join(root.path, folder)).createSync();
  }
  writeSilence(File(path.join(root.path, 'music', 'A.wav')), 6);
  writeSilence(File(path.join(root.path, 'music', 'B.wav')), 3);
  File(
    path.join(root.path, 'lyric', 'A.lrc'),
  ).writeAsStringSync('[00:00]起始句\n[00:01.90]暂停目标');
  var model = LibraryModel(root.path);
  try {
    await model.initialize();
    await waitUntil(
      () => model.player.state.duration.inSeconds == 6,
      model,
      '预载',
    );
    expect(model.player.state.playing, isFalse);
    // 校验暂停时精确跳到行首，不允许因解码帧取整而显示前一句。
    final lyrics = LyricController(model)..sync();
    try {
      await model.seek(const Duration(milliseconds: 1900));
      expect(lyrics.frame.text, '暂停目标');
      expect(lyrics.frame.progress, 0);
      expect(model.player.state.playing, isFalse);
    } finally {
      lyrics.dispose();
    }
    final first = model.visible.first;
    final second = model.visible.last;
    await model.setVolume(28, silence: true);
    await model.play(first, fromList: true);
    model.choose('其他歌手');
    expect(model.visible, isEmpty);
    expect(model.queue.order, [first.id, second.id]);
    await waitUntil(() => model.round.heardMs > 550, model, '开始播放');
    await model.seek(const Duration(seconds: 2));
    await waitUntil(
      () => model.player.state.position.inMilliseconds > 2450,
      model,
      '跳转',
    );
    await model.toggle();
    await waitUntil(() => !model.player.state.playing, model, '暂停');
    expect(model.round.heardMs, lessThan(2200));
    final saved = model.round.positionMs;
    final heard = model.round.heardMs;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(model.round.heardMs, heard);
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    model = LibraryModel(root.path);
    await model.initialize();
    await waitUntil(
      () => (model.player.state.position.inMilliseconds - saved).abs() < 300,
      model,
      '断点恢复',
    );
    expect(model.player.state.playing, isFalse);
    expect(model.volume, 28);
    expect(model.muted, isTrue);
    expect(model.round.heardMs, heard);
    expect(model.stats[first.id]?.elapsedMs, heard);
    // 无播放记录的第二首升序在前，排序不能改变续播队列。
    for (final field in ['累计时长', '最近播放']) {
      model.sort = field;
      expect(model.visible.first.id, second.id);
      expect(model.queue.order, [first.id, second.id]);
    }
    await model.toggle();
    await waitUntil(() => model.current?.id == second.id, model, '自动换曲');
    expect(model.stats[first.id]?.plays, 1);
    model.sort = '播放次数';
    expect(model.visible.first.id, second.id);
    await waitUntil(() => model.finished, model, '顺序末尾停止');
    expect(model.stats[second.id]?.plays, 1);
    model.changeMode(PlayMode.single);
    await model.toggle();
    await waitUntil(
      () => model.stats[second.id]?.plays == 3,
      model,
      '单曲循环重新计次',
    );
    expect(model.current?.id, second.id);
  } finally {
    if (!model.closed) model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await root.delete(recursive: true);
  }
}

// 需显式启用才能读取项目音频，直接调用静音播放器，不打开曲库数据库。
Future<void> checkMusic(String backend) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend);
  final player = Player(configuration: const PlayerConfiguration(muted: true));
  final counts = <String, int>{};
  try {
    await player.setVolume(0);
    final songs = Directory(
      '../music',
    ).listSync(recursive: true, followLinks: false).whereType<File>();
    for (final song in songs) {
      final format = path.extension(song.path).toLowerCase();
      if (!['.mp3', '.flac'].contains(format)) continue;
      await player.stop();
      await player.open(Media(song.absolute.uri.toString()));
      for (int i = 0; i < 100; i++) {
        if (player.state.position.inMilliseconds >= 300 &&
            player.state.duration > Duration.zero)
          break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(player.state.volume, 0);
      expect(
        player.state.duration,
        greaterThan(Duration.zero),
        reason: song.path,
      );
      expect(
        player.state.position.inMilliseconds,
        greaterThanOrEqualTo(300),
        reason: song.path,
      );
      counts[format] = (counts[format] ?? 0) + 1;
    }
    expect(counts, isNotEmpty);
    print('已静音解码并验证进度：$counts');
  } finally {
    await player.dispose();
  }
}

// 真实解码错误可能产生多条消息，验证不会跳过正常后继或在全坏队列中空转。
Future<void> skipInvalid(String backend) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend);
  final root = Directory.systemTemp.createTempSync('diylisten-invalid-');
  for (final folder in ['music', 'lyric', 'cover']) {
    Directory(path.join(root.path, folder)).createSync();
  }
  writeSilence(File(path.join(root.path, 'music', 'A.wav')), 8);
  for (final filename in ['B.wav', 'C.wav']) {
    File(path.join(root.path, 'music', filename)).writeAsStringSync('invalid');
  }
  final model = LibraryModel(root.path);
  try {
    await model.initialize();
    await waitUntil(
      () => model.player.state.duration.inSeconds == 8,
      model,
      '加载正常音频',
    );
    final songs = model.visible;
    final valid = songs.first, broken = songs[1], other = songs.last;
    model.changeMode(PlayMode.loop);
    await model.play(broken, fromList: true);
    await waitUntil(
      () => model.current?.id == valid.id && model.round.heardMs > 400,
      model,
      '跨越损坏文件',
    );
    expect(model.stats[broken.id], isNull);
    expect(model.stats[other.id], isNull);
    await model.play(broken);
    model.removeQueued(valid.id);
    await waitUntil(
      () => model.finished && !model.player.state.playing,
      model,
      '全坏队列停止',
    );
    final attempts = model.request;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(model.request, attempts);
    expect(model.notice, contains('已停止播放'));
  } finally {
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await root.delete(recursive: true);
  }
}

// 从真实曲库只读复制一首歌，在临时项目验证播放器释放句柄以及数据库回读。
Future<void> editPlayingCopy(String backend) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(libmpv: backend);
  final root = Directory.systemTemp.createTempSync('diylisten-current-');
  for (final folder in ['music', 'lyric', 'cover']) {
    Directory(path.join(root.path, folder)).createSync();
  }
  final sample = Directory('../music').listSync().whereType<File>().firstWhere(
    (song) => song.path.toLowerCase().endsWith('.mp3'),
  );
  await sample.copy(path.join(root.path, 'music', '播放测试.mp3'));
  final model = LibraryModel(root.path);
  try {
    await model.initialize();
    await waitUntil(
      () => model.player.state.duration.inSeconds > 5,
      model,
      '预载测试副本',
    );
    final id = model.current!.id;
    model.save(model.current!, rating: 4);
    await model.setVolume(0, silence: true);
    await model.seek(const Duration(seconds: 3));
    await model.updateTracks([model.current!], {'genre': '爵士'}, write: false);
    expect(model.current!.overrides, contains('genre'));
    await model.updateTracks([model.current!], {'genre': '爵士'}, write: true);
    await waitUntil(
      () => model.player.state.position.inMilliseconds > 2600,
      model,
      '写回后恢复断点',
    );
    expect(model.player.state.playing, isFalse);
    expect(model.current!.overrides, isNot(contains('genre')));
    expect(model.current!.value('genre'), '爵士');
    await model.toggle();
    await waitUntil(() => model.round.heardMs > 350, model, '写回前静音播放');
    final heard = model.round.heardMs;
    await model.updateTracks(
      [model.current!],
      {'composer': '测试作曲'},
      write: true,
    );
    await waitUntil(
      () => model.player.state.playing && model.round.heardMs > heard,
      model,
      '写回后继续播放',
    );
    expect(model.current!.id, id);
    expect(model.current!.rating, 4);
    expect(model.current!.value('composer'), '测试作曲');
    expect(model.current!.value('genre'), '爵士');
    expect(model.queue.order, [id]);
    expect(model.stats[id]!.plays, 0);
  } finally {
    model.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 650));
    await root.delete(recursive: true);
  }
}
