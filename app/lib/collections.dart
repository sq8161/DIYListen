// 文件名：collections.dart。功能：管理本地歌单、喜欢、入库顺序和重复副本。用途：通过稳定曲目编号跨扫描保存用户整理结果。
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';

enum CollectionView {
  library('全部歌曲'),
  favorites('我喜欢的音乐'),
  recent('最近播放'),
  added('最近添加'),
  playlist('歌单');

  final String title;
  // 内部标识与中文展示名分开，避免用户歌单名称和内置视图冲突。
  const CollectionView(this.title);
}

class SongList {
  final int id;
  final String name;
  final List<int> ids = [];
  // 顺序独立于正在播放的队列，列表拖动不会重排播放快照。
  SongList(this.id, this.name);
}

// 在同一个事务中升级，原有播放总数只保留在累计表，不能根据最后播放时间推算过去的每日分布。
void migrateCollections(Database db) {
  db.execute('BEGIN IMMEDIATE');
  try {
    if (db.userVersion == 4) {
      db.execute('''
        CREATE TABLE playlists(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL UNIQUE COLLATE NOCASE);
        CREATE TABLE playlist_items(playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
          track_id INTEGER NOT NULL REFERENCES media(id),position INTEGER NOT NULL,
          PRIMARY KEY(playlist_id,track_id),UNIQUE(playlist_id,position));
        CREATE TABLE favorites(track_id INTEGER PRIMARY KEY REFERENCES media(id),liked_ms INTEGER NOT NULL);
        CREATE TABLE preferred_copies(digest TEXT PRIMARY KEY,track_id INTEGER NOT NULL REFERENCES media(id));
        CREATE TABLE listening_hours(hour TEXT NOT NULL,track_id INTEGER NOT NULL REFERENCES media(id),
          elapsed_ms INTEGER NOT NULL,plays INTEGER NOT NULL,PRIMARY KEY(hour,track_id));
        PRAGMA user_version=5;
      ''');
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

class Collections {
  final Database db;
  final lists = <int, SongList>{};
  final favorites = <int, int>{};
  final preferred = <String, int>{};
  // 内存索引供侧栏和表格共用，避免每行单独查询。
  Collections(this.db) {
    reload();
  }

  // 读取歌单时保留暂时离线的成员，文件重新出现后可以按原位置显示。
  void reload() {
    lists.clear();
    favorites.clear();
    preferred.clear();
    for (final row in db.select('SELECT * FROM playlists ORDER BY id')) {
      lists[row['id']] = SongList(row['id'], row['name']);
    }
    for (final row in db.select(
      'SELECT * FROM playlist_items ORDER BY playlist_id,position',
    )) {
      lists[row['playlist_id']]?.ids.add(row['track_id']);
    }
    for (final row in db.select('SELECT * FROM favorites')) {
      favorites[row['track_id']] = row['liked_ms'];
    }
    for (final row in db.select('SELECT * FROM preferred_copies')) {
      preferred[row['digest']] = row['track_id'];
    }
  }

  // 多首操作共用一笔事务，提交失败保留原顺序和内存状态。
  void commit(void Function() action) {
    db.execute('BEGIN IMMEDIATE');
    try {
      action();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    reload();
  }

  // 创建或重命名歌单时不改变曲目关系，名称前后的空白不参与判重。
  String validatedName(String input, {int? id}) {
    final name = input.trim();
    if (name.isEmpty || name.runes.length > 40)
      throw const FormatException('请输入1至40个字符');
    if (lists.values.any(
      (list) => list.id != id && list.name.toLowerCase() == name.toLowerCase(),
    ))
      throw const FormatException('歌单名称已存在');
    return name;
  }

  // 一次事务创建新歌单和全部成员，任何一首写入失败都不留下空歌单。
  int importList(String input, Iterable<int> tracks) {
    final name = validatedName(input);
    final ordered = tracks.toSet();
    if (ordered.isEmpty) throw const FormatException('请选择至少一首歌曲');
    late int id;
    commit(() {
      db.execute('INSERT INTO playlists(name) VALUES(?)', [name]);
      id = db.lastInsertRowId;
      insertTracks(id, ordered);
    });
    return id;
  }

  // 名称检查与导入共用，普通创建仍允许空歌单。
  int saveName(String input, {int? id}) {
    final name = validatedName(input, id: id);
    if (id == null) {
      db.execute('INSERT INTO playlists(name) VALUES(?)', [name]);
      id = db.lastInsertRowId;
    } else {
      db.execute('UPDATE playlists SET name=? WHERE id=?', [name, id]);
    }
    reload();
    return id;
  }

  // 只清除歌单定义、关联和列布局，保留歌曲、喜欢及统计。
  void remove(int id) => commit(() {
    db.execute('DELETE FROM playlists WHERE id=?', [id]);
    db.execute('DELETE FROM view_settings WHERE scope=?', ['playlist:$id']);
  });

  // 用有序集合去重，批量添加时保持用户看到的行顺序。
  void replace(int id, Iterable<int> tracks) {
    final ordered = tracks.toSet();
    commit(() {
      db.execute('DELETE FROM playlist_items WHERE playlist_id=?', [id]);
      insertTracks(id, ordered);
    });
  }

  // 在外部事务内按首次出现顺序写成员，失败由上层统一回滚。
  void insertTracks(int id, Set<int> ordered) {
    final insert = db.prepare('INSERT INTO playlist_items VALUES(?,?,?)');
    try {
      int position = 0;
      for (final track in ordered) {
        insert.execute([id, track, position++]);
      }
    } finally {
      insert.dispose();
    }
  }

  // 只重排仍然在线的成员，离线曲目保留原来的槽位。
  void reorder(int id, List<int> visible, int from, int to) {
    final moved = List.of(visible);
    moved.insert(to, moved.removeAt(from));
    final active = moved.toSet();
    int cursor = 0;
    replace(id, [
      for (final track in lists[id]!.ids)
        active.contains(track) ? moved[cursor++] : track,
    ]);
  }

  // 喜欢独立于星级；批量收藏不修改已收藏歌曲的原始时间。
  void like(Iterable<int> tracks, bool enabled) => commit(() {
    final time = DateTime.now().millisecondsSinceEpoch;
    for (final track in tracks) {
      if (enabled) {
        db.execute('INSERT OR IGNORE INTO favorites VALUES(?,?)', [
          track,
          time,
        ]);
      } else {
        db.execute('DELETE FROM favorites WHERE track_id=?', [track]);
      }
    }
  });

  // 记住完全相同文件的首选路径。首选项离线或内容变化时自动显示其余副本。
  void prefer(String digest, int? id) {
    if (id == null) {
      db.execute('DELETE FROM preferred_copies WHERE digest=?', [digest]);
    } else {
      db.execute('INSERT OR REPLACE INTO preferred_copies VALUES(?,?)', [
        digest,
        id,
      ]);
    }
    reload();
  }

  // 仅在普通媒体库折叠重复项，歌单和个人历史始终可以访问各自的记录。
  bool hidden(Track track, Map<int, Track> available) {
    final id = preferred[track.digest];
    return id != null &&
        id != track.id &&
        available[id]?.digest == track.digest;
  }
}

// 完全相同使用扫描器的文件摘要；同名候选需同时匹配歌手，只供人工检查。
List<List<Track>> duplicateGroups(
  Iterable<Track> tracks, {
  bool similar = false,
}) {
  final groups = <Object, List<Track>>{};
  for (final song in tracks) {
    if (similar && (song.title.trim().isEmpty || song.artist.trim().isEmpty))
      continue;
    if (!similar && song.digest.isEmpty) continue;
    final key = similar ? (keyOf(song.title), keyOf(song.artist)) : song.digest;
    groups.putIfAbsent(key, () => []).add(song);
  }
  return groups.values
      .where(
        (group) =>
            group.length > 1 &&
            (!similar || group.map((song) => song.digest).toSet().length > 1),
      )
      .toList();
}
