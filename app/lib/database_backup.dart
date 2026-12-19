// 文件名：database_backup.dart。功能：创建并校验项目数据库快照。用途：在不更改媒体文件的前提下恢复索引、统计、绑定和偏好。
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'library_store.dart';

class DatabaseBackups {
  final String root;
  final Database db;
  // 仅使用当前库的连接。扫描器在恢复期间暂停，避免旧索引覆盖刚恢复的记录。
  DatabaseBackups(this.root, this.db);

  // 主表先写、从表后写，删除时顺序相反。保留自增序列以免复用已移除的歌曲编号。
  static const legacyTables = [
    'media',
    'preferences',
    'legacy',
    'smart_libraries',
    'play_stats',
    'playback_session',
    'lyric_settings',
    'lyric_offsets',
    'song_details',
    'view_settings',
    'sqlite_sequence',
  ];

  static const collectionTables = [
    ...legacyTables,
    'playlists',
    'playlist_items',
    'favorites',
    'preferred_copies',
    'listening_hours',
  ];
  static const tables = [
    ...collectionTables,
    'playback_marks',
    'playback_events',
  ];

  // 限制读写范围，避免通过项目内的链接把数据库备份到其他位置。
  Directory get directory {
    final parent = path.join(root, '.diylisten-backups');
    final folder = path.join(parent, 'database');
    if (FileSystemEntity.isLinkSync(parent) ||
        FileSystemEntity.isLinkSync(folder)) {
      throw StateError('备份目录不能是链接');
    }
    return Directory(folder);
  }

  // 只列出已经完成校验和改名的快照，文件名使用本地时间，最新的排在最前。
  List<File> list() {
    final folder = directory;
    if (!folder.existsSync()) return [];
    return folder
        .listSync(followLinks: false)
        .whereType<File>()
        .where((file) => file.path.endsWith('.sqlite3'))
        .toList()
      ..sort((first, second) => second.path.compareTo(first.path));
  }

  // SQLite负责生成一致快照，避免直接复制仍有事务的数据库主文件。
  File create({bool automatic = false, bool daily = false}) {
    final folder = directory..createSync(recursive: true);
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceFirst('T', '_');
    final target = path.join(
      folder.path,
      '${stamp}_${daily
          ? '启动'
          : automatic
          ? '恢复前'
          : '手动'}.sqlite3',
    );
    final partial = File('$target.part');
    partial.createSync(exclusive: true);
    try {
      db.execute('VACUUM INTO ?', [partial.path]);
      final snapshot = sqlite3.open(partial.path, mode: OpenMode.readOnly);
      try {
        if (snapshot.userVersion != db.userVersion ||
            snapshot.select('PRAGMA integrity_check').single.values.first !=
                'ok') {
          throw StateError('快照校验失败');
        }
      } finally {
        snapshot.dispose();
      }
      if (FileSystemEntity.typeSync(target, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('备份文件已存在');
      }
      return partial.renameSync(target);
    } finally {
      if (partial.existsSync()) partial.deleteSync();
    }
  }

  // 对照当前项目结构和相对路径，先拒绝损坏、跨版本或包含异常对象的备份。
  List<String> validate() {
    final version = db
        .select('PRAGMA snapshot.user_version')
        .single
        .values
        .first;
    if (version != 4 && version != 5 && version != db.userVersion) {
      throw StateError('备份与当前数据库版本不一致');
    }
    final expected = switch (version) {
      4 => legacyTables,
      5 => collectionTables,
      _ => tables,
    };
    final rows = db.select(
      "SELECT name, type, sql FROM snapshot.sqlite_master WHERE name NOT LIKE 'sqlite_%' AND type != 'index'",
    );
    final schema = {
      for (final row in db.select(
        "SELECT name,sql FROM main.sqlite_master WHERE type='table'",
      ))
        row['name']: row['sql'],
    };
    if (rows.length != expected.length - 1 ||
        rows.any(
          (row) =>
              row['type'] != 'table' ||
              !expected.contains(row['name']) ||
              row['sql'] != schema[row['name']],
        )) {
      throw StateError('备份表结构不匹配');
    }
    if (db.select('PRAGMA snapshot.integrity_check').single.values.first !=
            'ok' ||
        db.select('PRAGMA snapshot.foreign_key_check').isNotEmpty) {
      throw StateError('备份数据不完整');
    }
    for (final row in db.select('SELECT file,kind FROM snapshot.media')) {
      final relative = row['file'] as String;
      if (!supported(relative) || path.split(relative).first != row['kind']) {
        throw StateError('备份含有异常媒体路径');
      }
    }
    for (final row in db.select(
      'SELECT cover,lyric FROM snapshot.preferences',
    )) {
      for (final kind in ['cover', 'lyric']) {
        final file = row[kind] as String?;
        if (file != null &&
            file.isNotEmpty &&
            (!supported(file) || path.split(file).first != kind)) {
          throw StateError('备份含有异常绑定路径');
        }
      }
    }
    return expected;
  }

  // 保留打开的数据库连接，通过单一事务替换记录。校验或插入失败时旧数据仍然可用。
  File restore(File file) {
    if (!list().any((entry) => entry.path == file.path))
      throw StateError('未找到所选备份');
    final safety = create(automatic: true);
    db.execute('ATTACH DATABASE ? AS snapshot', [file.path]);
    try {
      db.execute('BEGIN IMMEDIATE');
      try {
        final available = validate();
        for (final table in tables.reversed) {
          db.execute('DELETE FROM main.$table');
        }
        // 旧版快照没有歌单和分时统计，恢复时保持新增表为空，不能混用两个项目的编号。
        for (final table in available) {
          // 插入自增主键会自动重建序列，最后再用快照中的高水位覆盖。
          if (table == 'sqlite_sequence')
            db.execute('DELETE FROM main.sqlite_sequence');
          db.execute('INSERT INTO main.$table SELECT * FROM snapshot.$table');
        }
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    } finally {
      db.execute('DETACH DATABASE snapshot');
    }
    return safety;
  }
}

// 后台保留每日首份启动快照。最多新增七份，不自动删除任何已有文件。
String? protectStartup(String root) {
  if (!File(path.join(root, 'DIYListen.sqlite3')).existsSync()) return null;
  try {
    final store = LibraryStore(root);
    try {
      final backups = DatabaseBackups(root, store.db);
      final date = DateTime.now().toIso8601String().split('T').first;
      final snapshots = backups
          .list()
          .where((file) => file.path.endsWith('_启动.sqlite3'))
          .toList();
      if (snapshots.length >= 7 ||
          snapshots.any((file) => path.basename(file.path).startsWith(date)))
        return null;
      if (store.db.select('SELECT 1 FROM media LIMIT 1').isEmpty) return null;
      if (store.db.select('PRAGMA quick_check').single.values.first != 'ok')
        return '数据库检查异常，请使用已验证的备份。';
      backups.create(daily: true);
      return null;
    } finally {
      store.close();
    }
  } catch (error) {
    return '启动快照未完成：$error';
  }
}
