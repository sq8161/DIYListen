// 文件名：project_storage.dart。功能：统一曲库定位、SQLite连接和平台路径转换。用途：使扫描、备份和迁移共享同一套存储约定。
import 'dart:ffi';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';

// 从启动参数、可执行文件或开发目录向上定位同一个音乐项目，不递归搜索其他磁盘。
String findRoot(List<String> args) {
  if (args.isNotEmpty) return path.absolute(args.first);
  if (Platform.isAndroid || Platform.isIOS) {
    throw StateError('请先选择可访问的曲库目录');
  }
  for (final origin in [
    File(Platform.resolvedExecutable).parent,
    Directory.current,
  ]) {
    var folder = origin;
    for (int level = 0; level < 10; level++) {
      if (Directory(path.join(folder.path, 'music')).existsSync() &&
          Directory(path.join(folder.path, 'cover')).existsSync() &&
          Directory(path.join(folder.path, 'lyric')).existsSync())
        return folder.path;
      if (folder.parent.path == folder.path) break;
      folder = folder.parent;
    }
  }
  return Directory.current.path;
}

// Windows固定加载系统库，避免把曲库中的同名文件当作运行组件。
DynamicLibrary windowsSqlite() => DynamicLibrary.open(
  path.join(Platform.environment['SystemRoot']!, 'System32', 'winsqlite3.dll'),
);

// 每个隔离区都通过此处打开数据库，快照校验只读，移动平台由宿主配置SQLite运行库。
Database openDatabaseFile(String filename, {bool readOnly = false}) {
  if (Platform.isWindows)
    open.overrideFor(OperatingSystem.windows, windowsSqlite);
  if (FileSystemEntity.isLinkSync(filename)) throw StateError('数据库不能是链接');
  final db = sqlite3.open(
    filename,
    mode: readOnly ? OpenMode.readOnly : OpenMode.readWriteCreate,
  );
  try {
    db.execute('PRAGMA busy_timeout=5000');
    db.execute('PRAGMA foreign_keys=ON');
    return db;
  } catch (_) {
    db.dispose();
    rethrow;
  }
}

final _separators = RegExp(r'[\\/]');

// 目录通知可能包含非媒体项目，快速排除后再做文件系统检查。
bool supported(String relative) {
  return _validParts(relative.split(_separators), false);
}

// 目录规则和文件条目共享边界检查，文件还必须符合对应资源目录的扩展名。
bool _validParts(List<String> parts, bool folder) {
  if (parts.any(
    (part) =>
        part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.contains(':') ||
        part.contains('\x00'),
  ))
    return false;
  if (folder) return parts.first == 'music';
  return parts.length > 1 &&
      (formats[parts.first]?.contains(
            path.extension(parts.last).toLowerCase(),
          ) ??
          false);
}

// 两端仅交换三目录下的相对路径。先验证每一段，再转换分隔符，不能把越界路径折叠成合法文件。
String projectKey(
  String relative,
  String kind, {
  bool folder = false,
  String? separator,
}) {
  final parts = relative.split(_separators);
  if (parts.first != kind || !_validParts(parts, folder)) {
    throw StateError('无效的曲库相对路径：$relative');
  }
  return parts.join(separator ?? path.separator);
}

// 在主机接管外来曲库时就地转换路径。常规打开仅按文件唯一索引探测前缀，不遍历全表。
void adaptProjectPaths(Database db, {bool restoring = false}) {
  // 早期索引可以只有媒体编号。这类表不含可转换的路径，仍须保留统计和歌词配置。
  if (!restoring &&
      !db
          .select('PRAGMA table_info(media)')
          .any((column) => column['name'] == 'file')) {
    return;
  }
  final other = path.separator == '/' ? '\\' : '/';
  if (!restoring &&
      !formats.keys.any(
        (name) => db.select('SELECT 1 FROM media WHERE file GLOB ? LIMIT 1', [
          '$name$other*',
        ]).isNotEmpty,
      )) {
    return;
  }
  // 还原时调用方已开启事务。保存点使路径冲突时整批回滚，保留原来的编号和关联。
  db.execute('SAVEPOINT adapt_paths');
  try {
    for (final row in db.select('SELECT id,file,kind FROM media')) {
      final file = projectKey(row['file'], row['kind']);
      if (file != row['file'])
        db.execute('UPDATE media SET file=? WHERE id=?', [file, row['id']]);
    }
    for (final row in db.select(
      'SELECT track_id,cover,lyric FROM preferences',
    )) {
      for (final kind in ['cover', 'lyric']) {
        final file = row[kind] as String?;
        if (file == null || file.isEmpty) continue;
        final converted = projectKey(file, kind);
        if (converted != file)
          db.execute('UPDATE preferences SET $kind=? WHERE track_id=?', [
            converted,
            row['track_id'],
          ]);
      }
    }
    for (final row in db.select(
      "SELECT id,folder FROM smart_libraries WHERE folder<>''",
    )) {
      final directory = projectKey(row['folder'], 'music', folder: true);
      if (directory != row['folder'])
        db.execute('UPDATE smart_libraries SET folder=? WHERE id=?', [
          directory,
          row['id'],
        ]);
    }
    for (final row in db.select('SELECT file FROM legacy')) {
      final file = projectKey(row['file'], 'music');
      if (file != row['file'])
        db.execute('UPDATE legacy SET file=? WHERE file=?', [
          file,
          row['file'],
        ]);
    }
    db.execute('RELEASE adapt_paths');
  } catch (_) {
    db.execute('ROLLBACK TO adapt_paths');
    db.execute('RELEASE adapt_paths');
    rethrow;
  }
}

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

// 解析扫描目标时逐级拒绝链接，移出目录或链接替换按资源离线处理。
File? localResource(String root, String relative) {
  if (!supported(relative)) return null;
  var current = root;
  for (final part in relative.split(_separators)) {
    current = path.join(current, part);
    if (FileSystemEntity.isLinkSync(current)) return null;
  }
  return File(current);
}

// 导出和写回前再次验证实际指向，拒绝扫描后被替换的文件。
File checkedFile(String root, String relative) {
  final file = localResource(root, relative);
  if (file == null ||
      path.normalize(relative) != relative ||
      !path.isWithin(root, file.resolveSymbolicLinksSync())) {
    throw StateError('资源无效或超出曲库目录：$relative');
  }
  return file;
}

// 已索引资源不在界面线程重复访问磁盘，播放与预览统一使用同一相对路径约定。
String resourcePath(String root, String relative) {
  if (!supported(relative)) throw StateError('无效资源路径：$relative');
  return path.join(root, relative.replaceAll(_separators, path.separator));
}
