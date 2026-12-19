// 文件名：audio_engine.dart。功能：管理均衡器、倍速、标准化、淡入淡出和输出设备。用途：为同一播放器提供持久化、可撤销的音频设置。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart'
    show AudioDevice, NativePlayer, Player;
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';
import 'loudness.dart';

enum TransitionMode {
  normal('普通'),
  fade('淡入淡出'),
  gapless('无缝衔接');

  final String label;
  // 展示中文名称，数据库只保存稳定的枚举标识。
  const TransitionMode(this.label);
}

const frequencies = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
const presets = <String, List<int>>{
  '平直': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  '流行': [-1, 1, 3, 2, 0, -1, 1, 3, 2, 0],
  '人声': [-4, -3, -2, 0, 2, 4, 3, 2, 0, -1],
  '摇滚': [4, 3, 2, 0, -2, -1, 2, 4, 3, 2],
  '低音增强': [5, 5, 4, 2, 0, 0, 0, 0, 0, 0],
  '古典': [2, 2, 1, 0, -1, -1, 0, 1, 2, 3],
};

class AudioSettings {
  List<int> bands = List.of(presets['平直']!);
  bool equalizer = false, normalize = false;
  double rate = 1;
  TransitionMode mode = TransitionMode.normal;
  int fadeMs = 600;
  String device = 'auto';
  // 默认保持原始信号路径，老项目升级后无需迁移或重写音频。
  AudioSettings();
  // 严格限制数值和类型，避免把用户项目里的字符串直接交给原生滤镜解析。
  factory AudioSettings.load(Database db) {
    final settings = AudioSettings();
    final row = db
        .select("SELECT preferences FROM view_settings WHERE scope='audio'")
        .firstOrNull;
    if (row == null) return settings;
    try {
      final saved = jsonDecode(row['preferences']);
      if (saved is! Map) return settings;
      if (saved['rate'] case num rate)
        settings.rate = rate.clamp(.5, 2.0).toDouble();
      if (saved['fadeMs'] case int value)
        settings.fadeMs = value.clamp(200, 2000);
      if (saved['device'] case String name) settings.device = name;
      settings.mode =
          TransitionMode.values
              .where((mode) => mode.name == saved['mode'])
              .firstOrNull ??
          TransitionMode.normal;
      settings.normalize = saved['normalize'] == true;
      final bands = saved['bands'];
      if (bands is List &&
          bands.length == frequencies.length &&
          bands.every((value) => value is int)) {
        settings.bands = bands
            .cast<int>()
            .map((gain) => gain.clamp(-12, 12))
            .toList();
        settings.equalizer = saved['equalizer'] == true;
      }
    } on FormatException {
      return settings;
    }
    return settings;
  }

  // 使用项目现有的设置表，数据库快照会同时保存这些参数。
  void save(Database db) {
    db.execute("INSERT OR REPLACE INTO view_settings VALUES('audio',?)", [
      jsonEncode({
        'rate': rate,
        'mode': mode.name,
        'fadeMs': fadeMs,
        'device': device,
        'equalizer': equalizer,
        'bands': bands,
        'normalize': normalize,
      }),
    ]);
  }

  // 通过频段值反推预设，用户编辑任意滑块后可以自动切换到自定义。
  String get preset =>
      presets.keys
          .where((key) => listEquals(presets[key], bands))
          .firstOrNull ??
      '自定义';

  // 只配置非零频段。当前Windows后端缺少自动格式转换滤镜，先显式转换为浮点平面采样。
  String get filters {
    if (!equalizer) return '';
    final nodes = [
      for (final (index, gain) in bands.indexed)
        if (gain != 0) 'equalizer=f=${frequencies[index]}:t=o:w=1:g=$gain',
    ];
    return nodes.isEmpty
        ? ''
        : 'format=format=floatp,lavfi=[${nodes.join(',')}]';
  }

  // 正增益时先降低整体电平，为均衡器峰值留出余量。
  double get headroom =>
      equalizer ? math.max(0, bands.reduce(math.max)).toDouble() : 0;
}

