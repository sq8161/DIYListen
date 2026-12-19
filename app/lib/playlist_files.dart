// 文件名：playlist_files.dart。功能：解析和生成UTF-8本地歌单。用途：只在当前曲库索引内解析路径，保留用户原有文件和歌曲顺序。
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'catalog.dart';

class PlaylistEntry {
  final String source;
  final List<Track> choices;
  Track? selected;
  // 完整路径可自动匹配，纯文件名候选由用户核对后选择。
  PlaylistEntry(this.source, this.choices, {this.selected});
}

class PlaylistPreview {
  final List<PlaylistEntry> entries;
  final int ignored;
  // 保留原始条目顺序，用户更改候选后重新计算去重结果。
  PlaylistPreview(this.entries, this.ignored);
  // 以歌曲ID去重并保留第一次出现的位置，避免导入后改变播放顺序。
  List<Track> get selected {
    final seen = <int>{};
    return [
      for (final entry in entries)
        if (entry.selected case final song?)
          if (seen.add(song.id)) song,
    ];
  }
}

// 统一斜杠及Windows大小写，只比较字符串，不访问歌单里指定的磁盘或网络地址。
String _pathKey(String value) =>
    path.normalize(value.replaceAll('\\', '/')).toLowerCase();

// 按歌单所在目录解析相对路径，并兼容以music开头的项目相对路径。路径冲突必须人工选曲。
PlaylistPreview parsePlaylist(
  String text,
  String source,
  String root,
  Iterable<Track> library,
) {
  final byPath = <String, Track>{};
  final byName = <String, List<Track>>{};
  for (final song in library) {
    byPath[_pathKey(path.absolute(root, song.file))] = song;
    byName
        .putIfAbsent(path.basename(song.file).toLowerCase(), () => [])
        .add(song);
  }
  final entries = <PlaylistEntry>[];
  int ignored = 0;
  for (final raw in const LineSplitter().convert(
    text.replaceFirst('\ufeff', ''),
  )) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (entries.length + ignored >= 50000)
      throw const FormatException('歌单超过5万条，请分批导入');
    var local = line.replaceAll('\\', '/');
    if (local.toLowerCase().startsWith('file:')) {
      try {
        final uri = Uri.parse(local);
        if (uri.host.isNotEmpty) throw const FormatException();
        local = uri
            .toFilePath(windows: Platform.isWindows)
            .replaceAll('\\', '/');
      } catch (_) {
        ignored++;
        continue;
      }
    }
    // 拒绝远程地址、UNC和非法字符，不按网址尾部误匹配同名文件。
    if (local.startsWith('//') ||
        local.contains('\x00') ||
        (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(local) &&
            !RegExp(r'^[a-zA-Z]:/').hasMatch(local))) {
      ignored++;
      continue;
    }
    final key = _pathKey(local);
    final absolute = path.isAbsolute(key) || path.windows.isAbsolute(key);
    final candidates = <Track>{
      if (byPath[absolute
              ? key
              : _pathKey(path.join(path.dirname(path.absolute(source)), key))]
          case final song?)
        song,
      if (!absolute && key.replaceAll('\\', '/').startsWith('music/'))
        if (byPath[_pathKey(path.join(path.absolute(root), key))]
            case final song?)
          song,
    };
    if (candidates.isNotEmpty) {
      entries.add(
        PlaylistEntry(
          line,
          candidates.toList(),
          selected: candidates.length == 1 ? candidates.single : null,
        ),
      );
    } else {
      entries.add(PlaylistEntry(line, byName[path.basename(key)] ?? const []));
    }
  }
  return PlaylistPreview(entries, ignored);
}

// 选择器仅提供本地M3U文件。限制读取体积，旧编码文件提示转存，避免中文路径乱码误配。
Future<String> readPlaylist(File file) async {
  if (!{'.m3u', '.m3u8'}.contains(path.extension(file.path).toLowerCase()))
    throw const FormatException('请选择M3U或M3U8文件');
  if (await file.length() > 8 * 1024 * 1024)
    throw const FormatException('歌单超过8MB，请分批导入');
  try {
    return await file.readAsString(encoding: utf8);
  } on FormatException {
    throw const FormatException('请先将歌单另存为UTF-8编码');
  }
}

// 输出标准扩展M3U，优先相对路径，跨盘时保留绝对路径。移除元数据换行以免生成额外条目。
String playlistText(String root, String folder, Iterable<Track> songs) {
  final output = StringBuffer('#EXTM3U\n');
  for (final song in songs) {
    final duration = int.tryParse(song.value('duration')) ?? 0;
    final label = [song.artist, song.title]
        .where((v) => v.isNotEmpty)
        .join(' - ')
        .replaceAll(RegExp(r'[\r\n\x00]'), ' ');
    final file = path.absolute(root, song.file);
    if (!path.isWithin(path.absolute(root, 'music'), path.normalize(file)) ||
        RegExp(r'[\r\n\x00]').hasMatch(file))
      throw const FormatException('曲目路径不在音乐目录内或含有换行');
    var relative = path
        .relative(file, from: path.absolute(folder))
        .replaceAll('\\', '/');
    if (relative.startsWith('#')) relative = './$relative';
    output.writeln('#EXTINF:${duration > 0 ? duration ~/ 1000 : -1},$label');
    output.writeln(relative);
  }
  return output.toString();
}

// 在用户所选文件夹内独占创建，重名自动递增，禁止覆盖已有文件。
Future<File> exportPlaylist(
  String root,
  String folder,
  String name,
  List<Track> songs,
) async {
  if (songs.isEmpty) throw const FormatException('当前歌单没有可导出的在线歌曲');
  final contents = utf8.encode(playlistText(root, folder, songs));
  if (songs.length > 50000 || contents.length > 8 * 1024 * 1024)
    throw const FormatException('歌单过大，请分批导出');
  final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  for (int index = 1; index <= 999; index++) {
    final suffix = index == 1 ? '' : ' ($index)';
    final file = File(path.join(folder, 'DIYListen - $safe$suffix.m3u8'));
    try {
      await file.create(exclusive: true);
    } on PathExistsException {
      continue;
    }
    try {
      await file.writeAsBytes(contents, flush: true);
      return file;
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }
  throw const FileSystemException('同名文件过多，请选择其他目录');
}
