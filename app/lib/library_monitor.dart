// 文件名：library_monitor.dart。功能：合并文件事件并串行执行增量核对。用途：连接项目目录、SQLite后台扫描与窗口状态。
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'library_store.dart';

class LibraryMonitor {
  final String root;
  final Future<void> Function(ScanResult) onUpdate;
  final void Function(Object) onFailure;
  final Map<String, StreamSubscription<FileSystemEvent>> streams = {};
  final Set<String> pending = {};
  final Set<String> knownFolders = {};
  Timer? quiet, deadline, periodic;
  bool closed = false, busy = false, reconcile = false;
  // 写回期间保留文件通知，待整批提交后再统一核对。
  bool suspended = false;
  int failures = 0;
  // 三个目录共享同一队列，避免同时写索引或遗漏扫描过程中的新事件。
  LibraryMonitor(this.root, this.onUpdate, this.onFailure);
  // 先监听再扫描，定期核对离线变化和系统可能遗漏的通知。
  Future<void> start() {
    periodic = Timer.periodic(const Duration(minutes: 2), check);
    return refresh();
  }

  // 低频兜底只核对文件状态；未变化的音频不解码也不重算摘要。
  void check(Timer timer) {
    unawaited(refresh());
  }

  // 根目录被移除后保留旧索引，重新出现时恢复监控。
  void connect() {
    for (final folder in formats.keys) {
      final directory = Directory(path.join(root, folder));
      if (streams.containsKey(folder) ||
          !directory.existsSync() ||
          FileSystemEntity.isLinkSync(directory.path))
        continue;
      // 监听器结束时移除当前订阅并安排重新核对。
      void disconnected() {
        streams.remove(folder);
        if (!closed) {
          reconcile = true;
          schedule();
        }
      }

      try {
        streams[folder] = directory
            .watch(recursive: true)
            .listen(receive, onDone: disconnected, onError: onFailure);
      } catch (error) {
        onFailure(error);
      }
    }
  }

  // 目录及不完整移动事件需要核对路径集合；普通操作只登记单个文件。
  void receive(FileSystemEvent event) {
    if (closed) return;
    if (event.isDirectory ||
        (event is FileSystemMoveEvent && event.destination == null)) {
      reconcile = true;
    } else {
      for (final absolute in [
        event.path,
        if (event is FileSystemMoveEvent && event.destination != null)
          event.destination!,
      ]) {
        final relative = path.relative(absolute, from: root);
        if (supported(relative)) pending.add(relative);
        // Windows移出整个子目录后，事件可能已无法查询原路径的类型。
        // 结合上次快照的父目录核对，既覆盖目录移出，也兼容带扩展名的文件夹。
        if (knownFolders.contains(relative) ||
            (!supported(relative) && event is! FileSystemModifyEvent)) {
          reconcile = true;
        }
      }
    }
    if (reconcile || pending.isNotEmpty) schedule();
  }

  // 短时间内批量变动只提交一次，设定最迟扫描时间避免持续写入导致饥饿。
  void schedule() {
    if (closed) return;
    quiet?.cancel();
    quiet = Timer(const Duration(milliseconds: 400), flush);
    deadline ??= Timer(const Duration(seconds: 2), flush);
  }

  // 手动刷新和定期核对均使用已有的SQLite缓存。
  Future<void> refresh() {
    reconcile = true;
    return flush();
  }

  // 文件读取不占用界面线程；复制未完成或文件暂时锁定时有限重试。
  Future<void> flush() async {
    if (closed || suspended || busy || (!reconcile && pending.isEmpty)) return;
    busy = true;
    quiet?.cancel();
    deadline?.cancel();
    deadline = null;
    final targets = reconcile ? <String>{} : Set<String>.of(pending);
    reconcile = false;
    pending.clear();
    connect();
    try {
      final result = await compute(scanIndex, (root: root, targets: targets));
      knownFolders.clear();
      for (final file in [
        for (final track in result.catalog.tracks) track.file,
        ...result.catalog.lyrics.files,
        ...result.catalog.covers.files,
      ]) {
        var folder = path.dirname(file);
        while (folder != '.' && knownFolders.add(folder)) {
          folder = path.dirname(folder);
        }
      }
      if (!closed) await onUpdate(result);
      failures = 0;
    } catch (error) {
      failures++;
      if (failures <= 3) {
        reconcile = true;
      } else if (!closed) {
        onFailure(error);
      }
    } finally {
      busy = false;
      if (!closed && (pending.isNotEmpty || reconcile)) schedule();
    }
  }

  // 窗口退出后不再投递结果，等待订阅取消以释放目录句柄。
  Future<void> close() async {
    closed = true;
    quiet?.cancel();
    deadline?.cancel();
    periodic?.cancel();
    final active = streams.values.toList();
    streams.clear();
    for (final stream in active) {
      await stream.cancel();
    }
  }
}
