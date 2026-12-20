// 文件名：sync_plan.dart。功能：核对两端曲库、复用已有文件并生成新索引。用途：在手机切换曲库前完成全部校验。
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:sqlite3/sqlite3.dart';
import 'library_store.dart';
import 'project_storage.dart';
import 'sync_protocol.dart';

typedef SyncRow = Map<String, dynamic>;

class SyncChange {
  final SyncRow? old;
  final SyncRow? incoming;
  final String action;
  bool selected;
  // 删除须明确选择，跳过本次更新时保留本地文件和原绑定。
  SyncChange(this.old, this.incoming, this.action) : selected = action != '删除';
  // 显示曲库相对路径，区分重名歌曲与同名封面。
  String get name => (incoming ?? old!)['file'];
  // 同样的内容只下载一份，改名及仅修改属性都不下载音频。
  SyncRow? get chosen => selected ? incoming : old;
}

class SyncPlan {
  final SyncRow manifest;
  final String? root;
  final changes = <SyncChange>[];
  final existing = <String, String>{};
  final local = <SyncRow>[];
  bool first = true;
  bool updateLists = true;
  // 每个计划绑定一份已校验的来源清单，提交前不改变当前库。
  SyncPlan(this.manifest, this.root);

  // 按稳定身份、同名同内容、唯一内容依次匹配。旧版没有跨设备编号，不能只依赖自增主键。
  void compare() {
    if (manifest['protocol'] != 1 || !validId.hasMatch(manifest['origin']))
      throw const FormatException('请升级两端到兼容版本');
    if (root != null) {
      final db = openDatabaseFile(
        path.join(projectPath(root!), 'DIYListen.sqlite3'),
        readOnly: true,
      );
      try {
        first = db
            .select(
              "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sync_state'",
            )
            .isEmpty;
        if (!first &&
            db.select('SELECT origin FROM sync_state').single['origin'] !=
                manifest['origin'])
          throw StateError('当前曲库已关联另一份电脑曲库，请连接原曲库');
        final mapping = first
            ? 'NULL'
            : '(SELECT uuid FROM sync_map WHERE local_id=m.id)';
        for (final row in db.select(
          """SELECT m.*, $mapping AS uuid,p.title AS customTitle,p.artist AS customArtist,p.album AS customAlbum,p.cover,p.lyric,d.edits FROM media m LEFT JOIN preferences p ON p.track_id=m.id LEFT JOIN song_details d ON d.track_id=m.id""",
        )) {
          final item = SyncRow.from(row);
          local.add(item);
          if (item['present'] == 1) {
            final file = localResource(root!, item['file']);
            if (file != null &&
                file.existsSync() &&
                file.lengthSync() == item['bytes'] &&
                file.lastModifiedSync().microsecondsSinceEpoch ==
                    item['modified']) {
              existing[item['digest']] = file.path;
            }
          }
        }
      } finally {
        db.dispose();
      }
    }
    final remote = <SyncRow>[];
    final names = <String>{}, keys = <String>{};
    final byHash = <String, List<SyncRow>>{}, counts = <String, int>{};
    final byUuid = <String, SyncRow>{}, byName = <String, SyncRow>{};
    for (final row in local) {
      if (row['uuid'] != null) byUuid[row['uuid']] = row;
      byName[row['file']] = row;
      byHash.putIfAbsent(row['digest'], () => []).add(row);
    }
    for (final item in manifest['files'] as List) {
      final row = SyncRow.from(item);
      final kind = row['kind'] as String;
      row['file'] = projectKey(row['file'], kind);
      for (final type in ['cover', 'lyric']) {
        if (row[type] != null && row[type] != '')
          row[type] = projectKey(row[type], type);
      }
      if (!names.add(row['file']) ||
          !validId.hasMatch(row['uuid']) ||
          !keys.add(row['uuid']) ||
          !validHash.hasMatch(row['digest']) ||
          row['bytes'] is! int ||
          row['bytes'] < 0)
        throw const FormatException('资源清单异常');
      counts[row['digest']] = (counts[row['digest']] ?? 0) + 1;
      remote.add(row);
    }
    if (!remote.any((r) => r['kind'] == 'music'))
      throw StateError('电脑曲库为空，已停止同步');
    final used = <int>{};
    for (final row in remote) {
      final same = byName[row['file']];
      final copies = byHash[row['digest']] ?? [];
      SyncRow? prior = byUuid[row['uuid']];
      // 已有明确映射的记录优先，避免同一文件的不同副本相互继承评分。
      if (prior == null &&
          same != null &&
          same['digest'] == row['digest'] &&
          !keys.contains(same['uuid']))
        prior = same;
      if (prior == null &&
          copies.length == 1 &&
          counts[row['digest']] == 1 &&
          !keys.contains(copies.single['uuid']))
        prior = copies.single;
      if (prior != null &&
          (prior['kind'] != row['kind'] || !used.add(prior['id'])))
        throw StateError('歌曲身份冲突');
      final action = prior == null || prior['present'] != 1
          ? '新增'
          : prior['digest'] != row['digest'] ||
                !existing.containsKey(row['digest'])
          ? '更新'
          : prior['file'] != row['file']
          ? '改名'
          : [
              'customTitle',
              'customArtist',
              'customAlbum',
              'cover',
              'lyric',
              'edits',
            ].any((field) => prior![field] != row[field])
          ? '属性'
          : '已匹配';
      changes.add(SyncChange(prior, row, action));
    }
    for (final row in local) {
      if (row['present'] == 1 && !used.contains(row['id'])) {
        changes.add(SyncChange(row, null, '删除'));
      }
    }
  }

