// 文件名：playback_backend.dart。功能：隔离播放器创建、原生参数和Windows通道。用途：主播放、衔接和歌词试听共用同一个可替换的后端。
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as path;

// 桌面扩展集中声明，移动宿主无需注册托盘、悬浮歌词和会话声道接口。
abstract final class DesktopHost {
  static const controls = MethodChannel('diylisten/desktop');
  static const lyrics = MethodChannel('diylisten/desktop_lyrics');
  // 在建立通道监听之前判断宿主能力，避免其他平台调用Windows接口。
  static bool get available => Platform.isWindows;
}

// 共享层只依赖media_kit的跨端播放对象，动态库和原生控制由当前宿主实现。
class PlaybackBackend {
  // 无状态实现可在多台播放器间共享，测试时可替换具体能力。
  const PlaybackBackend();

  // 入口在创建任何播放器之前初始化同一个音频运行环境。
  void initialize() => MediaKit.ensureInitialized();

  // 每个播放槽必须有独立解码器，防止试听或预载打断主时钟。
  Player createPlayer() => Player();

  // 媒体地址与队列标识分开，保留中文、空格和井号等文件名字符。
  Media source(String filename, {Duration? start, String? key}) => Media(
    Uri.file(filename).toString(),
    start: start,
    extras: key == null ? null : {'file': key},
  );

  // 频谱与响度分析在隔离区单独打开动态库，不传递原生指针。
  String get analysisLibrary => Platform.isWindows
      ? path.join(File(Platform.resolvedExecutable).parent.path, 'libmpv-2.dll')
      : 'libmpv.so';

  // 音效写入始终指向调用时选定的播放器，切歌后旧任务不会改动新实例。
  Future<void> write(Player player, String name, String value) =>
      (player.platform as NativePlayer).setProperty(name, value);

  // 设备诊断使用同一后端取值，避免界面需要识别原生对象类型。
  Future<String> read(Player player, String name) =>
      (player.platform as NativePlayer).getProperty(name);

  // 声道平衡依赖桌面音频会话，其他宿主可以覆盖能力判断和具体实现。
  bool get supportsBalance => DesktopHost.available;

  // 只调整本应用的左右声道，不修改系统主音量。
  Future<bool> balance(int value) async =>
      supportsBalance &&
      (await DesktopHost.controls.invokeMethod<bool>('audioBalance', [value]) ??
          false);
}
