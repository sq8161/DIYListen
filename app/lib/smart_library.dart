// 文件名：smart_library.dart。功能：定义可保存的智能库规则。用途：列表、编辑预览和单元测试使用同一筛选逻辑。
import 'package:path/path.dart' as path;
import 'catalog.dart';

enum Field {
  artist('歌手'),
  album('专辑'),
  title('歌名'),
  format('格式'),
  rating('评分');

  final String label;
  // 将持久化英文键和展示名称分开，便于以后增加语言。
  const Field(this.label);
}

enum Comparison {
  equal('等于'),
  contains('包含'),
  atLeast('至少');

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

  // 从歌曲提取可选值，合唱按成员参与匹配，0表示尚未评分。
  static List<String> valuesOf(Track song, Field field) => switch (field) {
    Field.artist => artistsOf(song.artist),
    Field.album => [song.album],
    Field.title => [song.title],
    Field.format => [path.extension(song.file).substring(1).toUpperCase()],
    Field.rating => [song.rating.toString()],
  };

  // 校验条件类型与范围，保证界面和持久化层都不会接受空条件。
  bool get valid {
    if (field == Field.rating) {
      final rating = int.tryParse(value);
      return rating != null &&
          rating >= 0 &&
          rating <= 5 &&
          comparison != Comparison.contains;
    }
    return value.trim().isNotEmpty && comparison != Comparison.atLeast;
  }

  // 评分按数值计算，歌手与其他文本按规范化名称计算。
  bool matches(Track track) {
    if (!valid) return false;
    if (field == Field.rating) {
      final minimum = int.parse(value);
      return comparison == Comparison.atLeast
          ? track.rating >= minimum
          : track.rating == minimum;
    }
    final wanted = keyOf(value);
    for (final candidate in valuesOf(track, field)) {
      final normalized = keyOf(candidate);
      if (comparison == Comparison.equal
          ? normalized == wanted
          : normalized.contains(wanted))
        return true;
    }
    return false;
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
  bool matches(Track track) {
    if (folder.isNotEmpty && !path.isWithin(folder, track.file)) return false;
    for (final rule in criteria) {
      if (rule.matches(track) != matchAll) return !matchAll;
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