  // 计算尚需下载的内容，忽略同摘要的多条路径。
  Map<String, int> downloads() {
    final result = <String, int>{};
    for (final change in changes) {
      final row = change.chosen;
      if (row != null && !existing.containsKey(row['digest']))
        result[row['digest']] = row['bytes'];
    }
    return result;
  }

  // 只接受当前设备私有缓存内的摘要文件，已有分块从剩余字节起算。
  int remaining(Directory cache) {
    int total = 0;
    for (final entry in downloads().entries) {
      final file = File(path.join(cache.path, entry.key));
      total +=
          entry.value -
          (file.existsSync() ? file.lengthSync().clamp(0, entry.value) : 0);
    }
    return total;
  }

  // 所有文件在新目录中组装，数据库快照仅复制手机本地状态，保留个人记录和离线历史。
  void stage(String target, String cache) {
    final moves = <String, String>{};
    for (final kind in ['music', 'cover', 'lyric']) {
      Directory(path.join(target, kind)).createSync();
    }
    if (root != null) {
      final source = openDatabaseFile(path.join(root!, 'DIYListen.sqlite3'));
      try {
        source.execute('VACUUM INTO ?', [
          path.join(target, 'DIYListen.sqlite3'),
        ]);
      } finally {
        source.dispose();
      }
    }
    final store = LibraryStore(target);
    final db = store.db;
    try {
      db.execute(
        'CREATE TABLE IF NOT EXISTS sync_state(origin TEXT PRIMARY KEY)',
      );
      db.execute(
        'CREATE TABLE IF NOT EXISTS sync_map(local_id INTEGER PRIMARY KEY REFERENCES media(id),uuid TEXT UNIQUE)',
      );
      db.execute('BEGIN');
      db.execute('INSERT OR IGNORE INTO sync_state VALUES(?)', [
        manifest['origin'],
      ]);
      final ids = <int, int>{};
      final seen = <String>{};
      // 先腾出旧路径，支持大小写变更和两首歌曲互换文件名。离线行的外键继续指向原个人记录。
      for (final change in changes) {
        final prior = change.old;
        if (prior == null || !change.selected) continue;
        final file = prior['file'] as String;
        db.execute("UPDATE media SET present=0,file=? WHERE id=?", [
          path.join(
            prior['kind'],
            '.offline-${prior['id']}-${prior['uuid'] ?? manifest['origin']}${path.extension(file)}',
          ),
          prior['id'],
        ]);
      }
      for (final change in changes) {
        final row = change.chosen;
        if (row == null) continue;
        final file = row['file'] as String;
        if (!seen.add(file)) throw StateError('路径冲突，请调整所选项：$file');
        final output = File(resourcePath(target, file));
        output.parent.createSync(recursive: true);
        final source =
            existing[row['digest']] ?? path.join(cache, row['digest']);
        if (File(source).lengthSync() != row['bytes'])
          throw StateError('文件已变化，请重试');
        // 每个既有文件只移动一次。两个独立路径引用相同内容时保留两份可独立修改的文件。
        final reused = change.old;
        final origin =
            reused != null &&
                reused['present'] == 1 &&
                reused['digest'] == row['digest'] &&
                root != null
            ? resourcePath(root!, reused['file'])
            : source;
        if (moves.containsKey(origin)) {
          File(origin).copySync(output.path);
        } else {
          moves[origin] = output.path;
        }
        final oldId = change.old?['id'] as int?;
        if (!change.selected) {
          if (change.incoming != null) ids[change.incoming!['id']] = oldId!;
          continue;
        }
        final values = [
          file,
          row['kind'],
          row['bytes'],
          File(origin).lastModifiedSync().microsecondsSinceEpoch,
          row['digest'],
          row['title'],
          row['artist'],
          row['album'],
          row['warning'],
        ];
        if (oldId == null) {
          db.execute(
            'INSERT INTO media(file,kind,bytes,modified,digest,title,artist,album,warning) VALUES(?,?,?,?,?,?,?,?,?)',
            values,
          );
        } else {
          db.execute(
            'UPDATE media SET file=?,kind=?,bytes=?,modified=?,digest=?,title=?,artist=?,album=?,warning=?,present=1 WHERE id=?',
            [...values, oldId],
          );
        }
        final id = oldId ?? db.lastInsertRowId;
        db.execute('INSERT OR REPLACE INTO sync_map VALUES(?,?)', [
          id,
          row['uuid'],
        ]);
        if (row['kind'] != 'music') continue;
        ids[row['id']] = id;
        db.execute('INSERT OR REPLACE INTO song_details VALUES(?,?,?)', [
          id,
          row['raw'] ?? '{}',
          row['edits'] ?? '{}',
        ]);
        db.execute(
          'INSERT OR IGNORE INTO preferences(track_id,rating) VALUES(?,?)',
          [id, oldId == null ? row['rating'] ?? 0 : 0],
        );
        db.execute(
          'UPDATE preferences SET title=?,artist=?,album=?,cover=?,lyric=? WHERE track_id=?',
          [
            row['customTitle'],
            row['customArtist'],
            row['customAlbum'],
            row['cover'],
            row['lyric'],
            id,
          ],
        );
        if (oldId == null) {
          if (row['liked_ms'] != null)
            db.execute('INSERT INTO favorites VALUES(?,?)', [
              id,
              row['liked_ms'],
            ]);
          if (row['delay_ms'] != null)
            db.execute('INSERT INTO lyric_offsets VALUES(?,?)', [
              id,
              row['delay_ms'],
            ]);
        }
      }
      if (ids.isEmpty) throw StateError('请至少同步一首歌曲');
      if (updateLists) writeLists(db, ids);
      db.execute('COMMIT');
      if (db.select('PRAGMA integrity_check').single.values.first != 'ok' ||
          db.select('PRAGMA foreign_key_check').isNotEmpty)
        throw StateError('同步副本校验失败');
      store.snapshot();
      store.libraries();
    } finally {
      store.close();
    }
    // 先持久化旧库到新库的文件位置，最后移动。应用退出时以系统保存的活动库为准恢复。
    if (root != null) {
      final journal = File(path.join(root!, '.sync-moves'));
      if (journal.existsSync()) throw StateError('请重新打开应用恢复上次同步');
      final scratch = File('${journal.path}.new');
      scratch.writeAsStringSync(
        jsonEncode({'target': target, 'moves': moves}),
        flush: true,
      );
      scratch.renameSync(journal.path);
    }
    for (final entry in moves.entries) {
      File(entry.key).renameSync(entry.value);
    }
  }

