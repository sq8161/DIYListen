// 文件名：resource_search.dart。功能：访问公开资源索引、转换简繁体并解析歌手别名。用途：为歌词和封面提供统一的检索与限速。
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'catalog.dart';

final _convert = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Int32 Function(
        Uint32,
        Uint32,
        Pointer<Utf16>,
        Int32,
        Pointer<Utf16>,
        Int32,
      ),
      int Function(int, int, Pointer<Utf16>, int, Pointer<Utf16>, int)
    >('LCMapStringW');

// 借助Windows本地语言映射处理中文异体，不影响原始音频标签。
String chinese(String value, {bool traditional = false}) {
  if (!Platform.isWindows ||
      value.isEmpty ||
      !RegExp(r'[\u3400-\u9fff]').hasMatch(value))
    return value;
  return using((arena) {
    final output = arena<Uint16>(value.length * 2 + 2).cast<Utf16>();
    final written = _convert(
      0x804,
      traditional ? 0x4000000 : 0x2000000,
      value.toNativeUtf16(allocator: arena),
      value.length,
      output,
      value.length * 2 + 2,
    );
    return written > 0 ? output.toDartString(length: written) : value;
  });
}

// 相似度用字符二元组衡量，版本后缀参与评分。
double similarity(String a, String b) {
  final first = keyOf(chinese(a)), second = keyOf(chinese(b));
  if (first.isEmpty || second.isEmpty) return 0;
  if (first == second) return 1;
  final left = {
    for (int i = 1; i < first.length; i++) first.substring(i - 1, i + 1),
  };
  final right = {
    for (int i = 1; i < second.length; i++) second.substring(i - 1, i + 1),
  };
  if (left.isEmpty || right.isEmpty) return 0;
  return 2 * left.intersection(right).length / (left.length + right.length);
}

// 限制网络响应和重定向，仅允许封面转向官方归档镜像。
Future<Uint8List> fetchResource(
  HttpClient client,
  Uri uri, {
  int limit = 3000000,
  int redirects = 0,
}) async {
  final request = await client.getUrl(uri);
  request.followRedirects = false;
  final response = await request.close();
  final location = response.headers.value('location');
  if (response.isRedirect && location != null && redirects > 0) {
    final next = uri.resolve(location);
    await response.drain<void>();
    if (next.scheme != 'https' ||
        next.userInfo.isNotEmpty ||
        next.port != 443 ||
        !(next.host == 'archive.org' ||
            next.host.endsWith('.archive.org') ||
            next.host == 'coverartarchive.org'))
      throw const FormatException('非预期的图片来源');
    return fetchResource(client, next, limit: limit, redirects: redirects - 1);
  }
  if (response.statusCode != 200) {
    await response.drain<void>();
    throw HttpException('${response.statusCode}', uri: uri);
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (bytes.length + chunk.length > limit)
      throw const FormatException('资源过大');
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

Future<void> _queue = Future.value();
final _entries = <Uri, List>{};

// 同进程共享MusicBrainz队列，每秒至多一次，忙碌时仅重试一次。
Future<List> musicQuery(HttpClient client, String kind, String query) async {
  final uri = Uri.https('musicbrainz.org', '/ws/2/$kind', {
    'query': query,
    'fmt': 'json',
    'limit': '8',
  });
  for (int attempt = 0; attempt < 2; attempt++) {
    if (_entries.containsKey(uri)) return _entries[uri]!;
    final wait = _queue;
    _queue = wait.then(
      (_) => Future<void>.delayed(const Duration(milliseconds: 1150)),
    );
    await wait;
    try {
      final response = jsonDecode(
        utf8.decode(
          await fetchResource(client, uri).timeout(const Duration(seconds: 12)),
        ),
      );
      final results = response['${kind}s'] as List;
      if (_entries.length >= 50) _entries.remove(_entries.keys.first);
      _entries[uri] = results;
      return results;
    } on HttpException catch (error) {
      if (error.message != '503' || attempt == 1) rethrow;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }
  return [];
}

// 仅把匹配到的同一音乐人名下的拉丁别名用于拓展，不内置任何用户样本。
Future<List<String>> artistNames(HttpClient client, String name) async {
  if (name.trim().isEmpty) return [];
  final rows = await musicQuery(client, 'artist', name);
  for (final row in rows) {
    final values = <String>{
      if (row['name'] is String) row['name'],
      for (final alias in row['aliases'] ?? [])
        if (alias['name'] is String) alias['name'],
    };
    if (values.any((v) => similarity(v, name) == 1))
      return values
          .where((v) => v != name && RegExp('[A-Za-z]').hasMatch(v))
          .take(20)
          .toList();
  }
  return [];
}

typedef AlbumHit = ({String id, String title, String artist});

// 按专辑名、曲名和歌手分别寻找发行版本，缺失图片的记录由调用方略过。
Future<List<AlbumHit>> albums(
  HttpClient client,
  String album,
  String title,
  String artist,
) async {
  final kind = album.trim().isEmpty ? 'recording' : 'release';
  final name = (kind == 'recording' ? title : album).trim().replaceAll('"', '');
  if (name.isEmpty) throw const FormatException('请输入歌名或专辑');
  final query = artist.isEmpty
      ? name
      : '$kind:"$name" AND artist:"${artist.replaceAll('"', '')}"';
  var rows = await musicQuery(client, kind, query);
  if (rows.isEmpty && query != name)
    rows = await musicQuery(client, kind, name);
  final unique = <String, AlbumHit>{};
  for (final row in rows) {
    final credits = (row['artist-credit'] as List? ?? [])
        .map((a) => a['name'] ?? a['artist']?['name'] ?? '')
        .join('、');
    for (final release in kind == 'release' ? [row] : row['releases'] ?? []) {
      final id = release['id'];
      if (id is! String || !RegExp(r'^[a-f0-9-]{36}$').hasMatch(id)) continue;
      unique[id] = (id: id, title: '${release['title']}', artist: credits);
    }
  }
  final hits = unique.values.toList();
  // 同名发行版优先展示歌手相符的记录。
  double rank(AlbumHit hit) =>
      similarity(hit.artist, artist) +
      (kind == 'release' ? similarity(hit.title, name) : 0);
  return hits..sort((a, b) => rank(b).compareTo(rank(a)));
}

// 固定使用归档的预览尺寸，用户保存时再按选定区域裁剪。
Future<Uint8List> albumPhoto(HttpClient client, String id) => fetchResource(
  client,
  Uri.https('coverartarchive.org', '/release/$id/front-500'),
  limit: 5000000,
  redirects: 5,
).timeout(const Duration(seconds: 14));