class AudioEngine extends ChangeNotifier {
  final Player player;
  final String root;
  final void Function(Object) onError;
  final VoidCallback onTransition;
  final String library;
  AudioSettings settings = AudioSettings();
  Database? db;
  late final StreamSubscription<List<AudioDevice>> deviceStream;
  Track? song;
  double baseVolume = 100, envelope = 1, gain = 0;
  // 定时停止单独控制衰减，取消时不改写基础音量、均衡器或切歌包络。
  double sleepGain = 1;
  bool closed = false, analyzing = false, tail = false, scanning = false;
  int fadeTicket = 0, version = 0;
  String status = '', activeDevice = 'auto', appliedFilters = '';
  Future<void> applying = Future.value();
  Track? nextSample;
  // 分析器使用随应用交付的同一音频库。测试时显式传入构建目录的动态库。
  AudioEngine(
    this.player,
    this.root,
    this.onError,
    this.onTransition, {
    String? libraryPath,
  }) : library =
           libraryPath ??
           path.join(
             File(Platform.resolvedExecutable).parent.path,
             'libmpv-2.dll',
           ) {
    deviceStream = player.stream.audioDevices.listen(devicesChanged);
  }

  // 设备名称是原生后端标识，自动输出始终可选，重复设备只显示一次。
  List<AudioDevice> get devices =>
      {AudioDevice.auto(), ...player.state.audioDevices}.toList();
  // 刷新输出列表，设备断开后切换到系统默认输出。
  void devicesChanged(List<AudioDevice> devices) {
    if (closed) return;
    if (db != null &&
        settings.device != 'auto' &&
        !devices.any((item) => item.name == settings.device)) {
      settings.device = 'auto';
      onError('所选音频设备已断开，已切换到系统默认输出');
      unawaited(update());
    }
    notifyListeners();
  }

  // 在首次打开歌曲前恢复参数，防止播放开头使用上次设备的音量。
  Future<void> load(Database database) async {
    db = database;
    settings = AudioSettings.load(database);
    await apply();
  }

  // 仅保存用户参数，不把渐变音量和每曲增益写入播放器断点。
  Future<void> update({bool transition = false}) async {
    if (closed || db == null) return;
    try {
      settings.save(db!);
    } catch (error) {
      onError('音频设置未保存：$error');
    }
    if (transition) {
      resetFade();
      onTransition();
    }
    syncGain();
    notifyListeners();
    await apply();
  }

  // 将连续修改串行提交到同一个解码器，尚未开始的中间状态可以跳过。
  Future<void> apply() {
    final ticket = ++version;
    applying = applying.then((_) async {
      if (closed || ticket != version) return;
      try {
        final native = player.platform as NativePlayer;
        final device =
            devices.where((item) => item.name == settings.device).firstOrNull ??
            AudioDevice.auto();
        if (activeDevice != device.name) {
          await player.setAudioDevice(device);
          activeDevice = device.name;
        }
        if (closed) return;
        if (player.state.rate != settings.rate)
          await player.setRate(settings.rate);
        if (closed) return;
        await native.setProperty(
          'gapless-audio',
          settings.mode == TransitionMode.gapless ? 'yes' : 'no',
        );
        final chain = settings.filters;
        if (closed) return;
        if (chain != appliedFilters) {
          await native.setProperty('af', chain);
          final effective = await native.getProperty('af');
          if (chain.isNotEmpty && !effective.contains('equalizer'))
            throw StateError('当前后端无法启用均衡器');
          appliedFilters = chain;
        }
        await output();
      } catch (error) {
        if (!closed) onError('音频设置未能生效：$error');
      }
    });
    return applying;
  }

  // libmpv的音量百分比对应三次方幅度，分贝增益须除以60后再换算。
  double get outputVolume =>
      (baseVolume *
              math.pow(10, (gain - settings.headroom) / 60) *
              envelope *
              sleepGain)
          .clamp(0.0, 125.0)
          .toDouble();
  // 静音时保留基础音量的上层状态，所有动态效果统一经过此出口。
  Future<void> output() async {
    if (!closed) await player.setVolume(outputVolume);
  }

