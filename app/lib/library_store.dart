// 文件名：library_store.dart。功能：管理项目SQLite索引、用户修正和智能库。用途：让重启和实时更新共享持久化结果。
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'project_storage.dart';
export 'project_storage.dart' show windowsSqlite, supported;
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';
import 'collections.dart';
import 'playback_store.dart';
import 'playback_journal.dart';
import 'lyric_settings.dart';
import 'table_settings.dart';
import 'smart_library.dart';

class LibraryStore {
  final Database db;
  // 每个工作隔离区独立打开连接，不跨线程传递原生指针。
  LibraryStore._(this.db);
  // 初始化数据表和用户配置。事务失败时原JSON保留，可在修复后重新打开。
  factory LibraryStore(String root) {
    final db = openDatabaseFile(path.join(root, 'DIYListen.sqlite3'));
    final store = LibraryStore._(db);
    try {
      final version = db.userVersion;
      if (version > 6) throw StateError('当前媒体库需要更高版本的DIYListen');
      if (version == 0) store.createSchema(root);
      if (db.userVersion == 1) PlaybackStore.migrate(db);
      if (db.userVersion == 2) LyricStore.migrate(db);
      if (db.userVersion == 3) migrateManagement(db);
      if (db.userVersion == 4) migrateCollections(db);
      if (db.userVersion == 5) migrateJournal(db);
      adaptProjectPaths(db);
      return store;
    } catch (_) {
      db.dispose();
      rethrow;
    }
  }
  // 仅首次建库导入旧配置。待匹配的记录保留在迁移表中，未连接的文件恢复后仍可使用。
  void createSchema(String root) {
    final legacy = File(path.join(root, 'DIYListen.settings.json'));
    final previous = legacy.existsSync()
        ? jsonDecode(legacy.readAsStringSync()) as Map<String, dynamic>
        : <String, dynamic>{};
    db.execute('BEGIN IMMEDIATE');
    try {
      if (db.userVersion == 0) {
        db.execute('''
       CREATE TABLE media(
         id INTEGER PRIMARY KEY AUTOINCREMENT, file TEXT NOT NULL UNIQUE,
         kind TEXT NOT NULL, bytes INTEGER NOT NULL, modified INTEGER NOT NULL,
         digest TEXT NOT NULL, present INTEGER NOT NULL DEFAULT 1,
         title TEXT, artist TEXT, album TEXT, warning TEXT
       );
       CREATE INDEX media_digest ON media(kind,digest);
       CREATE INDEX media_active ON media(present,kind);
       CREATE TABLE preferences(
         track_id INTEGER PRIMARY KEY REFERENCES media(id),
         title TEXT,artist TEXT,album TEXT,cover TEXT,lyric TEXT,
         rating INTEGER DEFAULT 0 CHECK(rating BETWEEN 0 AND 5)
       );
       CREATE TABLE legacy(file TEXT PRIMARY KEY, settings TEXT NOT NULL);
       CREATE TABLE smart_libraries(
         id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL UNIQUE COLLATE NOCASE,
         folder TEXT NOT NULL,match_all INTEGER NOT NULL,criteria TEXT NOT NULL
       );
       PRAGMA user_version=1;
       ''');
        for (final entry in previous.entries) {
          db.execute('INSERT INTO legacy VALUES (?,?)', [
            path.normalize(entry.key),
            jsonEncode(entry.value),
          ]);
        }
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  // 导入时比较旧标签和原始值，未修改的字段继续跟随音频文件变化。
  void importPreferences() {
    final rows = db.select(
      'SELECT m.*,l.settings FROM legacy l JOIN media m ON l.file=m.file WHERE m.kind=?',
      ['music'],
    );
    for (final row in rows) {
      final saved = jsonDecode(row['settings']) as Map<String, dynamic>;
      db.execute(
        'INSERT OR IGNORE INTO preferences(track_id,title,artist,album,cover,lyric,rating) VALUES(?,?,?,?,?,?,?)',
        [
          row['id'],
          for (final field in ['title', 'artist', 'album'])
            saved[field] == row[field] ? null : saved[field],
          for (final kind in ['cover', 'lyric'])
            if (saved[kind] == null || saved[kind] == '')
              saved[kind]
            else
              projectKey(saved[kind], kind),
          saved['rating'] ?? 0,
        ],
      );
      db.execute('DELETE FROM legacy WHERE file=?', [row['file']]);
    }
  }

  // 单条写入仅更新星级，避免误覆盖另外编辑的属性。
  void rate(int id, int rating) {
    db.execute(
      'INSERT INTO preferences(track_id,rating) VALUES(?,?) ON CONFLICT(track_id) DO UPDATE SET rating=excluded.rating',
      [id, rating],
    );
  }

  // 只存与原始标签不同的字段，取消手动绑定时清空对应列。
  void edit(
    int id,
    String title,
    String artist,
    String album,
    String? cover,
    String? lyric,
  ) {
    db.execute(
      '''INSERT INTO preferences(track_id,title,artist,album,cover,lyric)
      SELECT id,nullif(?,title),nullif(?,artist),nullif(?,album),?,? FROM media WHERE id=? AND present=1
      ON CONFLICT(track_id) DO UPDATE SET title=excluded.title,artist=excluded.artist,album=excluded.album,
      cover=excluded.cover,lyric=excluded.lyric''',
      [title, artist, album, cover, lyric, id],
    );
    if (db.updatedRows == 0) throw StateError('曲目已移出媒体库');
  }

  // 批量编辑在单个事务内提交，未选字段及各自的手动绑定保持原样。
  void editMany(
    List<Track> originals,
    Map<String, String> patch, {
    String? cover,
    String? lyric,
    bool bind = false,
    bool written = false,
  }) {
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final old in originals) {
        final song = track(old.id);
        if (song.file != old.file || (!written && song.digest != old.digest))
          throw StateError('曲目已变化，请重新打开属性');
        // 已写入文件的字段交还文件管理，后续外部标签变化能立即跟随。
        String merged(String key) => patch[key] ?? song.value(key);
        edit(
          song.id,
          merged('title'),
          merged('artist'),
          merged('album'),
          bind ? cover : song.manualCover,
          bind ? lyric : song.manualLyric,
        );
        if (written) {
          for (final key in ['title', 'artist', 'album']) {
            if (patch.containsKey(key))
              db.execute('UPDATE preferences SET $key=NULL WHERE track_id=?', [
                song.id,
              ]);
          }
        }
        final edits = {...song.extra};
        for (final item in patch.entries) {
          if (['title', 'artist', 'album'].contains(item.key)) continue;
          if (written || item.value == (song.raw[item.key] ?? '')) {
            edits.remove(item.key);
          } else {
            edits[item.key] = item.value;
          }
        }
        db.execute('UPDATE song_details SET edits=? WHERE track_id=?', [
          jsonEncode(edits),
          song.id,
        ]);
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  // 读取含有用户修正的曲目，扫描任务只触碰原始标签。
  Track songFrom(Row row) =>
      Track(row['file'], row['name'], row['singer'], row['record'])
        ..id = row['id']
        ..digest = row['digest']
        ..bytes = row['bytes']
        ..overrides = {
          for (final key in ['title', 'artist', 'album'])
            if (row[key] != null) key,
          ...(jsonDecode(row['edits'] ?? '{}') as Map).keys.cast<String>(),
        }
        ..raw = Map<String, String>.from(jsonDecode(row['raw'] ?? '{}'))
        ..extra = Map<String, String>.from(jsonDecode(row['edits'] ?? '{}'))
        ..tagsEdited = row['edited'] == 1
        ..rating = row['stars']
        ..manualCover = row['cover']
        ..manualLyric = row['lyric'];
  static const songQuery =
      '''SELECT m.id,m.file,m.digest,m.bytes,d.raw,d.edits,p.title,p.artist,p.album,coalesce(p.title,m.title) AS name,
    coalesce(p.artist,m.artist) AS singer,coalesce(p.album,m.album) AS record,
    (p.title IS NOT NULL OR p.artist IS NOT NULL) AS edited,
    p.cover,p.lyric,coalesce(p.rating,0) AS stars FROM media m LEFT JOIN preferences p
    ON p.track_id=m.id LEFT JOIN song_details d ON d.track_id=m.id WHERE m.kind='music' AND m.present=1''';
  // 保存属性后只查改动的歌曲，避免触发音频重读。
  Track track(int id) =>
      songFrom(db.select('$songQuery AND m.id=?', [id]).single);
  // 根据索引构建展示快照，资源目录无需重复遍历。
  Catalog snapshot() {
    final covers = <String>{}, lyrics = <String>{}, warnings = <String>[];
    for (final row in db.select(
      'SELECT file,kind,warning FROM media WHERE present=1',
    )) {
      if (row['kind'] == 'cover') covers.add(row['file']);
      if (row['kind'] == 'lyric') lyrics.add(row['file']);
      if (row['warning'] != null) warnings.add(row['warning']);
    }
    return Catalog(
      db.select('$songQuery ORDER BY m.file').map(songFrom).toList(),
      ResourceIndex(covers),
      ResourceIndex(lyrics),
      warnings,
    );
  }

  // 恢复自定义库规则，结果根据实时曲库动态计算。
  List<SmartLibrary> libraries() {
    final result = <SmartLibrary>[];
    for (final row in db.select('SELECT * FROM smart_libraries ORDER BY id')) {
      final rules = jsonDecode(row['criteria']) as List;
      result.add(
        SmartLibrary(
          row['name'],
          [for (final rule in rules) Criterion.fromMap(rule)],
          id: row['id'],
          folder: row['folder'],
          matchAll: row['match_all'] == 1,
        ),
      );
    }
    return result;
  }

  // 校验名称、条件和来源后保存规则；重命名不改变智能库ID。
  int saveLibrary(SmartLibrary library) {
    final name = library.name.trim();
    if (name.isEmpty || library.criteria.isEmpty)
      throw ArgumentError('请填写库名和条件');
    for (final rule in library.criteria) {
      if (!rule.valid) throw ArgumentError('请检查筛选条件');
    }
    if (library.folder.isNotEmpty && !path.isWithin('music', library.folder))
      throw ArgumentError('来源必须在music目录内');
    final values = [
      name,
      library.folder,
      library.matchAll ? 1 : 0,
      jsonEncode(library.criteria),
    ];
    if (library.id == null) {
      db.execute(
        'INSERT INTO smart_libraries(name,folder,match_all,criteria) VALUES(?,?,?,?)',
        values,
      );
      return db.lastInsertRowId;
    }
    db.execute(
      'UPDATE smart_libraries SET name=?,folder=?,match_all=?,criteria=? WHERE id=?',
      [...values, library.id],
    );
    return library.id!;
  }

  // 仅移除一条已确认的库规则，不删除媒体文件或其编辑信息。
  void removeLibrary(int id) =>
      db.execute('DELETE FROM smart_libraries WHERE id=?', [id]);
  // 已完成读写的隔离区立即释放SQLite文件句柄。
  void close() => db.dispose();
}

// 空目标集合表示核对全部文件，普通监听事件只核对相应路径。
typedef ScanRequest = ({String root, Set<String> targets});

class ScanResult {
  final Catalog catalog;
  final int checked, tagReads, added, removed, renamed;
  final Set<String> changed;
  final folders = <String>{};
  // 计数来自实际执行的读取和事务，供状态提示与回归测试核实增量效果。
  ScanResult(
    this.catalog,
    this.checked,
    this.tagReads,
    this.added,
    this.removed,
    this.renamed,
    this.changed,
  ) {
    // 在扫描隔离区生成父目录集合，避免大曲库在界面线程重复拆分路径。
    for (final source in [
      catalog.tracks.map((song) => song.file),
      catalog.lyrics.files,
      catalog.covers.files,
    ]) {
      for (final file in source) {
        var folder = path.dirname(file);
        while (folder != '.' && folders.add(folder)) {
          folder = path.dirname(folder);
        }
      }
    }
  }
}

// 核对三个目录是否可用，暂时离线不应被解释成删除所有歌曲。
Set<String> enumerate(ScanRequest request) {
  final result = <String>{};
  for (final folder in formats.keys) {
    final directory = Directory(path.join(request.root, folder));
    if (!directory.existsSync() || FileSystemEntity.isLinkSync(directory.path))
      throw FileSystemException('项目目录不可用', directory.path);
    if (request.targets.isNotEmpty) continue;
    for (final entry in directory.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is! File) continue;
      final relative = path.relative(entry.path, from: request.root);
      if (supported(relative)) result.add(relative);
    }
  }
  for (final relative in request.targets) {
    if (!supported(relative)) continue;
    final file = localResource(request.root, relative);
    if (file != null && file.existsSync()) result.add(relative);
  }
  return result;
}

// 首次启动、手动刷新和显式写回始终需要完整快照，包括空曲库。
Future<ScanResult> scanIndex(ScanRequest request) async =>
    (await _scan(request, forceSnapshot: true))!;

// 监控核对仅在内容变化时返回快照，避免空通知重建资源索引并重置歌词。
Future<ScanResult?> scanChanges(ScanRequest request) =>
    _scan(request, forceSnapshot: false);

// 小批通知通过唯一文件索引查找，分块保证不超过旧版SQLite的绑定参数上限。
Iterable<Row> _previousRows(Database db, Set<String> targets) sync* {
  const query =
      'SELECT m.*,d.track_id AS details_id FROM media m LEFT JOIN song_details d ON m.id=d.track_id';
  if (targets.isEmpty) {
    yield* db.select(query);
    return;
  }
  final names = targets.toList();
  for (int start = 0; start < names.length; start += 500) {
    final batch = names.sublist(start, (start + 500).clamp(0, names.length));
    final slots = List.filled(batch.length, '?').join(',');
    yield* db.select('$query WHERE m.file IN ($slots)', batch);
  }
}

// 在后台完成文件读取，只有最终短事务会持有写锁。以完整内容摘要确认唯一改名，避免同名误继承。
Future<ScanResult?> _scan(
  ScanRequest request, {
  required bool forceSnapshot,
}) async {
  final store = LibraryStore(request.root);
  final db = store.db;
  try {
    final files = enumerate(request);
    final previous = {
      for (final row in _previousRows(db, request.targets))
        row['file'] as String: row,
    };
    final missing = <String>{
      for (final file in previous.keys)
        if (previous[file]!['present'] == 1 &&
            (request.targets.isEmpty || request.targets.contains(file)) &&
            !files.contains(file))
          file,
    };
    final changed = <String>{...missing};
    final details = <String, String>{};
    final writes = <String, List<Object?>>{};
    final incoming = <String, int>{};
    int reads = 0, added = 0, renamed = 0;
    for (final relative in files) {
      final old = previous[relative];
      final file = File(path.join(request.root, relative));
      final stat = file.statSync();
      if (stat.type != FileSystemEntityType.file)
        throw FileSystemException('文件正在移动', file.path);
      final needsDetails =
          old != null && old['kind'] == 'music' && old['details_id'] == null;
      final stamp = stat.modified.microsecondsSinceEpoch;
      if (!needsDetails &&
          request.targets.isEmpty &&
          old != null &&
          old['present'] == 1 &&
          old['bytes'] == stat.size &&
          old['modified'] == stamp &&
          old['warning'] == null)
        continue;
      final kind = path.split(relative).first;
      final digest = (await sha256.bind(file.openRead()).first).toString();
      final warnings = <String>[];
      Track? song;
      if (kind == 'music' &&
          (needsDetails ||
              old == null ||
              old['digest'] != digest ||
              old['warning'] != null)) {
        reads++;
        song = readTrack(request.root, relative, warnings);
        details[relative] = jsonEncode(song.raw);
      }
      final after = file.statSync();
      if (after.size != stat.size || after.modified != stat.modified)
        throw FileSystemException('文件仍在写入', file.path);
      if (!needsDetails &&
          old != null &&
          old['present'] == 1 &&
          old['modified'] == stamp &&
          old['digest'] == digest &&
          old['warning'] == null)
        continue;
      if (old == null) incoming[digest] = (incoming[digest] ?? 0) + 1;
      changed.add(relative);
      writes[relative] = [
        kind,
        stat.size,
        stamp,
        digest,
        song?.title ?? old?['title'],
        song?.artist ?? old?['artist'],
        song?.album ?? old?['album'],
        warnings.firstOrNull,
      ];
    }
    if (!forceSnapshot && changed.isEmpty) return null;
    // 同批移动先从旧快照识别。增量查询不含其他离线记录，新增文件才按类型和摘要补查。
    final candidates = <(String, String), Set<String>>{};
    for (final old in previous.values) {
      if (old['present'] == 0 || missing.contains(old['file'])) {
        final key = (old['kind'] as String, old['digest'] as String);
        (candidates[key] ??= {}).add(old['file']);
      }
    }
    if (request.targets.isNotEmpty) {
      for (final entry in writes.entries) {
        if (previous.containsKey(entry.key)) continue;
        final kind = entry.value.first as String,
            digest = entry.value[3] as String;
        if (incoming[digest] != 1) continue;
        final matches = candidates[(kind, digest)] ??= {};
        for (final row in db.select(
          'SELECT file FROM media WHERE kind=? AND digest=? AND present=0 LIMIT 2',
          [kind, digest],
        )) {
          matches.add(row['file']);
        }
      }
    }
    if (changed.isNotEmpty) {
      db.execute('BEGIN IMMEDIATE');
      try {
        for (final entry in writes.entries) {
          final relative = entry.key, values = entry.value;
          final digest = values[3] as String;
          final matches =
              candidates[(values.first, digest)] ?? const <String>{};
          final old = previous[relative];
          final from = matches.length == 1 ? matches.first : null;
          if (old == null &&
              from != null &&
              incoming[digest] == 1 &&
              !files.contains(from)) {
            missing.remove(from);
            db.execute('UPDATE media SET file=? WHERE file=?', [
              relative,
              from,
            ]);
            // 手动绑定跟随唯一确认的资源移动，避免同名候选替代手动选择。
            if (values.first == 'lyric' || values.first == 'cover') {
              final column = values.first == 'lyric' ? 'lyric' : 'cover';
              db.execute('UPDATE preferences SET $column=? WHERE $column=?', [
                relative,
                from,
              ]);
            }
            renamed++;
          } else if (old == null || old['present'] == 0) {
            added++;
          }
          db.execute(
            '''INSERT INTO media(file,kind,bytes,modified,digest,title,artist,album,warning)
           VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(file) DO UPDATE SET present=1,bytes=excluded.bytes,
           modified=excluded.modified,digest=excluded.digest,title=excluded.title,artist=excluded.artist,
           album=excluded.album,warning=excluded.warning''',
            [relative, ...values],
          );
          if (details.containsKey(relative)) {
            db.execute(
              '''INSERT INTO song_details(track_id,raw) SELECT id,? FROM media WHERE file=?
              ON CONFLICT(track_id) DO UPDATE SET raw=excluded.raw''',
              [details[relative], relative],
            );
          }
        }
        for (final file in missing) {
          db.execute('UPDATE media SET present=0 WHERE file=?', [file]);
        }
        store.importPreferences();
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    return ScanResult(
      store.snapshot(),
      files.length,
      reads,
      added,
      missing.length,
      renamed,
      changed,
    );
  } finally {
    store.close();
  }
}
