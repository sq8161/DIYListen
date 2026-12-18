// 文件名：catalog.dart。功能：扫描项目、读取标签并匹配资源。用途：供Flutter界面和离线样本测试共用。
import 'dart:io';
import 'dart:typed_data';
import 'tag_header.dart';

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
    if (manual == '') return (file: null, reason: '已解除');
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
      // 同名TXT作为制作素材，优先使用已经打轴的LRC，手动指定仍按原路径。
      if (found.any((file) => path.extension(file).toLowerCase() == '.lrc')) {
        found.removeWhere(
          (file) => path.extension(file).toLowerCase() == '.txt',
        );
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
  int rating = 0, bytes = 0;
  Set<String> overrides = {};
  String digest = '';
  Map<String, String> raw = {}, extra = {};
  // 按需获取扩展字段，用户修正优先于文件中的原始标签。
  String value(String key) => switch (key) {
    'title' => title,
    'artist' => artist,
    'album' => album,
    _ => extra[key] ?? raw[key] ?? '',
  };
  // 公开候选层级供绑定界面预览，重名时保留所有路径。
  Map<String, List<String>> get coverKeys => {
    '专辑': [album],
    '歌名': [title],
    '歌手': [artist],
    '合唱成员': artistsOf(artist),
  };
  // 使用属性推导歌词文件名，未改动歌名或歌手时允许文件名回退。
  Map<String, List<String>> get lyricKeys => {
    if (artist.isNotEmpty && title.isNotEmpty)
      '歌手与歌名': ['$artist-$title', '$title-$artist'],
    if (!tagsEdited) '文件同名': [path.basenameWithoutExtension(file)],
  };
  // 保留文件名以便音频标签漏掉现场版本时找到对应歌词。
  Track(this.file, this.title, this.artist, this.album);
  // 按专辑、歌曲、完整歌手、个人歌手逐层回退，合唱中多个个人封面不任意取第一个。
  Binding cover(ResourceIndex index) {
    final match = index.lookup(manualCover, coverKeys);
    if (manualCover == null && match.reason == '未匹配' && raw['art'] == '1')
      return (file: null, reason: '内嵌封面');
    return match;
  }

  // 手动取消绑定后不自动补回文件。
  Binding lyric(ResourceIndex index) => index.lookup(manualLyric, lyricKeys);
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
  'lyric': {'.lrc', '.txt'},
};

// 路径与标签分开处理，扫描器只为新增或修改的音频调用该函数。
Track readTrack(String root, String file, List<String> warnings) {
  final stem = path.basenameWithoutExtension(file);
  final split = stem.lastIndexOf('-');
  String title = split > 0 ? stem.substring(0, split).trim() : stem;
  String artist = split > 0 ? stem.substring(split + 1).trim() : '', album = '';
  final source = File(path.join(root, file));
  final raw = <String, String>{};
  try {
    final tags = readMetadata(source, getImage: false);
    if (tags.title?.trim().isNotEmpty == true) title = tags.title!.trim();
    if (tags.artist?.trim().isNotEmpty == true) artist = tags.artist!.trim();
    album = tags.album?.trim() ?? '';
    final ms = tags.duration?.inMilliseconds ?? 0;
    raw.addAll({
      'title': tags.title?.trim() ?? '',
      'artist': tags.artist?.trim() ?? '',
      'album': album,
      'albumArtist': tags.albumArtist?.trim() ?? '',
      'year': tags.year?.year.toString() ?? '',
      'genre': tags.genres.join('、'),
      'track': tags.trackNumber?.toString() ?? '',
      'disc': tags.discNumber?.toString() ?? '',
      'duration': '$ms',
      'sampleRate': '${tags.sampleRate ?? 0}',
      'bitrate': '${ms > 0 ? (source.lengthSync() * 8 / ms).round() : 0}',
    });
  } catch (error) {
    warnings.add('$file · $error');
  }

  final format = path.extension(file).toLowerCase();
  if (['.flac', '.mp3'].contains(format)) {
    try {
      final header = TagHeader(source, format);
      raw.addAll(header.values);
      raw['writable'] = '1';
      if (header.bits > 0) raw['bits'] = '${header.bits}';
      if (header.embedded) raw['art'] = '1';
      if (header.values.containsKey('title')) title = header.values['title']!;
      if (header.values.containsKey('artist'))
        artist = header.values['artist']!;
      if (header.values.containsKey('album')) album = header.values['album']!;
    } catch (error) {
      raw['writeError'] = error.toString();
    }
  }
  return Track(file, title, artist, album)..raw = raw;
}

// 仅在确实需要显示内嵌图片时调用，避免扫描时把整库图片读入内存。
Uint8List? readArtwork(String absolute) {
  try {
    final images = readMetadata(File(absolute), getImage: true).pictures;
    return images.firstOrNull?.bytes;
  } catch (_) {
    return null;
  }
}
