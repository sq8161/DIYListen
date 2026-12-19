// 文件名：playback_journal.dart。功能：管理时间书签、片段与逐次实听明细。用途：与原播放统计共用数据库事务。
import 'package:sqlite3/sqlite3.dart';

// 新表只引用媒体编号。旧版本只保留汇总，无法还原每次播放时间，因此不回填虚构记录。
void migrateJournal(Database db) {
  db.execute('BEGIN IMMEDIATE');
  try {
    if (db.userVersion == 5) {
      db.execute('''
        CREATE TABLE playback_marks(
          id INTEGER PRIMARY KEY, track_id INTEGER NOT NULL REFERENCES media(id),
          label TEXT NOT NULL, start_ms INTEGER NOT NULL CHECK(start_ms>=0),
          end_ms INTEGER CHECK(end_ms>start_ms)
        );
        CREATE INDEX marks_by_song ON playback_marks(track_id,start_ms);
        CREATE TABLE playback_events(
          id INTEGER PRIMARY KEY, track_id INTEGER NOT NULL REFERENCES media(id),
          started INTEGER NOT NULL, elapsed_ms INTEGER NOT NULL CHECK(elapsed_ms>0)
        );
        CREATE INDEX events_by_date ON playback_events(started);
        PRAGMA user_version=6;
      ''');
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

typedef PlaybackMark = ({int id, String label, int start, int? end});
typedef PlaybackEvent = ({int id, int trackId, int started, int elapsed});

class PlaybackJournal {
  final Database db;
  // 复用主连接，新增书签后仅需刷新当前歌曲的标记。
  PlaybackJournal(this.db);

  // 按时间返回书签和片段，重名记录仍可按主键独立编辑。
  List<PlaybackMark> marks(int trackId) => [
    for (final row in db.select(
      'SELECT * FROM playback_marks WHERE track_id=? ORDER BY start_ms,id',
      [trackId],
    ))
      (
        id: row['id'] as int,
        label: row['label'] as String,
        start: row['start_ms'] as int,
        end: row['end_ms'] as int?,
      ),
  ];

  // 保存前校验名称与归属，防止切换歌曲后误改旧弹窗中的记录。
  void save(int trackId, String label, int start, {int? end, int? id}) {
    final name = label.trim();
    if (name.isEmpty || name.length > 80)
      throw const FormatException('名称需为1至80个字符');
    if (id == null) {
      db.execute(
        'INSERT INTO playback_marks(track_id,label,start_ms,end_ms) VALUES(?,?,?,?)',
        [trackId, name, start, end],
      );
    } else {
      db.execute(
        'UPDATE playback_marks SET label=?,start_ms=?,end_ms=? WHERE id=? AND track_id=?',
        [name, start, end, id, trackId],
      );
    }
  }

  // 移除当前曲目的单个标记，保留音频及其他记录。
  void remove(int trackId, int id) => db.execute(
    'DELETE FROM playback_marks WHERE id=? AND track_id=?',
    [id, trackId],
  );

  // 以本地日期转换后的毫秒区间查询，结束边界不含次日零点。
  List<PlaybackEvent> events(int from, int until) => [
    for (final row in db.select(
      'SELECT * FROM playback_events WHERE started>=? AND started<? ORDER BY started DESC,id DESC',
      [from, until],
    ))
      (
        id: row['id'] as int,
        trackId: row['track_id'] as int,
        started: row['started'] as int,
        elapsed: row['elapsed_ms'] as int,
      ),
  ];

  // 只清理确认框中列出的明细，日期筛选和搜索外的记录以及累计统计均保留。
  void clear(Iterable<int> ids) {
    db.execute('BEGIN IMMEDIATE');
    try {
      final statement = db.prepare('DELETE FROM playback_events WHERE id=?');
      try {
        for (final id in ids) {
          statement.execute([id]);
        }
      } finally {
        statement.dispose();
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    // 被清理的播放轮次若仍在播放，从下一次有效采样重新记账。
    if (ids.contains(_active?.id)) _active = null;
  }

  _Session? _active;
  final _changed = <_Session>{};

  // 只在显式重播或换歌时分段。暂停、跳转和A/B回绕仍属于同一轮。
  void nextRound() => _active = null;

  // 以首次有效采样反推开始时刻，待提交集合可同时保留上次写入失败的多首曲目。
  void record(int trackId, int end, int elapsed) {
    if (elapsed <= 0) return;
    if (_active?.trackId != trackId) _active = _Session(trackId, end - elapsed);
    _active!.elapsed += elapsed;
    _changed.add(_active!);
  }

  // 只在断点事务内调用。延迟到提交成功才接纳自增编号，避免回滚后错误更新其他记录。
  void write() {
    for (final session in _changed) {
      if (session.id == null) {
        db.execute(
          'INSERT INTO playback_events(track_id,started,elapsed_ms) VALUES(?,?,?)',
          [session.trackId, session.started, session.elapsed],
        );
        session.inserted = db.lastInsertRowId;
      } else {
        db.execute('UPDATE playback_events SET elapsed_ms=? WHERE id=?', [
          session.elapsed,
          session.id,
        ]);
      }
    }
  }

  // 提交成功后接纳本次新增的编号，之后的实听增量只更新同一行。
  void committed() {
    if (_changed.isEmpty) return;
    for (final session in _changed) {
      session.id ??= session.inserted;
    }
    _changed.clear();
  }
}

class _Session {
  final int trackId, started;
  int elapsed = 0;
  int? id, inserted;
  // 一次播放从第一段有效音频开始，静音预载不会产生明细。
  _Session(this.trackId, this.started);
}
