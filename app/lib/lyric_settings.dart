// 文件名：lyric_settings.dart。功能：保存歌词外观、悬浮位置和单曲校准。用途：在不改写LRC的前提下随项目恢复设置。
import 'dart:convert';
import 'package:sqlite3/sqlite3.dart';

// 播放校准按歌曲保存，桌面与手机共用相同的范围。
const lyricDelayLimit = 60000;

const lyricFonts = [
  'Microsoft YaHei UI',
  'SimHei',
  'SimSun',
  'KaiTi',
  'FangSong',
  'Segoe UI',
];
const fontLabels = ['微软雅黑', '黑体', '宋体', '楷体', '仿宋', 'Segoe UI'];

enum DesktopLayout {
  single('单行'),
  center('双行居中'),
  staggered('上左下右');

  final String label;
  // 选项显示中文，数据库保存稳定的枚举名，变更文案后仍可恢复。
  const DesktopLayout(this.label);
}

class LyricSettings {
  static const defaultSung = 0xff64e4bf, defaultWaiting = 0xffffffff;
  DesktopLayout layout = DesktopLayout.single;

  // 仅用户拖动边框后才保存逻辑尺寸，避免仅移动窗口就失去随字号自动适配的能力。
  int? customWidth, customHeight;
  int get windowWidth => customWidth ?? 860;

  // 每行按字号、描边和行间留白预留空间，Windows与Flutter共用同一逻辑高度。
  int get windowHeight =>
      customHeight ??
      (layout == DesktopLayout.single
          ? 106
          : (size * 1.3 + 14).ceil() * 2 + 30);

  String font = lyricFonts.first;
  int size = 38, sung = defaultSung, waiting = defaultWaiting;
  // 仅默认配色在主窗口跟随主题，手动修改任一颜色后保留整组选择。
  bool get usesDefaultColors =>
      sung == defaultSung && waiting == defaultWaiting;
  int opacity = 100, stroke = 3;
  bool enabled = false, locked = false;
  int? left, top;

  // 默认关闭桌面歌词，首次开启时由Windows选择主屏位置。
  LyricSettings();

  // 只接受已支持的字体和有效范围内的数值，避免来自其他屏幕的设置破坏布局。
  LyricSettings.restore(Map<String, dynamic> saved) {
    layout =
        DesktopLayout.values
            .where((item) => item.name == saved['layout'])
            .firstOrNull ??
        DesktopLayout.single;
    if (lyricFonts.contains(saved['font'])) font = saved['font'];
    size = (saved['size'] as int).clamp(20, 64);
    opacity = (saved['opacity'] as int).clamp(30, 100);
    stroke = (saved['stroke'] as int).clamp(0, 6);
    sung = saved['sung'];
    waiting = saved['waiting'];
    enabled = saved['enabled'] == true;
    locked = saved['locked'] == true;
    customWidth = (saved['width'] as int?)?.clamp(280, 2000);
    customHeight = (saved['height'] as int?)?.clamp(90, 360);
    left = saved['left'];
    top = saved['top'];
  }

  // 外观跟随项目，单曲偏移单独按媒体主键保存。
  Map<String, dynamic> toJson() => {
    'layout': layout.name,
    'font': font,
    'size': size,
    'sung': sung,
    'waiting': waiting,
    'opacity': opacity,
    'stroke': stroke,
    'enabled': enabled,
    'locked': locked,
    'width': customWidth,
    'height': customHeight,
    'left': left,
    'top': top,
  };
}

class LyricStore {
  final Database db;
  // 使用窗口现有的SQLite连接，避免引入额外写入进程。
  LyricStore(this.db);

  // 在版本2基础上追加设置表和偏移表，升级失败时完整回滚。
  static void migrate(Database db) {
    db.execute('BEGIN IMMEDIATE');
    try {
      if (db.userVersion == 2) {
        db.execute('''
          CREATE TABLE lyric_settings(id INTEGER PRIMARY KEY CHECK(id=1), settings TEXT NOT NULL);
          CREATE TABLE lyric_offsets(track_id INTEGER PRIMARY KEY REFERENCES media(id), delay_ms INTEGER NOT NULL);
          PRAGMA user_version=3;
        ''');
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  // 空项目直接使用默认配置，直到用户实际调整才写入记录。
  LyricSettings read() {
    final row = db
        .select('SELECT settings FROM lyric_settings WHERE id=1')
        .firstOrNull;
    if (row == null) return LyricSettings();
    // 旧版缺少字段或设置未写完整时仅回退歌词样式，保留单曲偏移和数据库原文。
    try {
      return LyricSettings.restore(jsonDecode(row['settings']));
    } on FormatException {
      return LyricSettings();
    } on TypeError {
      return LyricSettings();
    }
  }

  // 拖动结束和外观变动时更新单例配置，不写入源歌词。
  void write(LyricSettings settings) {
    db.execute('INSERT OR REPLACE INTO lyric_settings VALUES(1,?)', [
      jsonEncode(settings),
    ]);
  }

  // 正值表示延后显示，负值表示提前显示，换曲时按稳定ID恢复。
  int delayFor(int id) =>
      db.select('SELECT delay_ms FROM lyric_offsets WHERE track_id=?', [
        id,
      ]).firstOrNull?['delay_ms'] ??
      0;

  // 同一歌词文件可能被多首歌绑定，每首歌有独立校准值。
  void setDelay(int id, int milliseconds) {
    db.execute('INSERT OR REPLACE INTO lyric_offsets VALUES(?,?)', [
      id,
      milliseconds.clamp(-lyricDelayLimit, lyricDelayLimit),
    ]);
  }
}
