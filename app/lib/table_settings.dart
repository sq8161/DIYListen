// 文件名：table_settings.dart。功能：记录列宽、顺序、分组与排序。用途：按媒体库恢复浏览布局，播放队列保持独立。
import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';
import 'tag_header.dart';

const columnNames = [
  '歌名',
  '歌手',
  '专辑',
  '格式',
  '时长',
  '评分',
  '播放次数',
  '累计时长',
  '最近播放',
  '专辑歌手',
  '作词',
  '作曲',
  '年份',
  '流派',
  '音轨',
  '碟片',
  '码率',
  '采样率',
  '位深',
  '文件大小',
  '歌词',
  '封面',
];
const numberFields = {
  '音轨': 'track',
  '碟片': 'disc',
  '年份': 'year',
  '码率': 'bitrate',
  '采样率': 'sampleRate',
  '位深': 'bits',
  '时长': 'duration',
};

// 单独追加表，保留旧版媒体主键、评分、断点、歌词校准与智能库。
void migrateManagement(Database db) {
  db.execute('BEGIN IMMEDIATE');
  try {
    if (db.userVersion == 3) {
      db.execute('''
        CREATE TABLE song_details(track_id INTEGER PRIMARY KEY REFERENCES media(id),raw TEXT NOT NULL,edits TEXT NOT NULL DEFAULT '{}');
        CREATE TABLE view_settings(scope TEXT PRIMARY KEY,preferences TEXT NOT NULL);
        PRAGMA user_version=4;
      ''');
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

class TableSettings {
  List<String> columns = ['歌名', '歌手', '专辑', '格式'];
  Map<String, double> widths = {};
  String sort = '歌名';
  bool descending = false, grouped = false;
  // 尚未设置的媒体库使用紧凑的默认列。
  TableSettings();

  // 新增列不影响历史配置，忽略未知列名和越界尺寸。
  static TableSettings load(Database db, String scope) {
    final result = TableSettings();
    final personal =
        scope.startsWith('playlist:') || scope.startsWith('collection:');
    if (personal) result.sort = '默认顺序';
    final row = db.select(
      'SELECT preferences FROM view_settings WHERE scope=?',
      [scope],
    ).firstOrNull;
    if (row == null) return result;
    // 旧版或损坏的单个视图不能阻止整个曲库启动，不改写原始配置。
    try {
      final saved = jsonDecode(row['preferences']);
      final columns = (saved['columns'] as List)
          .whereType<String>()
          .where(columnNames.contains)
          .toSet();
      if (columns.contains('歌名')) result.columns = columns.toList();
      for (final entry in (saved['widths'] as Map).entries) {
        if (columnNames.contains(entry.key))
          result.widths[entry.key] = (entry.value as num)
              .clamp(64, 600)
              .toDouble();
      }
      if (columnNames.contains(saved['sort'])) result.sort = saved['sort'];
      result.descending = saved['descending'] == true;
      result.grouped = saved['grouped'] == true;
    } on FormatException {
      return result;
    } on TypeError {
      return result;
    }
    return result;
  }

  // 仅在拖动完成或显式修改设置时保存，避免每帧写数据库。
  void save(Database db, String scope) {
    db.execute('INSERT OR REPLACE INTO view_settings VALUES(?,?)', [
      scope,
      jsonEncode({
        'columns': columns,
        'widths': widths,
        'sort': sort,
        'descending': descending,
        'grouped': grouped,
      }),
    ]);
  }

  // 列头和行共享同一尺寸，避免滚动时错位。
  double width(String name) =>
      widths[name] ??
      switch (name) {
        '歌名' => 210,
        '歌手' => 126,
        '专辑' => 126,
        '最近播放' => 158,
        '格式' || '音轨' || '碟片' || '评分' => 72,
        _ => 104,
      };

  // 拖放只改变显示顺序，不改变排序依据。
  void move(String from, String to) {
    final index = columns.indexOf(to);
    if (index < 0 || !columns.remove(from)) return;
    columns.insert(index, from);
  }
}

// 将本地化表头映射到项目字段名，方便列表与属性表复用相同的值。
String fieldKey(String label) =>
    tagLabels.keys.where((key) => tagLabels[key] == label).firstOrNull ??
    numberFields[label] ??
    label;
