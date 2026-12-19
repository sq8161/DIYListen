// 文件名：audio_engine.dart。功能：管理均衡器、倍速、标准化、淡入淡出和输出设备。用途：为同一播放器提供持久化、可撤销的音频设置。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart'
    show AudioDevice, NativePlayer, Player;
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';
import 'crossfade.dart';
import 'loudness.dart';

enum TransitionMode {
  normal('普通'),
  fade('淡入淡出'),
  gapless('无缝衔接'),
  crossfade('交叉淡化');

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
  '电子': [4, 3, 1, -1, -2, 0, 2, 2, 4, 3],
};

enum ReplayMode {
  off('关闭', 'no'),
  track('单曲', 'track'),
  album('专辑', 'album');

  final String label, option;
  // 只把受控枚举传给解码器，标签缺失时保留原始音量。
  const ReplayMode(this.label, this.option);
}

class AudioSettings {
  List<int> bands = List.of(presets['平直']!);
  bool equalizer = false, normalize = false;
  double rate = 1;
  int semitones = 0, balance = 0, crossfadeMs = 3000;
  bool mono = false, pauseOnDisconnect = true;
  ReplayMode replay = ReplayMode.off;
  final curves = <String, List<int>>{};
  // 控件与导入共用名称约束，内置方案永远不能被用户覆盖。
  void saveCurve(String name) {
    final key = name.trim();
    if (key.isEmpty ||
        key.length > 24 ||
        presets.containsKey(key) ||
        key == '自定义')
      throw const FormatException('请填写1至24个字符，且不要使用内置名称');
    if (curves.length >= 40 && !curves.containsKey(key))
      throw const FormatException('最多可保存40套自定义方案');
    curves[key] = List.of(bands);
  }

  // 显示全部方案，后续操作只复制频段数值，不与保存的曲线共享引用。
  Map<String, List<int>> get allCurves => {...presets, ...curves};
  // 以十二平均律换算重采样比，时间伸缩滤镜会抵消对速度的影响。
  double get pitchRatio => math.pow(2, semitones / 12).toDouble();
  // 音效入口仅在信号路径实际发生变化时着色。
  bool get enhanced =>
      equalizer ||
      normalize ||
      replay != ReplayMode.off ||
      rate != 1 ||
      semitones != 0 ||
      balance != 0 ||
      mono ||
      mode != TransitionMode.normal;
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
      if (saved['crossfadeMs'] case int ms)
        settings.crossfadeMs = ms.clamp(500, 10000);
      if (saved['balance'] case int value)
        settings.balance = value.clamp(-100, 100);
      if (saved['semitones'] case int value)
        settings.semitones = value.clamp(-12, 12);
      settings.mono = saved['mono'] == true;
      settings.pauseOnDisconnect = saved['pauseOnDisconnect'] != false;
      settings.replay =
          ReplayMode.values
              .where((item) => item.name == saved['replay'])
              .firstOrNull ??
          ReplayMode.off;
      settings.normalize =
          saved['normalize'] == true && settings.replay == ReplayMode.off;
      if (saved['curves'] case Map curves) {
        for (final entry in curves.entries.take(40)) {
          final key = entry.key, values = entry.value;
          if (key is! String ||
              key.trim().isEmpty ||
              key.length > 24 ||
              presets.containsKey(key.trim()) ||
              key.trim() == '自定义')
            continue;
          if (values is List &&
              values.length == frequencies.length &&
              values.every((gain) => gain is int)) {
            settings.curves[key.trim()] = values
                .cast<int>()
                .map((gain) => gain.clamp(-12, 12))
                .toList();
          }
        }
      }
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
        'curves': curves,
        'crossfadeMs': crossfadeMs,
        'semitones': semitones,
        'mono': mono,
        'balance': balance,
        'pauseOnDisconnect': pauseOnDisconnect,
        'replay': replay.name,
      }),
    ]);
  }

  // 通过频段值反推预设，用户编辑任意滑块后可以自动切换到自定义。
  String get preset =>
      allCurves.entries
          .where((entry) => listEquals(entry.value, bands))
          .firstOrNull
          ?.key ??
      '自定义';

  // 只配置非零频段。当前Windows后端缺少自动格式转换滤镜，先显式转换为浮点平面采样。
  String get filters {
    final nodes = [
      for (final (index, gain) in bands.indexed)
        if (equalizer && gain != 0)
          'equalizer=f=${frequencies[index]}:t=o:w=1:g=$gain',
    ];
    // 只提交一条完整滤镜链，单独调用播放器的变调接口会覆盖已配置的均衡器。
    return [
      if (mono) 'format=channels=mono',
      if (nodes.isNotEmpty) 'format=format=floatp,lavfi=[${nodes.join(',')}]',
      if (semitones != 0)
        'scaletempo=scale=${(rate / pitchRatio).toStringAsFixed(8)}',
    ].join(',');
  }

  // 正增益时先降低整体电平，为均衡器峰值留出余量。
  double get headroom =>
      equalizer ? math.max(0, bands.reduce(math.max)).toDouble() : 0;
}

