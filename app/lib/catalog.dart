// 文件名：catalog.dart。功能：扫描项目、读取标签并匹配资源。用途：供Flutter界面和离线样本测试共用。
import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as path;

// 统一常见中英文符号及空白，保留版本标识，防止演唱会与录音室版本混用。
String keyOf(String text) => text
    .trim()
    .toLowerCase()
    .replaceAll('（', '(')
    .replaceAll('）', ')')
    .replaceAll(RegExp(r'\s*[-—–]\s*'), '-')
    .replaceAll(RegExp(r'\s*[,，、&＆/;；]\s*'), ',')
    .replaceAll(RegExp(r'\s+'), ' ');

// 识别合唱成员，歌手视图和通用封面回退沿用同一拆分规则。
List<String> artistsOf(String artist) => artist
    .split(RegExp(r'[,，、&＆/;；]'))
    .map(trimName)
    .where(hasName)
    .toSet()
    .toList();

// 仅清理首尾空白，不修改歌手名内部空格。
String trimName(String name) => name.trim();
// 排除空歌手，避免把缺失字段当作可匹配的名字。
bool hasName(String name) => name.isNotEmpty;

typedef Binding = ({String? file, String reason});
const unmatched = (file: null, reason: '未匹配');

// 每个名称可对应多个资源。命中冲突时停止回退，交由用户显式选择。
class ResourceIndex {
  final Map<String, List<String>> entries = {};
  final Set<String> files;
  // 用项目相对路径建立倒排索引，让每次重算只查找少量名称。
  ResourceIndex(this.files) {
    for (final file in files) {
      entries
          .putIfAbsent(keyOf(path.basenameWithoutExtension(file)), newBucket)
          .add(file);
    }
  }
  // 为同名的不同格式和子目录保留独立记录。
  static List<String> newBucket() => [];
  // 按层级匹配，保留失效手动选择的优先级，不悄悄替换用户的文件。
  Binding lookup(String? manual, Map<String, List<String>> levels) {
    if (manual != null)
      return files.contains(manual)
          ? (file: manual, reason: '手动')
          : (file: null, reason: '手动文件缺失');
    for (final level in levels.entries) {
      final found = <String>{};
      for (final name in level.value) {
        if (name.trim().isNotEmpty)
          found.addAll(entries[keyOf(name)] ?? const []);
      }
      if (found.length > 1) return (file: null, reason: '${level.key}重名，需手选');
      if (found.isNotEmpty) return (file: found.first, reason: level.key);
    }
    return unmatched;
  }
}

// 定义与界面解耦的歌曲信息，播放和绑定始终引用相对路径。
class Track {
  final String file;
  int id = 0;
  String title, artist, album;
  String? manualCover, manualLyric;
  bool tagsEdited = false;
  int rating = 0, plays = 0;
  // 保留文件名以便音频标签漏掉现场版本时找到对应歌词。
  Track(this.file, this.title, this.artist, this.album);
  // 按专辑、歌曲、完整歌手、个人歌手逐层回退，合唱中多个个人封面不任意取第一个。
  Binding cover(ResourceIndex index) => index.lookup(manualCover, {
    '专辑': [album],
    '歌名': [title],
    '歌手': [artist],
    '合唱成员': artistsOf(artist),
  });
  // 先使用已确认的属性，标签缺少版本信息时再比较完整音频文件名。
  Binding lyric(ResourceIndex index) => index.lookup(manualLyric, {
    if (artist.isNotEmpty && title.isNotEmpty)
      '歌手与歌名': ['$artist-$title', '$title-$artist'],
    if (!tagsEdited) '文件同名': [path.basenameWithoutExtension(file)],
  });
}

class Catalog {
  final List<Track> tracks;
  final ResourceIndex covers, lyrics;
  final List<String> warnings;
  // 将本次扫描结果一次交给界面，避免半完成的曲库打断播放。
  Catalog(this.tracks, this.covers, this.lyrics, this.warnings);
}

// 每个资源目录只接受本类扩展名，初始核对和实时监控共用此表。
const formats = {
  'music': {'.mp3', '.flac', '.ogg', '.m4a', '.wav', '.aac', '.opus'},
  'cover': {'.jpg', '.jpeg', '.webp', '.png'},
  'lyric': {'.lrc'},
};

// 路径与标签分开处理，扫描器只为新增或修改的音频调用该函数。
Track readTrack(String root, String file, List<String> warnings) {
  final stem = path.basenameWithoutExtension(file);
  final split = stem.lastIndexOf('-');
  String title = split > 0 ? stem.substring(0, split).trim() : stem;
  String artist = split > 0 ? stem.substring(split + 1).trim() : '', album = '';
  try {
    final tags = readMetadata(File(path.join(root, file)), getImage: false);
    if (tags.title?.trim().isNotEmpty == true) title = tags.title!.trim();
    if (tags.artist?.trim().isNotEmpty == true) artist = tags.artist!.trim();
    album = tags.album?.trim() ?? '';
  } catch (error) {
    warnings.add('$file · $error');
  }

  return Track(file, title, artist, album);
}
