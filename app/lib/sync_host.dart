// 文件名：sync_host.dart。功能：授权局域网设备并提供只读清单和断点下载。用途：Windows端按需分享当前曲库。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;
import 'project_storage.dart';
import 'sync_protocol.dart';

// 证书及授权摘要只留在电脑用户目录，避免随便携库一起导出。
class SyncHost {
  final String root;
  final Directory settings;
  final Future<void> Function() refresh;
  final void Function() changed;
  HttpServer? server;
  RawDatagramSocket? discovery;
  String fingerprint = '', code = '', library = '';
  DateTime expires = DateTime(0);
  int failures = 0;
  final _random = Random.secure();
  final devices = <String, String>{};
  Map<String, Map> resources = {};
  final transfers = <HttpResponse, String>{};
  bool closed = false;
  // 服务与正在打开的项目绑定，切库前关闭旧服务。
  SyncHost(this.root, this.settings, this.refresh, this.changed);

  // 调用系统证书库生成独立自签名身份，私钥不进入命令行或曲库。
  Future<SecurityContext> identity() async {
    await settings.create(recursive: true);
    final file = File(path.join(settings.path, 'server.json'));
    if (!file.existsSync()) {
      final result = await Process.run(
        path.join(
          Platform.environment['SystemRoot']!,
          'System32',
          'WindowsPowerShell',
          'v1.0',
          'powershell.exe',
        ),
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'''
$ErrorActionPreference="Stop"
$key=[Security.Cryptography.RSACng]::new(2048)
$request=[Security.Cryptography.X509Certificates.CertificateRequest]::new("CN=DIYListen",$key,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
$certificate=$request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1),[DateTimeOffset]::UtcNow.AddYears(10))
[Convert]::ToBase64String($certificate.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pfx,""))
[Convert]::ToBase64String($certificate.RawData)
''',
        ],
      );
      final rows = const LineSplitter().convert(
        (result.stdout as String).trim(),
      );
      if (result.exitCode != 0 || rows.length != 2)
        throw StateError('无法创建局域网证书，请检查系统Windows PowerShell');
      final draft = File('${file.path}.new');
      await draft.writeAsString(jsonEncode(rows), flush: true);
      await draft.rename(file.path);
    }
    final rows = jsonDecode(await file.readAsString());
    final pfx = base64Decode(rows[0]);
    fingerprint = sha256.convert(base64Decode(rows[1])).toString();
    return SecurityContext()
      ..useCertificateChainBytes(pfx, password: '')
      ..usePrivateKeyBytes(pfx, password: '');
  }

  // 生成一次性配对码。成功使用、过期或连续错误都使旧码失效。
  void renew() {
    code = _random.nextInt(100000000).toString().padLeft(8, '0');
    expires = DateTime.now().add(const Duration(minutes: 5));
    failures = 0;
    changed();
  }

  // 本机文件以随机曲库编号区分授权，不在广播中发送令牌或音乐信息。
  File get grants => File(path.join(settings.path, '$library.json'));

  // 启动HTTPS后再响应局域网发现，发现端口不可用时仍可扫码。
  Future<void> start(String address, {int port = 39721}) async {
    final tls = await identity();
    final db = openDatabaseFile(
      path.join(projectPath(root), 'DIYListen.sqlite3'),
    );
    try {
      db.execute(
        'CREATE TABLE IF NOT EXISTS sync_origin (id INTEGER PRIMARY KEY CHECK(id=1),uuid TEXT NOT NULL)',
      );
      db.execute(
        'INSERT OR IGNORE INTO sync_origin VALUES(1,lower(hex(randomblob(16))))',
      );
      library = db.select('SELECT uuid FROM sync_origin').single['uuid'];
      if (!validId.hasMatch(library)) throw StateError('曲库标识无效');
    } finally {
      db.dispose();
    }
    if (grants.existsSync())
      devices.addAll(
        Map<String, String>.from(jsonDecode(grants.readAsStringSync())),
      );
    if (closed) return;
    final bound = await HttpServer.bindSecure(address, port, tls);
    if (closed) {
      await bound.close(force: true);
      return;
    }
    server = bound;
    bound.listen(serve, onError: (Object _) {});
    renew();
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
      );
      if (closed) {
        socket.close();
        return;
      }
      discovery = socket;
      socket.listen((event) {
        final packet = socket.receive();
        if (packet != null &&
            packet.data.length == probe.length &&
            ascii.decode(packet.data, allowInvalid: true) == probe) {
          socket.send(
            utf8.encode('$probe:$address:${bound.port}'),
            packet.address,
            packet.port,
          );
        }
      }, onError: (Object _) {});
    } on SocketException {
      /* 手动输入和扫码仍可使用。 */
    }
  }

  // 原子替换设备授权文件，撤销时立即中断该设备正在传输的响应。
  void remember(String key, String? name) {
    final copy = {...devices};
    if (name == null) {
      copy.remove(key);
    } else {
      copy[key] = name;
    }
    File('${grants.path}.new')
      ..writeAsStringSync(jsonEncode(copy), flush: true)
      ..renameSync(grants.path);
    devices
      ..clear()
      ..addAll(copy);
    for (final entry in transfers.entries.toList()) {
      if (entry.value == key)
        unawaited(entry.key.close().catchError((_) => entry.key));
    }
    changed();
  }

  // 登录接口只接收一次性码。长期凭据使用安全随机数，设备列表只保存摘要。
  void pair(HttpRequest request) {
    final response = request.response;
    final name = request.uri.queryParameters['device'] ?? '安卓设备';
    if (code.isEmpty ||
        DateTime.now().isAfter(expires) ||
        failures >= 5 ||
        request.headers.value('X-Pair') != code) {
      failures++;
      response.statusCode = 403;
      return;
    }
    code = '';
    final token = base64Url.encode(
      List.generate(32, (_) => _random.nextInt(256)),
    );
    remember(
      sha256.convert(utf8.encode(token)).toString(),
      name.length <= 48 ? name : '安卓设备',
    );
    response.write(jsonEncode({'token': token, 'origin': library}));
  }

  // 下载地址只接受当前清单列出的摘要。响应前核对目录边界、大小和修改时间。
  Future<void> serve(HttpRequest request) async {
    final response = request.response;
    try {
      response.headers.contentType = ContentType.json;
      response.headers.set('Cache-Control', 'no-store');
      if (request.method != 'GET' || closed) {
        response.statusCode = 405;
        return;
      }
      if (request.uri.path == '/pair') {
        pair(request);
        return;
      }
      final key = sha256
          .convert(utf8.encode(request.headers.value('X-Device') ?? ''))
          .toString();
      if (!devices.containsKey(key)) {
        response.statusCode = 401;
        return;
      }
      transfers[response] = key;
      if (request.uri.path == '/manifest') {
        await refresh();
        if (closed || !devices.containsKey(key)) return;
        final result = await _snapshot(root, library);
        resources = {
          for (final item in result['files'] as List)
            item['digest'] as String: item as Map,
        };
        response.write(jsonEncode(result));
        return;
      }
      final row = resources[request.uri.queryParameters['sha']];
      if (request.uri.path != '/file' || row == null) {
        response.statusCode = 404;
        return;
      }
      final file = checkedFile(root, projectKey(row['file'], row['kind']));
      final stat = file.statSync();
      if (stat.size != row['bytes'] ||
          stat.modified.microsecondsSinceEpoch != row['modified']) {
        response.statusCode = 409;
        return;
      }
      final start =
          int.tryParse(request.uri.queryParameters['start'] ?? '0') ?? -1;
      if (start < 0 || start > stat.size) {
        response.statusCode = 416;
        return;
      }
      response.headers.contentType = ContentType.binary;
      response.contentLength = stat.size - start;
      if (start > 0) {
        response.statusCode = 206;
        response.headers.set(
          'Content-Range',
          'bytes $start-${stat.size - 1}/${stat.size}',
        );
      }
      await response.addStream(
        file
            .openRead(start)
            .takeWhile((_) => devices.containsKey(key) && !closed),
      );
    } catch (_) {
      try {
        response.statusCode = 409;
      } catch (_) {}
    } finally {
      transfers.remove(response);
      try {
        await response.close();
      } catch (_) {}
    }
  }

  // 停止分享时旧地址、配对码和活动连接一并失效。
  void close() {
    closed = true;
    discovery?.close();
    server?.close(force: true);
  }
}

