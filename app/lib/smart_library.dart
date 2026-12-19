// 文件名：smart_library.dart。功能：定义可保存的智能库规则。用途：列表、编辑预览和单元测试使用同一筛选逻辑。
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'playback.dart';

// 同一份索引供智能库、侧栏计数和临时筛选使用，不逐曲查询数据库。
class RuleContext {
  final Catalog? catalog;
  final Map<int, TrackStats> stats;
  final Map<int, int> favorites;
  // 离线规则测试或仅使用标签的旧规则无需额外索引。
  const RuleContext({
    this.catalog,
    this.stats = const {},
    this.favorites = const {},
  });
}

enum Field {
  artist('歌手'),
  album('专辑'),
  title('歌名'),
  format('格式'),
  rating('评分'),
  genre('流派'),
  year('年份'),
  albumArtist('专辑歌手'),
  composer('作曲'),
  lyricist('作词'),
  duration('时长（秒）'),
  plays('播放次数'),
  favorite('喜欢'),
  lyrics('歌词'),
  cover('封面'),
  filename('文件名');

  // 根据字段限制操作，避免将数值错当成文本包含匹配。
  bool get numeric => const {rating, year, duration, plays}.contains(this);
  // 状态使用明确的二选一，不要求用户输入布尔值。
  bool get flag => const {favorite, lyrics, cover}.contains(this);
  // 缺失年份不视为零，允许单独筛出待补标签的歌曲。
  List<Comparison> get operators => flag
      ? const [Comparison.equal]
      : numeric
      ? [
          Comparison.equal,
          Comparison.atLeast,
          Comparison.atMost,
          Comparison.notEqual,
          if (this == year) Comparison.empty,
        ]
      : const [
          Comparison.equal,
          Comparison.contains,
          Comparison.notEqual,
          Comparison.excludes,
          Comparison.empty,
          Comparison.present,
        ];

  final String label;
  // 将持久化英文键和展示名称分开，便于以后增加语言。
  const Field(this.label);
}

enum Comparison {
  equal('等于'),
  contains('包含'),
  atLeast('至少'),
  atMost('至多'),
  notEqual('不等于'),
  excludes('不包含'),
  empty('为空'),
  present('非空');

  // 空值条件无需再输入文本。
  bool get unary => this == empty || this == present;

  final String label;
  // 为每个操作符提供明确的中文显示名。
  const Comparison(this.label);
}

class Criterion {
  final Field field;
  final Comparison comparison;
  final String value;
  // 规则仅存储枚举值和文本，不把用户输入拼接到SQL中。
  const Criterion(this.field, this.comparison, this.value);

  // 还原数据库中的条件；未知枚举触发明确异常，避免降级成匹配全库。
  factory Criterion.fromMap(Map<String, dynamic> record) => Criterion(
    Field.values.byName(record['field']),
    Comparison.values.byName(record['comparison']),
    record['value'],
  );

  // 序列化条件，供项目复制和重启时复用。
  Map<String, String> toJson() => {
    'field': field.name,
    'comparison': comparison.name,
    'value': value,
  };

  // 从可编辑标签中取值，合唱按成员处理，流派按常用标签分隔符拆开。
  static List<String> valuesOf(Track song, Field field) => switch (field) {
    Field.artist => artistsOf(song.artist),
    Field.album => [song.album],
    Field.title => [song.title],
    Field.format => [
      path.extension(song.file).replaceFirst('.', '').toUpperCase(),
    ],
    Field.rating => [song.rating.toString()],
    Field.filename => [path.basename(song.file)],
    Field.genre =>
      song
          .value('genre')
          .split(RegExp(r'[,，、;；]'))
          .map((v) => v.trim())
          .toList(),
    _ => [song.value(field.name)],
  };

  // 验证保存和输入边界，未知操作符不能静默变成全选。
  bool get valid {
    if (!field.operators.contains(comparison)) return false;
    if (comparison.unary) return true;
    if (field.flag) return value == 'yes' || value == 'no';
    if (!field.numeric) return value.trim().isNotEmpty;
    final number = int.tryParse(value, radix: 10);
    return number != null &&
        number >= 0 &&
        (field != Field.rating || number <= 5) &&
        (field != Field.year || number >= 1 && number <= 9999);
  }

  // 使用实际资源匹配结果，包括手动解绑和内嵌图。未载入索引时不误报缺失。
  bool? status(Track track, RuleContext context) {
    if (field == Field.favorite) return context.favorites.containsKey(track.id);
    final catalog = context.catalog;
    if (catalog == null) return null;
    if (field == Field.lyrics) return track.lyric(catalog.lyrics).file != null;
    final cover = track.cover(catalog.covers);
    return cover.file != null || cover.reason == '内嵌封面';
  }

  // 过滤多值时先判断是否有任一命中，再整体取反，防止合唱成员误入排除条件。
  bool matches(Track track, [RuleContext context = const RuleContext()]) {
    if (!valid) return false;
    if (field.flag) return status(track, context) == (value == 'yes');
    if (field.numeric) {
      final number = switch (field) {
        Field.rating => track.rating,
        Field.plays => context.stats[track.id]?.plays ?? 0,
        Field.duration => (int.tryParse(track.value('duration')) ?? 0) ~/ 1000,
        _ => int.tryParse(track.value('year').split('-').first),
      };
      if (comparison == Comparison.empty) return number == null || number == 0;
      if (number == null || number == 0 && field == Field.duration)
        return false;
      final limit = int.parse(value, radix: 10);
      return switch (comparison) {
        Comparison.atLeast => number >= limit,
        Comparison.atMost => number <= limit,
        Comparison.notEqual => number != limit,
        _ => number == limit,
      };
    }
    final values = valuesOf(track, field).map(keyOf).where((v) => v.isNotEmpty);
    if (comparison.unary)
      return values.isEmpty == (comparison == Comparison.empty);
    final wanted = keyOf(value);
    final partial =
        comparison == Comparison.contains || comparison == Comparison.excludes;
    final hit = values.any((v) => partial ? v.contains(wanted) : v == wanted);
    return comparison == Comparison.excludes ||
            comparison == Comparison.notEqual
        ? !hit
        : hit;
  }
}

class SmartLibrary {
  final int? id;
  final String name, folder;
  final bool matchAll;
  final List<Criterion> criteria;
  // 来源为空时使用整个音乐目录，否则按目录边界递归包含后代。
  const SmartLibrary(
    this.name,
    this.criteria, {
    this.id,
    this.folder = '',
    this.matchAll = true,
  });
  // 用单独的来源判断保证“任一条件”也不能选中其他目录。
  bool matches(Track track, [RuleContext context = const RuleContext()]) {
    if (folder.isNotEmpty && !path.isWithin(folder, track.file)) return false;
    for (final rule in criteria) {
      if (rule.matches(track, context) != matchAll) return !matchAll;
    }
    return matchAll && criteria.isNotEmpty;
  }

  // 枚举实际存在的子目录，保留编辑中暂时缺失的来源。
  static List<String> folders(List<Track> tracks, String selected) {
    final found = {selected};
    for (final track in tracks) {
      var folder = path.dirname(track.file);
      while (path.isWithin('music', folder)) {
        found.add(folder);
        folder = path.dirname(folder);
      }
    }
    found.remove('');
    return ['', ...(found.toList()..sort())];
  }
}