  // 仅在用户选择同步歌单时刷新电脑管理的列表，成员改用手机端的歌曲编号。
  void writeLists(Database db, Map<int, int> ids) {
    db.execute('DELETE FROM playlists');
    db.execute('DELETE FROM smart_libraries');
    for (final list in manifest['playlists']) {
      db.execute('INSERT INTO playlists VALUES(?,?)', [
        list['id'],
        list['name'],
      ]);
    }
    for (final item in manifest['playlist_items']) {
      final id = ids[item['track_id']];
      if (id != null)
        db.execute('INSERT INTO playlist_items VALUES(?,?,?)', [
          item['playlist_id'],
          id,
          item['position'],
        ]);
    }
    for (final rule in manifest['smart_libraries']) {
      final folder = rule['folder'] as String;
      db.execute('INSERT INTO smart_libraries VALUES(?,?,?,?,?)', [
        rule['id'],
        rule['name'],
        folder.isEmpty ? '' : projectKey(folder, 'music', folder: true),
        rule['match_all'],
        rule['criteria'],
      ]);
    }
  }
}

// 活动库仍有移动日志意味着切换未完成。恢复操作可重入，已提交的新库中没有此日志。
void recoverSync(String root) {
  final journal = File(path.join(root, '.sync-moves'));
  if (!journal.existsSync()) return;
  final record = jsonDecode(journal.readAsStringSync());
  final target = record['target'] as String;
  final parent = path.dirname(root);
  if (path.dirname(target) != parent ||
      target == root ||
      !path.basename(target).startsWith('library-'))
    throw StateError('同步日志路径异常');
  for (final entry in Map<String, String>.from(record['moves']).entries) {
    final before = entry.key, after = entry.value;
    final original =
        path.isWithin(root, before) &&
        supported(path.relative(before, from: root));
    final cache =
        path.dirname(before) == path.join(parent, 'lan-parts') &&
        validHash.hasMatch(path.basename(before));
    if (!(original || cache) ||
        !path.isWithin(target, after) ||
        !supported(path.relative(after, from: target)))
      throw StateError('同步日志越界');
    if (File(before).existsSync()) continue;
    File(after).renameSync(before);
  }
  journal.deleteSync();
}