// 顶层函数只传入字符串，避免闭包捕获服务器套接字和SQLite连接。
Future<Map<String, dynamic>> _snapshot(String root, String origin) =>
    Isolate.run(() => buildManifest(rootPath: root, origin: origin));

// 快照只包括三目录索引、歌单和必要的歌曲字段，不直接向设备发送数据库。
Map<String, dynamic> buildManifest({
  required String rootPath,
  required String origin,
}) {
  final db = openDatabaseFile(
    path.join(projectPath(rootPath), 'DIYListen.sqlite3'),
  );
  try {
    db.execute('BEGIN IMMEDIATE');
    if (db.select('SELECT uuid FROM sync_origin').single['uuid'] != origin)
      throw StateError('曲库已切换');
    db.execute(
      'CREATE TABLE IF NOT EXISTS sync_keys(id INTEGER PRIMARY KEY REFERENCES media(id) ON DELETE CASCADE,uuid TEXT UNIQUE NOT NULL)',
    );
    db.execute(
      'INSERT OR IGNORE INTO sync_keys SELECT id,lower(hex(randomblob(16))) FROM media WHERE present=1',
    );
    // 导出前再次核对源文件，目录缺失或索引过期时整次中止。
    final files = <Map<String, dynamic>>[];
    for (final entry in db.select(
      """SELECT m.*,k.uuid,p.title AS customTitle,p.artist AS customArtist,p.album AS customAlbum,p.cover,p.lyric,p.rating,d.raw,d.edits,f.liked_ms,l.delay_ms FROM media m JOIN sync_keys k ON k.id=m.id LEFT JOIN preferences p ON p.track_id=m.id LEFT JOIN song_details d ON d.track_id=m.id LEFT JOIN favorites f ON f.track_id=m.id LEFT JOIN lyric_offsets l ON l.track_id=m.id WHERE m.present=1 ORDER BY m.file""",
    )) {
      final item = Map<String, dynamic>.from(entry);
      final stat = checkedFile(rootPath, item['file']).statSync();
      if (stat.size != item['bytes'] ||
          stat.modified.microsecondsSinceEpoch != item['modified'])
        throw StateError('请刷新媒体库');
      item['file'] = projectKey(item['file'], item['kind'], separator: '/');
      files.add(item);
    }
    if (!files.any((entry) => entry['kind'] == 'music'))
      throw StateError('空曲库禁止同步');
    final result = <String, dynamic>{
      'protocol': 1,
      'origin': origin,
      'files': files,
      for (final table in ['playlists', 'playlist_items', 'smart_libraries'])
        table: db
            .select('SELECT * FROM $table')
            .map((r) => Map<String, dynamic>.from(r))
            .toList(),
    };
    db.execute('COMMIT');
    return result;
  } finally {
    db.dispose();
  }
}