class AudioEngine extends ChangeNotifier {
  Player player;
  final String root;
  final void Function(Object) onError;
  final VoidCallback onTransition;
  final String library;
  AudioSettings settings = AudioSettings();
  Database? db;
  late StreamSubscription<List<AudioDevice>> deviceStream;
  VoidCallback? onDisconnect;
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
      unawaited(_fallback());
    } else if (db != null && settings.device != activeDevice) {
      unawaited(apply());
    }
    refreshOutput();
    notifyListeners();
  }

  // 先停止可能漏到扬声器的声音，再切回系统默认。未选择指定设备时由Windows自行路由。
  Future<void> _fallback() async {
    cancelOverlap();
    if (settings.pauseOnDisconnect) {
      onDisconnect?.call();
      await player.pause();
    }
    if (closed) return;
    onError(
      settings.pauseOnDisconnect
          ? '所选设备已断开，已暂停并切回系统默认输出'
          : '所选设备已断开，已切换到系统默认输出',
    );
    await update();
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
    cancelOverlap();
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

  // 前后两台解码器使用相同的设备、滤镜和响度策略，避免交接时出现短暂的原声或错误设备。
  Future<void> configure(Player target, {bool standby = false}) async {
    final native = target.platform as NativePlayer;
    final device =
        devices.where((item) => item.name == settings.device).firstOrNull ??
        AudioDevice.auto();
    if (standby || activeDevice != device.name) {
      await target.setAudioDevice(device);
      if (!standby) activeDevice = device.name;
    }
    if (closed) return;
    if (target.state.rate != settings.rate) await target.setRate(settings.rate);
    // media_kit保留真实内容速度，mpv在变调时用重采样改变音高，scaletempo补偿时长。
    final shifted = settings.semitones != 0;
    await native.setProperty('audio-pitch-correction', shifted ? 'no' : 'yes');
    await native.setProperty(
      'speed',
      (shifted ? settings.pitchRatio : settings.rate).toStringAsFixed(8),
    );
    await native.setProperty(
      'gapless-audio',
      settings.mode == TransitionMode.gapless ? 'yes' : 'no',
    );
    await native.setProperty('replaygain-clip', 'no');
    await native.setProperty('replaygain', settings.replay.option);
    final chain = settings.filters;
    if (standby || chain != appliedFilters) {
      await native.setProperty('af', chain);
      final effective = await native.getProperty('af');
      for (final node in ['equalizer', 'scaletempo', 'mono']) {
        if (chain.contains(node) && !effective.contains(node))
          throw StateError('解码器未启用音频滤镜：$node');
      }
      if (!standby) appliedFilters = chain;
    }
  }

  // 将连续修改串行提交到同一个解码器，尚未开始的中间状态可以跳过。
  Future<void> apply() {
    final ticket = ++version;
    applying = applying.then((_) async {
      if (closed || ticket != version) return;
      try {
        await configure(player);
        if (closed || ticket != version) return;
        await output();
        refreshOutput();
      } catch (error) {
        if (!closed) onError('音频设置未能生效：$error');
      }
    });
    return applying;
  }

  String outputInfo = '', replayInfo = '', balanceInfo = '';
  bool _balanceApplied = false;
  Timer? _diagnosticTimer;
  static const _desktop = MethodChannel('diylisten/desktop');

  // 播放器真正连接设备后才读取协商格式，不能用文件标签冒充实际输出。
  void refreshOutput() {
    if (closed) return;
    _diagnosticTimer?.cancel();
    _diagnosticTimer = Timer(const Duration(milliseconds: 300), _readOutput);
  }

  // 设备、声道和标签可能在切歌时异步返回，始终以最新的解码器与歌曲为准。
  Future<void> _readOutput() async {
    final active = player;
    final selected = song;
    final ticket = version;
    try {
      final native = active.platform as NativePlayer;
      final values = await Future.wait([
        for (final key in [
          'current-ao',
          'audio-out-params/samplerate',
          'audio-out-params/channels',
          'audio-out-params/format',
          'current-tracks/audio/replaygain-track-gain',
          'current-tracks/audio/replaygain-album-gain',
        ])
          native.getProperty(key),
      ]);
      if (closed || active != player || selected != song || version != ticket)
        return;
      final report = [
        if (values[0].isNotEmpty) values[0].toUpperCase(),
        if (values[1].isNotEmpty) '${values[1]}Hz',
        if (values[2].isNotEmpty)
          switch (values[2]) {
            'stereo' => '双声道',
            'mono' => '单声道',
            _ => values[2],
          },
        if (values[3].isNotEmpty) values[3],
      ];
      outputInfo = report.join(' · ');
      final tag = double.tryParse(
        values[settings.replay == ReplayMode.album ? 5 : 4],
      );
      replayInfo = tag == null
          ? '未读取到增益标签，缺失时保持原音量'
          : '标签增益 ${tag.toStringAsFixed(2)}dB · 启用峰值保护';
      balanceInfo = '';
      if (Platform.isWindows && (settings.balance != 0 || _balanceApplied)) {
        final value = settings.balance;
        final applied =
            await _desktop.invokeMethod<bool>('audioBalance', [value]) ?? false;
        if (closed) return;
        _balanceApplied = applied && value != 0;
        if (!applied) balanceInfo = '尚未找到可调节的双声道会话，播放后将重试';
      }
    } catch (_) {
      if (closed || active != player) return;
      if (settings.balance != 0) balanceInfo = '当前输出环境不支持声道平衡';
    }
    if (!closed) notifyListeners();
  }

  // 第二台播放器仅在临近曲尾时创建，预载失败不影响主曲目。
  final overlap = Crossfade();
  // 交换解码器的所有权，旧实例只负责输出尾音，不能再触发新曲目的播放事件。
  void adopt(Player incoming, int durationMs) {
    final previous = player;
    final oldGain = gain;
    deviceStream.cancel();
    player = incoming;
    deviceStream = player.stream.audioDevices.listen(devicesChanged);
    overlap.begin(previous, oldGain, durationMs, output);
    refreshOutput();
  }

  // 取消正在进行的混音时立即恢复主曲音量，释放待播文件的占用。
  void cancelOverlap() {
    final mixing = overlap.outgoing != null;
    overlap.cancel();
    if (mixing && !closed) unawaited(output());
  }

  // libmpv的音量百分比对应三次方幅度，分贝增益须除以60后再换算。
  double get outputVolume => _level(gain, overlap.fraction);

  // 用等功率曲线控制两台播放器。mpv音量按幅度立方根换算，静音和定时衰减同时作用于两路。
  double _level(double decibels, double fraction) =>
      (baseVolume *
              math.pow(10, (decibels - settings.headroom) / 60) *
              math.pow(math.sin(fraction * math.pi / 2), 1 / 3) *
              envelope *
              sleepGain)
          .clamp(0.0, 125.0)
          .toDouble();
  // 静音时保留基础音量的上层状态，所有动态效果统一经过此出口。
  Future<void> output() async {
    if (closed) return;
    final previous = overlap.outgoing;
    await Future.wait([
      player.setVolume(outputVolume),
      if (previous != null)
        previous.setVolume(_level(overlap.previousGain, 1 - overlap.fraction)),
    ]);
  }

  // 新曲目按内容摘要查找缓存。换曲期间旧分析只允许回填自身的缓存。
  void select(Track? track) {
    song = track;
    outputInfo = '';
    replayInfo = '';
    refreshOutput();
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
    if (!settings.normalize ||
        settings.replay != ReplayMode.off ||
        track == null ||
        db == null)
      return;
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
    _diagnosticTimer?.cancel();
    overlap.cancel();
    deviceStream.cancel();
    fadeTicket++;
    super.dispose();
  }
}
