// 文件名：lyric_workshop.dart。功能：查找歌词、维护时间轴草稿和安全另存。用途：供单曲编辑和批量补词共用。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'lyrics.dart';

// 仅在用户使用联网功能时读取当前账号的手动代理配置。环境变量优先，不读取代理凭据。
Future<HttpClient> lyricClient() async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'DIYListen (https://github.com/sq8161/DIYListen)';
  if (Platform.isWindows &&
      HttpClient.findProxyFromEnvironment(Uri.https('lrclib.net')) ==
          'DIRECT') {
    try {
      final settings = await Process.run(
        path.join(Platform.environment['SystemRoot']!, 'System32', 'reg.exe'),
        [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
        ],
      );
      final output = settings.stdout as String;
      final proxy = RegExp(
        r'ProxyServer\s+REG_SZ\s+(?:[^\r\n]*?https=)?([\w.-]+:\d+)(?:;|\s|$)',
      ).firstMatch(output)?[1];
      if (proxy != null &&
          RegExp(r'ProxyEnable\s+REG_DWORD\s+0x1\b').hasMatch(output)) {
        client.findProxy = (_) => 'PROXY $proxy';
      }
    } on ProcessException {
      /* 系统禁用注册表工具时沿用Dart网络配置。 */
    }
  }
  return client;
}

class LyricMatch {
  final int id, seconds;
  final String title, artist, album, source;
  final bool synced;
  // 保留来源编号，便于用户对照不同录音版本。
  const LyricMatch(
    this.id,
    this.title,
    this.artist,
    this.album,
    this.seconds,
    this.source,
    this.synced,
  );

  // 先核对标题和时长，保留现场版等后缀，允许中英文艺名不一致的候选供人工确认。
  int score(Track song) {
    final gap = (seconds - durationOfSong(song) ~/ 1000).abs();
    return (keyOf(title) == keyOf(song.title) ? 50 : 0) +
        (artist.isNotEmpty && keyOf(artist) == keyOf(song.artist) ? 24 : 0) +
        (album.isNotEmpty && keyOf(album) == keyOf(song.album) ? 10 : 0) +
        (seconds == 0 || durationOfSong(song) == 0
            ? 0
            : gap <= 2
            ? 28
            : gap <= 6
            ? 8
            : -35) +
        (synced ? 5 : 0);
  }
}

// 部分音频标签不含时长，未知时不作为匹配依据。
int durationOfSong(Track song) => int.tryParse(song.raw['duration'] ?? '') ?? 0;

// 仅接受有正文的结果，跳过纯音乐及损坏记录，同一来源只保留一条。
List<LyricMatch> rankLyrics(List candidates, Track song) {
  final unique = <int, LyricMatch>{};
  for (final entry in candidates) {
    if (entry is! Map || entry['id'] is! int || entry['instrumental'] == true)
      continue;
    final timed = entry['syncedLyrics'], plain = entry['plainLyrics'];
    final synced = timed is String && timeTag.hasMatch(timed);
    final source = synced ? timed : plain;
    if (source is! String || source.trim().isEmpty || source.length > 200000)
      continue;
    final duration = entry['duration'];
    final match = LyricMatch(
      entry['id'],
      '${entry['trackName'] ?? ''}',
      '${entry['artistName'] ?? ''}',
      '${entry['albumName'] ?? ''}',
      duration is num ? duration.round() : 0,
      source,
      synced,
    );
    unique[match.id] = match;
  }
  return unique.values.toList()
    ..sort((a, b) => b.score(song).compareTo(a.score(song)));
}

class LyricSearch {
  HttpClient? _client;
  bool _closed = false;
  final _cache = <Uri, List>{};
  // 对话框退出时中断请求，不在磁盘保存网络检索历史。
  void close() {
    _closed = true;
    _client?.close(force: true);
  }

  // 超时和返回体上限防止异常响应拖住编辑器。
  Future<List> _query(String title, String artist) async {
    final uri = Uri.https('lrclib.net', '/api/search', {
      'track_name': title,
      if (artist.isNotEmpty) 'artist_name': artist,
    });
    if (_cache.containsKey(uri)) return _cache[uri]!;
    _client ??= await lyricClient();
    if (_closed) {
      close();
      throw StateError('检索已关闭');
    }
    final request = await _client!.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200)
      throw HttpException('LRCLIB返回${response.statusCode}，请稍后再试');
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 4000000)
        throw const FormatException('搜索结果过大');
      bytes.addAll(chunk);
    }
    final results = jsonDecode(utf8.decode(bytes));
    if (results is! List) throw const FormatException('歌词服务响应异常');
    if (_cache.length >= 24) _cache.remove(_cache.keys.first);
    return _cache[uri] = results;
  }

  // 按歌手查询无有效结果时再用歌名查询，处理艺名翻译导致的漏检。
  Future<List<LyricMatch>> find(Track song, String title, String artist) async {
    title = title.trim();
    artist = artist.trim();
    if (title.isEmpty) throw const FormatException('请输入歌名');
    const limit = Duration(seconds: 22);
    final hits = rankLyrics(await _query(title, artist).timeout(limit), song);
    if (artist.isEmpty || hits.isNotEmpty) return hits;
    return rankLyrics(await _query(title, '').timeout(limit), song);
  }
}

// 采用毫秒精度，避免反复编辑时丢失尾数。
String lyricClock(int ms) => ms < 0
    ? '待标记'
    : '${(ms ~/ 60000).toString().padLeft(2, "0")}:${(ms ~/ 1000 % 60).toString().padLeft(2, "0")}.${(ms % 1000).toString().padLeft(3, "0")}';