  // 新曲目按内容摘要查找缓存。换曲期间旧分析只允许回填自身的缓存。
  void select(Track? track) {
    song = track;
    syncGain();
    if (!closed) notifyListeners();
  }

  // 检查已缓存的音量增益，离线项目不需要修改音频标签。
  double? cached(Track track) {
    final row = db!.select(
      'SELECT preferences FROM view_settings WHERE scope=?',
      ['rms1:${track.digest}'],
    ).firstOrNull;
    final value = double.tryParse(row?['preferences'] ?? '');
    return value != null && value.isFinite ? value.clamp(-18.0, 6.0) : null;
  }

  // 关闭功能即恢复原始音量，静音分析未完成时不阻塞播放。
  void syncGain() {
    nextSample = null;
    gain = 0;
    status = '';
    analyzing = false;
    final track = song;
    if (!settings.normalize || track == null || db == null) return;
    final saved = cached(track);
    if (saved != null) {
      gain = saved;
      status = '当前曲目 ${gain >= 0 ? '+' : ''}${gain.toStringAsFixed(1)}dB';
    } else {
      analyzing = true;
      status = '正在静音分析当前曲目…';
      nextSample = track;
      if (!scanning) unawaited(analyzePending());
    }
  }

  // 快速切歌时最多保留最后一个待分析请求，避免同时启动大量解码器。
  Future<void> analyzePending() async {
    scanning = true;
    try {
      while (nextSample != null && !closed) {
        final track = nextSample!;
        nextSample = null;
        try {
          final value = await compute(analyzeSong, (
            library: library,
            file: path.join(root, track.file),
            durationMs: int.tryParse(track.raw['duration'] ?? '') ?? 0,
          ));
          if (closed) return;
          db!.execute('INSERT OR REPLACE INTO view_settings VALUES(?,?)', [
            'rms1:${track.digest}',
            value.toString(),
          ]);
          if (song?.digest == track.digest && settings.normalize) {
            syncGain();
            await output();
          }
        } catch (error) {
          if (!closed && song?.digest == track.digest) {
            analyzing = false;
            status = '分析失败，保持原音量';
            onError('音量分析失败：$error');
          }
        }
        if (!closed) notifyListeners();
      }
    } finally {
      scanning = false;
    }
  }

  // 用户主动切歌、拖动进度或关闭渐变时，废弃先前的异步音量任务。
  void resetFade({bool silent = false}) {
    fadeTicket++;
    tail = false;
    envelope = silent ? 0 : 1;
  }

  // 使用单调时钟插值，防止设备响应慢时累积延迟。返回值表示本次渐变是否完整结束。
  Future<bool> ramp(double target, {int? duration}) async {
    final ticket = ++fadeTicket;
    final origin = envelope;
    final length = duration ?? settings.fadeMs;
    final clock = Stopwatch()..start();
    do {
      if (closed || ticket != fadeTicket) return false;
      final fraction = (clock.elapsedMilliseconds / length).clamp(0.0, 1.0);
      envelope = origin + (target - origin) * fraction;
      await output();
      if (fraction >= 1) return !closed && ticket == fadeTicket;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    } while (true);
  }

  // 自然结束依据剩余墙钟时间渐弱。倍速播放时同样保留用户设置的渐变时长。
  void fadeTail(int remainingMs, int durationMs) {
    if (tail || settings.mode != TransitionMode.fade || durationMs <= 0) return;
    final left = (remainingMs / settings.rate).round();
    if (left <= 0 ||
        left > math.min(settings.fadeMs, durationMs / settings.rate / 2))
      return;
    tail = true;
    unawaited(ramp(0, duration: left));
  }

  // 关闭后禁止隔离区返回的结果写入已经销毁或恢复后的数据库。
  @override
  void dispose() {
    closed = true;
    deviceStream.cancel();
    fadeTicket++;
    super.dispose();
  }
}
