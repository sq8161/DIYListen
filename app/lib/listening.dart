// 文件名：listening.dart。功能：记录按本地小时拆分的实听数据并生成统计。用途：确保暂停、拖动、跨日播放和历史总量使用一致口径。
import 'package:sqlite3/sqlite3.dart';
import 'catalog.dart';
import 'playback.dart';

// 小时键固定长度，便于SQLite直接按范围使用主键索引。
String hourKey(DateTime time) => time.toIso8601String().substring(0, 13);

class HourlyChanges {
  final entries = <(String, int), TrackStats>{};
  // 只拆分播放器已确认的实听毫秒数。跨小时的片段分别入账，计次归入达到阈值的时刻。
  void record(int id, DateTime end, int elapsed, bool increment) {
    final finish = hourKey(end);
    if (increment) entries.putIfAbsent((finish, id), TrackStats.new).plays++;
    var cursor = end;
    while (elapsed > 0) {
      final last = cursor.subtract(const Duration(milliseconds: 1));
      final within =
          last.minute * 60000 + last.second * 1000 + last.millisecond + 1;
      final part = elapsed.clamp(1, within);
      entries.putIfAbsent((hourKey(last), id), TrackStats.new).elapsedMs +=
          part;
      elapsed -= part;
      cursor = cursor.subtract(Duration(milliseconds: part));
    }
  }

  // 由播放断点事务调用，回滚时保留全部待提交增量供下一次重试。
  void write(Database db) {
    for (final entry in entries.entries) {
      db.execute(
        '''INSERT INTO listening_hours VALUES(?,?,?,?)
        ON CONFLICT(hour,track_id) DO UPDATE SET elapsed_ms=elapsed_ms+excluded.elapsed_ms,plays=plays+excluded.plays''',
        [entry.key.$1, entry.key.$2, entry.value.elapsedMs, entry.value.plays],
      );
    }
  }
}

enum Period {
  day('日'),
  week('周'),
  month('月'),
  year('年'),
  all('累计');

  final String label;
  // 日期筛选使用自然日、周一至周日、自然月和自然年。
  const Period(this.label);
}

class ReportRange {
  final Period period;
  final DateTime start;
  // 保存归一化起点，前后翻页不会受到月底天数差异影响。
  ReportRange._(this.period, this.start);
  // 按本地日历取整，避免跨月和跨年时使用固定秒数换算日期。
  factory ReportRange(Period period, DateTime date) {
    final y = date.year, m = date.month, d = date.day;
    return ReportRange._(period, switch (period) {
      Period.day => DateTime(y, m, d),
      Period.week => DateTime(y, m, d - date.weekday + 1),
      Period.month => DateTime(y, m),
      Period.year => DateTime(y),
      Period.all => DateTime(1),
    });
  }

  // 用下一个周期起点作为排他上界，避免边界数据重复计入。
  DateTime shift(int offset) => switch (period) {
    Period.day => DateTime(start.year, start.month, start.day + offset),
    Period.week => DateTime(start.year, start.month, start.day + offset * 7),
    Period.month => DateTime(start.year, start.month + offset),
    Period.year => DateTime(start.year + offset),
    Period.all => start,
  };
  // 日视图按小时、年视图按月，周和月视图按天汇总。
  int get length => switch (period) {
    Period.day => 24,
    Period.week => 7,
    Period.month => DateTime(start.year, start.month + 1, 0).day,
    Period.year => 12,
    Period.all => 0,
  };
  // 将数据库本地时间键映射到对应柱条，周视图使用星期序号跨越月底。
  int index(String hour) => switch (period) {
    Period.day => int.parse(hour.substring(11)),
    Period.week => DateTime.parse(hour.substring(0, 10)).weekday - 1,
    Period.month => int.parse(hour.substring(8, 10)) - 1,
    Period.year => int.parse(hour.substring(5, 7)) - 1,
    Period.all => 0,
  };
  // 图表横轴根据粒度展示小时、星期、日或月份。
  String tick(int index) => switch (period) {
    Period.day => '$index时',
    Period.week => '周${'一二三四五六日'[index]}',
    Period.month => '${index + 1}日',
    Period.year => '${index + 1}月',
    Period.all => '',
  };
  // 提供报表标题，周区间明确显示结束日期。
  String get title {
    final key = hourKey(start);
    return switch (period) {
      Period.day => key.substring(0, 10),
      Period.week =>
        '${key.substring(0, 10)} 至 ${hourKey(DateTime(start.year, start.month, start.day + 6)).substring(0, 10)}',
      Period.month => key.substring(0, 7),
      Period.year => '${start.year}年',
      Period.all => '全部历史',
    };
  }
}

class ListeningReport {
  final ReportRange range;
  final total = TrackStats();
  final songs = <int, TrackStats>{};
  late final buckets = List.generate(range.length, (_) => TrackStats());
  // 查询当前范围内的小时记录，累计视图直接使用历史统计，避免重复计入升级后的数据。
  ListeningReport(Database db, this.range) {
    final all = range.period == Period.all;
    final rows = all
        ? db.select('SELECT track_id,elapsed_ms,plays FROM play_stats')
        : db.select('SELECT * FROM listening_hours WHERE hour>=? AND hour<?', [
            hourKey(range.start),
            hourKey(range.shift(1)),
          ]);
    for (final row in rows) {
      final id = row['track_id'] as int;
      for (final item in [
        total,
        songs.putIfAbsent(id, TrackStats.new),
        if (!all) buckets[range.index(row['hour'])],
      ]) {
        item.elapsedMs += row['elapsed_ms'] as int;
        item.plays += row['plays'] as int;
      }
    }
  }

  // 歌名重名按曲目编号分开，合唱为每位歌手计入完整贡献，总时长仍按歌曲计算一次。
  List<({String name, TrackStats stats})> ranking(
    Map<int, Track> tracks,
    String dimension,
    bool byPlays,
  ) {
    final groups = <Object, ({String name, TrackStats stats})>{};
    for (final entry in songs.entries) {
      final song = tracks[entry.key];
      final artist = song?.artist ?? '';
      final artists = artistsOf(artist).toSet();
      final album = song?.album ?? '';
      final names = switch (dimension) {
        '歌手' => artists.isEmpty ? {'未知歌手'} : artists,
        '专辑' => {album.isEmpty ? '未知专辑' : album},
        _ => {song == null ? '离线歌曲 #${entry.key}' : '${song.title} · $artist'},
      };
      for (final name in names) {
        final key = dimension == '歌曲' ? entry.key : name;
        final item = groups
            .putIfAbsent(key, () => (name: name, stats: TrackStats()))
            .stats;
        item.elapsedMs += entry.value.elapsedMs;
        item.plays += entry.value.plays;
      }
    }
    final sorted = groups.values.toList();
    sorted.sort((a, b) {
      final compare = byPlays
          ? b.stats.plays.compareTo(a.stats.plays)
          : b.stats.elapsedMs.compareTo(a.stats.elapsedMs);
      return compare != 0 ? compare : a.name.compareTo(b.name);
    });
    return sorted;
  }
}
