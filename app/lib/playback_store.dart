// 文件名：playback_store.dart。功能：读写播放断点和统计。用途：在同一事务中保存本轮计次状态与曲目累计值。
import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';
import 'playback.dart';
import 'playback_journal.dart';
import 'listening.dart';

class PlaybackStore {
  final Database db;
  // 复用窗口的连接，扫描线程独立管理自己的连接。
  PlaybackStore(this.db);

  // 仅追加播放表，升级异常时回滚版本号并完整保留原曲库。
  static void migrate(Database db) {
    db.execute('BEGIN IMMEDIATE');
    try {
      if (db.userVersion == 1) {
        db.execute('''
          CREATE TABLE play_stats(
            track_id INTEGER PRIMARY KEY REFERENCES media(id),
            plays INTEGER NOT NULL, elapsed_ms INTEGER NOT NULL, last_played INTEGER NOT NULL
          );
          CREATE TABLE playback_session(
            id INTEGER PRIMARY KEY CHECK(id=1),
            queue TEXT NOT NULL, track_id INTEGER REFERENCES media(id),
            position_ms INTEGER NOT NULL, heard_ms INTEGER NOT NULL, counted INTEGER NOT NULL,
            volume REAL NOT NULL, muted INTEGER NOT NULL
          );
          PRAGMA user_version=2;
        ''');
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  // 曲库排序仅访问内存，避免表格每一行重复查询。
  Map<int, TrackStats> history() => {
    for (final row in db.select('SELECT * FROM play_stats'))
      row['track_id'] as int: TrackStats(
        plays: row['plays'],
        elapsedMs: row['elapsed_ms'],
        lastPlayed: row['last_played'],
      ),
  };

  // 还原上次的排列与音量，播放状态由窗口统一设为暂停。
  ({PlayQueue queue, int? id, ListeningRound round, double volume, bool muted})?
  restore() {
    final row = db
        .select('SELECT * FROM playback_session WHERE id=1')
        .firstOrNull;
    if (row == null) return null;
    return (
      queue: PlayQueue.restore(jsonDecode(row['queue'])),
      id: row['track_id'] as int?,
      round: ListeningRound(
        positionMs: row['position_ms'],
        heardMs: row['heard_ms'],
        counted: row['counted'] == 1,
      ),
      volume: (row['volume'] as num).clamp(0, 100).toDouble(),
      muted: row['muted'] == 1,
    );
  }

  // 以增量合并统计。只有提交成功才由调用方清空增量，写入失败可安全重试。
  void checkpoint(
    PlayQueue queue,
    int? id,
    ListeningRound round,
    double volume,
    bool muted,
    Map<int, TrackStats> changes, [
    HourlyChanges? hours,
    PlaybackJournal? journal,
  ]) {
    db.execute('BEGIN IMMEDIATE');
    try {
      hours?.write(db);
      journal?.write();
      for (final entry in changes.entries) {
        final delta = entry.value;
        db.execute(
          '''
          INSERT INTO play_stats VALUES(?,?,?,?)
          ON CONFLICT(track_id) DO UPDATE SET
            plays=plays+excluded.plays,elapsed_ms=elapsed_ms+excluded.elapsed_ms,
            last_played=max(last_played,excluded.last_played)
        ''',
          [entry.key, delta.plays, delta.elapsedMs, delta.lastPlayed],
        );
      }
      db.execute(
        'INSERT OR REPLACE INTO playback_session VALUES(1,?,?,?,?,?,?,?)',
        [
          jsonEncode(queue),
          id,
          round.positionMs,
          round.heardMs,
          round.counted ? 1 : 0,
          volume,
          muted ? 1 : 0,
        ],
      );
      db.execute('COMMIT');
      journal?.committed();
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
