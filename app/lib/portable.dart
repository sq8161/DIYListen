// 文件名：portable.dart。功能：生成经校验的便携曲库。用途：在后台复制选中歌曲、实际绑定资源和相关数据库记录，原库保持不变。
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';
import 'library_store.dart';
import 'playback_store.dart';

typedef ExportPlan = ({
  String root,
  String parent,
  List<Track> tracks,
  ResourceIndex covers,
  ResourceIndex lyrics,
});
typedef ExportResult = ({String folder, int files, int missing});

// 拒绝在受监控目录内嵌套项目，也拒绝符号链接绕回源目录。
String projectPath(String folder) {
  final project = Directory(folder).resolveSymbolicLinksSync();
  for (final name in formats.keys) {
    final child = path.join(project, name);
    if (FileSystemEntity.typeSync(child, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw StateError('项目缺少有效目录：$name');
    }
  }
  final db = path.join(project, 'DIYListen.sqlite3');
  if (FileSystemEntity.isLinkSync(db)) throw StateError('不能打开链接数据库');
  return project;
}

// 只读取已索引的普通文件，逐级检查目录，防止扫描后资源被换成外部链接。
File checkedFile(String root, String relative) {
  if (!supported(relative) ||
      path.isAbsolute(relative) ||
      path.normalize(relative) != relative) {
    throw StateError('无效资源路径：$relative');
  }
  var current = root;
  for (final name in path.split(relative)) {
    current = path.join(current, name);
    if (FileSystemEntity.isLinkSync(current))
      throw StateError('资源不能是链接：$relative');
  }
  final file = File(current);
  if (!path.isWithin(root, file.resolveSymbolicLinksSync()))
    throw StateError('资源超出曲库目录');
  return file;
}

// 在新数据库中按稳定编号筛选记录。只在短事务中读取原库，复制大音频时不占用原库写锁。
Map<String, String> copyIndex(
  Database db,
  String source,
  Set<String> files,
  Map<int, String> selection,
) {
  db.execute('ATTACH DATABASE ? AS origin', [
    path.join(source, 'DIYListen.sqlite3'),
  ]);
  try {
    db.execute('BEGIN');
    try {
      db.execute('CREATE TEMP TABLE wanted(file TEXT PRIMARY KEY)');
      final add = db.prepare('INSERT INTO wanted VALUES(?)');
      try {
        for (final file in files) {
          add.execute([file]);
        }
      } finally {
        add.dispose();
      }
      db.execute(
        'INSERT INTO main.media SELECT m.* FROM origin.media m JOIN wanted w ON m.file=w.file WHERE m.present=1',
      );
      final digests = <String, String>{};
      final ids = <int>{};
      for (final row in db.select(
        'SELECT id,file,kind,digest FROM main.media',
      )) {
        if (row['kind'] == 'music') {
          if (selection[row['id']] != row['digest'])
            throw StateError('歌曲已变化，请刷新后重试');
          ids.add(row['id']);
        }
        digests[row['file']] = row['digest'];
      }
      if (ids.length != selection.length || digests.length != files.length)
        throw StateError('部分资源已变化，请刷新后重试');
      for (final name in [
        'playlists',
        'smart_libraries',
        'view_settings',
        'lyric_settings',
      ]) {
        db.execute('INSERT INTO main.$name SELECT * FROM origin.$name');
      }
      for (final name in [
        'preferences',
        'song_details',
        'lyric_offsets',
        'play_stats',
        'listening_hours',
        'playback_marks',
        'playback_events',
        'favorites',
        'playlist_items',
        'preferred_copies',
      ]) {
        db.execute(
          "INSERT INTO main.$name SELECT * FROM origin.$name WHERE track_id IN (SELECT id FROM main.media WHERE kind='music')",
        );
      }
      // 保留播放模式、音量和仍然可用的断点，原队列中的其他编号不能指向未来新导入的歌曲。
      // 旧断点可能指向未选歌曲，只在更新为新队列后检查外键。
      db.execute('PRAGMA defer_foreign_keys=ON');
      db.execute(
        'INSERT INTO main.playback_session SELECT * FROM origin.playback_session',
      );
      final session = PlaybackStore(db).restore();
      if (session != null) {
        final queue = session.queue..retain(ids);
        final resume =
            ids.contains(session.id) && queue.order.contains(session.id);
        if (queue.order.isEmpty)
          queue.replace(selection.keys, selection.keys.first);
        db.execute(
          'UPDATE main.playback_session SET queue=?,track_id=?,position_ms=?,heard_ms=?,counted=?',
          [
            jsonEncode(queue.toJson()),
            resume ? session.id : queue.order.first,
            resume ? session.round.positionMs : 0,
            resume ? session.round.heardMs : 0,
            resume && session.round.counted ? 1 : 0,
          ],
        );
      }
      db.execute('COMMIT');
      return digests;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  } finally {
    db.execute('DETACH DATABASE origin');
  }
}

// 唯一暂存目录与成品在同一卷，写入完成才改名。异常只清理本次创建的副本。
Future<ExportResult> exportProject(ExportPlan plan) async {
  if (plan.tracks.isEmpty) throw StateError('没有可导出的歌曲');
  final source = projectPath(plan.root);
  final parent = Directory(plan.parent).resolveSymbolicLinksSync();
  if (path.equals(source, parent) || path.isWithin(source, parent))
    throw StateError('请选择当前项目之外的目标文件夹');
  final files = <String>{};
  int missing = 0;
  for (final song in plan.tracks) {
    files.add(song.file);
    for (final binding in [song.cover(plan.covers), song.lyric(plan.lyrics)]) {
      if (binding.file != null) {
        files.add(binding.file!);
      } else if (binding.reason == '手动文件缺失') {
        missing++;
      }
    }
  }
  final stage = Directory(parent).createTempSync('.diylisten-');
  final output = path.join(
    parent,
    'DIYListen-${path.basename(stage.path).split("-").last}',
  );
  try {
    for (final folder in formats.keys) {
      Directory(path.join(stage.path, folder)).createSync();
    }
    final target = LibraryStore(stage.path);
    late final Map<String, String> digests;
    try {
      digests = copyIndex(target.db, source, files, {
        for (final song in plan.tracks) song.id: song.digest,
      });
      if (target.db.select('PRAGMA integrity_check').single.values.first !=
              'ok' ||
          target.db.select('PRAGMA foreign_key_check').isNotEmpty) {
        throw StateError('导出数据库校验失败');
      }
    } finally {
      target.close();
    }
    for (final entry in digests.entries) {
      final sourceFile = checkedFile(source, entry.key);
      final destination = File(path.join(stage.path, entry.key));
      await destination.parent.create(recursive: true);
      await sourceFile.copy(destination.path);
      if ((await sha256.bind(destination.openRead()).first).toString() !=
          entry.value) {
        throw StateError('复制校验失败，请刷新后重试：${entry.key}');
      }
    }
    if (FileSystemEntity.typeSync(output, followLinks: false) !=
        FileSystemEntityType.notFound)
      throw StateError('目标已存在，请重试');
    await stage.rename(output);
    return (folder: output, files: files.length, missing: missing);
  } catch (_) {
    if (stage.existsSync()) await stage.delete(recursive: true);
    rethrow;
  }
}
