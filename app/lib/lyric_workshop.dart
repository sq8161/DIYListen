// 文件名：lyric_workshop.dart。功能：查找歌词、维护时间轴草稿和安全另存。用途：供单曲编辑和批量补词共用。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'lyrics.dart';
import 'resource_search.dart';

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

  // 来源和精度分别显示，避免把纯文本误作逐句同步。
  String get provider => id < 0 ? 'lyrics.ovh' : 'LRCLIB';
  // 增强LRC包含行内的字词时间。
  String get precision => !synced
      ? '文本'
      : RegExp(r'\S[<\[]\d+:\d+').hasMatch(source)
      ? '逐字'
      : '同步';
  // 先核对标题和时长，保留现场版等后缀，允许中英文艺名不一致的候选供人工确认。
  int score(Track song, [List<String> aliases = const []]) {
    final gap = (seconds - durationOfSong(song) ~/ 1000).abs();
    return (similarity(title, song.title) * 50).round() +
        (artist.isNotEmpty &&
                [song.artist, ...aliases].any((v) => similarity(artist, v) == 1)
            ? 24
            : 0) +
        (album.isNotEmpty && similarity(album, song.album) == 1 ? 10 : 0) +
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
  final warnings = <String>{};
  List<String> aliases = [];
  final learned = <String, List<String>>{};
  final _cache = <Uri, List>{};
  // 对话框退出时中断请求，不在磁盘保存网络检索历史。
  void close() {
    _closed = true;
    _client?.close(force: true);
  }

  // 超时和返回体上限防止异常响应拖住编辑器。
  Future<List> _query(String title, String artist, {bool fuzzy = false}) async {
    final uri = Uri.https('lrclib.net', '/api/search', {
      (fuzzy ? 'q' : 'track_name'): title,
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

  // 对未知艺名先尝试查找同一音乐人的英文别名。失败时保留其他来源。
  Future<List<String>> _aliases(String artist) async {
    if (artist.isEmpty || !RegExp(r'[\u3400-\u9fff]').hasMatch(artist))
      return [];
    try {
      return learned[artist] ??= await artistNames(
        _client!,
        artist,
      ).timeout(const Duration(seconds: 9));
    } catch (_) {
      warnings.add('别名查询失败');
      return [];
    }
  }

  // 某个来源超时或缺词不影响其余候选。显式搜索才会发送元数据。
  Future<List<LyricMatch>> find(Track song, String title, String artist) async {
    warnings.clear();
    title = title.trim();
    artist = artist.trim();
    if (title.isEmpty) throw const FormatException('请输入歌名');
    _client ??= await lyricClient();
    if (_closed) {
      close();
      throw StateError('查询已取消');
    }
    final hits = <int, LyricMatch>{};
    // 依次放宽搜索条件，避免精确命中后仍进行多次网络请求。
    Future<void> synced() async {
      final stripped = title.replaceAll(RegExp(r'[\(（【].*?[\)）】]'), '').trim();
      final other = chinese(title, traditional: true);
      try {
        for (final (keyword, singer, fuzzy) in <(String, String, bool)>{
          (title, artist, false),
          (title, '', false),
          (other == title ? chinese(title) : other, '', false),
          (stripped.isEmpty ? title : stripped, '', true),
        }) {
          if (_closed) return;
          final list = await _query(
            keyword,
            singer,
            fuzzy: fuzzy,
          ).timeout(const Duration(seconds: 12));
          for (final hit in rankLyrics(list, song)) {
            hits[hit.id] = hit;
          }
          if (hits.values.any(
            (h) => similarity(h.title, title) == 1 && h.synced,
          ))
            break;
        }
      } catch (_) {
        warnings.add('LRCLIB不可用');
      }
    }

    // 第二来源提供纯文本，编号使用负值以免与LRCLIB记录冲突。
    Future<void> plain(String singer) async {
      if (singer.isEmpty || _closed) return;
      try {
        final uri = Uri(
          scheme: 'https',
          host: 'api.lyrics.ovh',
          pathSegments: ['v1', singer, title],
        );
        final bytes = await fetchResource(
          _client!,
          uri,
          limit: 800000,
        ).timeout(const Duration(seconds: 12));
        final body = jsonDecode(utf8.decode(bytes))['lyrics'];
        if (body is String && body.trim().isNotEmpty && body.length < 200000) {
          hits[-1] = LyricMatch(-1, title, singer, '', 0, body.trim(), false);
        }
      } on HttpException catch (e) {
        if (e.message != '404') warnings.add('lyrics.ovh不可用');
      } catch (_) {
        warnings.add('lyrics.ovh不可用');
      }
    }

    await Future.wait([
      synced(),
      plain(artist),
      _aliases(artist).then((v) {
        aliases = v;
      }),
    ]);
    if (hits.isEmpty &&
        aliases.isNotEmpty &&
        !warnings.contains('lyrics.ovh不可用'))
      await plain(aliases.first);
    final result = hits.values.toList()
      ..sort(
        (a, b) => b.score(song, aliases).compareTo(a.score(song, aliases)),
      );
    if (result.isEmpty && warnings.isNotEmpty && warnings.contains('LRCLIB不可用'))
      throw const FormatException('搜索源不可用，请稍后重试');
    final seen = <String>{};
    return result
        .where(
          (hit) => seen.add(hit.source.trim().replaceAll(RegExp(r'\s+'), ' ')),
        )
        .toList();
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
LyricLine shiftLyric(LyricLine line, int start) => LyricLine(
  start,
  line.text,
  [
    for (final part in line.parts)
      (start: part.start + start - line.start, text: part.text),
  ],
  line.end == null ? null : line.end! + start - line.start,
  line.estimated,
  line.timed || start >= 0,
);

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

// 文件中的时间标签必须非负。统一加回最早一行所需的时间，并用一个offset抵消，避免反复另存造成漂移。
int _leadIn(List<LyricLine> lines) => lines.fold<int>(
  0,
  (lead, line) => line.timed && -line.start > lead ? -line.start : lead,
);

// 既可用于文本编辑框也可用于落盘，不将未打轴的行伪装成零秒。
String lyricText(List<LyricLine> lines, {bool enhanced = true}) {
  final lead = _leadIn(lines);
  final body = lines
      .map((line) {
        if (!line.timed) return line.text;
        final body = enhanced && line.parts.isNotEmpty
            ? [
                for (final (index, part) in line.parts.indexed)
                  '${index == 0 ? "" : "<${lyricClock(part.start + lead)}>"}${part.text}',
              ].join()
            : line.text;
        return '[${lyricClock(line.start + lead)}]$body';
      })
      .join('\n');
  return lead == 0 ? body : '[offset:$lead]\n$body';
}

// 序列化前拒绝未完成、乱序或越界的时间，避免播放器跳错句。
String exportLyrics(DraftFrame frame, int duration, {bool enhanced = true}) {
  if (frame.lines.isEmpty) throw const FormatException('请先选择或粘贴歌词');
  final lead = _leadIn(frame.lines);
  int previous = -lead - 1;
  for (final (index, line) in frame.lines.indexed) {
    if (!line.timed) throw FormatException('第${index + 1}行尚未打轴');
    if (line.start <= previous) throw FormatException('第${index + 1}行与上一行时间冲突');
    previous = line.start;
    if (enhanced) {
      for (final part in line.parts) {
        if (part.start < previous)
          throw FormatException('第${index + 1}行逐字时间冲突');
        previous = part.start;
      }
    }
    if (line.end != null) {
      if (line.end! <= previous ||
          (duration > 0 && line.end! > duration) ||
          (index + 1 < frame.lines.length &&
              line.end! > frame.lines[index + 1].start))
        throw FormatException('第${index + 1}行结束时间冲突');
    }
    if (duration > 0 && previous > duration)
      throw FormatException('第${index + 1}行超出歌曲时长');
  }
  final extras = [
    for (final (i, line) in frame.lines.indexed)
      if (line.end != null || line.estimated)
        '[dl:$i,${line.end == null ? 0 : line.end! + lead},${line.estimated ? 1 : 0}]\n',
  ].join();
  return '${extras}[by:DIYListen]\n${frame.origin == null
      ? ""
      : frame.origin! < 0
      ? "[re:lyrics.ovh]\n"
      : "[re:LRCLIB ${frame.origin}]\n"}${lyricText(frame.lines, enhanced: enhanced)}\n';
}

// 在曲库内排他创建新文件，重名时递增后缀，保存失败只清理本次创建的临时内容。
String saveLyricCopy(String root, Track song, String contents) =>
    saveResourceCopy(root, song, utf8.encode(contents), false);
// 歌词与封面共用排他创建逻辑，文件类型和目录都由应用固定。
String saveResourceCopy(
  String root,
  Track song,
  List<int> contents,
  bool image,
) {
  final folder = Directory(path.join(root, image ? 'cover' : 'lyric'));
  if (FileSystemEntity.isLinkSync(folder.path)) throw StateError('资源目录不能是链接');
  folder.createSync(recursive: true);
  final safe =
      (image
              ? '${song.artist}-${song.title}-${song.id}'
              : '${song.artist}-${song.title}')
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
  final stem = String.fromCharCodes(safe.runes.take(90));
  for (int number = 1; number <= 999; number++) {
    final name =
        '$stem${number == 1 ? "" : " ($number)"}.${image ? "png" : "lrc"}';
    final file = File(path.join(folder.path, name));
    try {
      file.createSync(exclusive: true);
    } on PathExistsException {
      continue;
    }
    try {
      file.writeAsBytesSync(contents, flush: true);
    } catch (_) {
      file.deleteSync();
      rethrow;
    }
    return path.relative(file.path, from: root);
  }
  throw StateError('同名文件过多，请检查资源目录');
}