// 同时接受普通文本与LRC。混排时未标记的行仍保留，避免静默吞掉新插入的歌词。
List<LyricLine> draftLines(String source) {
  if (source.length > 200000) throw const FormatException('歌词文本过长');
  final raw = const LineSplitter()
      .convert(source.replaceFirst('\ufeff', ''))
      .map((s) => s.trim())
      .where(
        (s) =>
            s.isNotEmpty &&
            !RegExp(r'^\[[a-z]+:.*\]$', caseSensitive: false).hasMatch(s),
      )
      .toList();
  if (raw.length > 3000) throw const FormatException('请减少至3000行以内');
  final offset =
      RegExp(
        r'\[offset:[+-]?\d+\]',
        caseSensitive: false,
      ).firstMatch(source)?[0] ??
      '';
  final mixed = raw.any((s) => !timeTag.hasMatch(s));
  final lines = mixed
      ? [
          for (final s in raw)
            if (timeTag.hasMatch(s))
              ...parseLrc('$offset\n$s')
            else
              LyricLine(-1, s),
        ]
      : parseLrc(source);
  return lines.where((line) => line.text.trim().isNotEmpty).toList();
}

// 整行移动时保留字间距，时间越界在保存前统一检查。
LyricLine shiftLyric(LyricLine line, int start) => LyricLine(start, line.text, [
  for (final part in line.parts)
    (start: part.start + start - line.start, text: part.text),
]);

typedef DraftFrame = ({List<LyricLine> lines, int cursor, int? origin});

class LyricDraft {
  final List<DraftFrame> past = [], future = [];
  DraftFrame frame = (lines: [], cursor: 0, origin: null);
  // 给一次操作保留一个快照，拖动播放位置不会产生编辑记录。
  void replace(List<LyricLine> lines, {int cursor = 0, int? origin}) {
    if (past.length == 80) past.removeAt(0);
    past.add(frame);
    future.clear();
    frame = (lines: lines, cursor: cursor, origin: origin);
  }

  // 恢复候选来源与编辑位置，防止撤销后保存了错误的来源标记。
  void history(bool undo) {
    final stack = undo ? past : future;
    if (stack.isEmpty) return;
    (undo ? future : past).add(frame);
    frame = stack.removeLast();
  }

  // 选择待编辑行，仅移动光标。
  void select(int index) {
    frame = (lines: frame.lines, cursor: index, origin: frame.origin);
  }

  // 打轴前检查上一行，避免长按或回退播放产生逆序时间。
  void stamp(int ms, {bool advance = true}) {
    final index = frame.cursor, lines = frame.lines;
    if (index > 0 && lines[index - 1].start >= ms || ms < 0)
      throw const FormatException('时间必须晚于上一句');
    final copy = [...lines]..[index] = shiftLyric(lines[index], ms);
    replace(
      copy,
      cursor: advance && index + 1 < copy.length ? index + 1 : index,
      origin: frame.origin,
    );
  }
}

// 既可用于文本编辑框也可用于落盘，不将未打轴的行伪装成零秒。
String lyricText(List<LyricLine> lines, {bool enhanced = true}) => lines
    .map((line) {
      if (line.start < 0) return line.text;
      final body = enhanced && line.parts.isNotEmpty
          ? [
              for (final (index, part) in line.parts.indexed)
                '${index == 0 ? "" : "<${lyricClock(part.start)}>"}${part.text}',
            ].join()
          : line.text;
      return '[${lyricClock(line.start)}]$body';
    })
    .join('\n');

// 序列化前拒绝未完成、乱序或越界的时间，避免播放器跳错句。
String exportLyrics(DraftFrame frame, int duration, {bool enhanced = true}) {
  if (frame.lines.isEmpty) throw const FormatException('请先选择或粘贴歌词');
  int previous = -1;
  for (final (index, line) in frame.lines.indexed) {
    if (line.start < 0) throw FormatException('第${index + 1}行尚未打轴');
    if (line.start <= previous) throw FormatException('第${index + 1}行与上一行时间冲突');
    previous = line.start;
    if (enhanced) {
      for (final part in line.parts) {
        if (part.start < previous)
          throw FormatException('第${index + 1}行逐字时间冲突');
        previous = part.start;
      }
    }
    if (duration > 0 && previous > duration)
      throw FormatException('第${index + 1}行超出歌曲时长');
  }
  return '[by:DIYListen]\n${frame.origin == null ? "" : "[re:LRCLIB ${frame.origin}]\n"}${lyricText(frame.lines, enhanced: enhanced)}\n';
}

// 在曲库内排他创建新文件，重名时递增后缀，保存失败只清理本次创建的临时内容。
String saveLyricCopy(String root, Track song, String contents) {
  final folder = Directory(path.join(root, 'lyric'));
  if (FileSystemEntity.isLinkSync(folder.path)) throw StateError('歌词目录不能是链接');
  folder.createSync(recursive: true);
  final safe = '${song.artist}-${song.title}'.replaceAll(
    RegExp(r'[\\/:*?"<>|\x00-\x1f]'),
    '_',
  );
  final stem = String.fromCharCodes(safe.runes.take(90));
  for (int number = 1; number <= 999; number++) {
    final name = '$stem${number == 1 ? "" : " ($number)"}.lrc';
    final file = File(path.join(folder.path, name));
    try {
      file.createSync(exclusive: true);
    } on PathExistsException {
      continue;
    }
    try {
      file.writeAsStringSync(contents, flush: true);
    } catch (_) {
      file.deleteSync();
      rethrow;
    }
    return path.relative(file.path, from: root);
  }
  throw StateError('同名文件过多，请检查歌词目录');
}
