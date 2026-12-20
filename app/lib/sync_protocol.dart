// 文件名：sync_protocol.dart。功能：发现局域网设备并通过HTTPS拉取清单和文件。用途：只与用户确认过证书的电脑通信。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

const discoveryPort = 39722;
const probe = 'DIYListen LAN 1';
final validId = RegExp(r'^[a-f0-9]{32}$');
final validHash = RegExp(r'^[a-f0-9]{64}$');

// 配对地址只接受本地IPv4文字地址，避免外部链接和重定向带出授权。
String lanAddress(String input) {
  final parts = input.trim().split(':');
  final ip = InternetAddress.tryParse(parts.first);
  final port = parts.length == 1 ? 39721 : int.tryParse(parts.last);
  if (parts.length > 2 ||
      ip == null ||
      ip.type != InternetAddressType.IPv4 ||
      port == null ||
      port < 1 ||
      port > 65535)
    throw const FormatException('请输入电脑显示的IPv4地址');
  final bytes = ip.rawAddress;
  if (!(ip.isLoopback ||
      bytes[0] == 10 ||
      bytes[0] == 192 && bytes[1] == 168 ||
      bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
      bytes[0] == 169 && bytes[1] == 254))
    throw const FormatException('仅支持局域网地址');
  return '${ip.address}:$port';
}

// 只在同步页主动查找，广播内容不含曲库名称和配对码。
Future<Set<String>> discoverHosts() async {
  final found = <String>{};
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  try {
    socket.broadcastEnabled = true;
    socket.listen((event) {
      final packet = socket.receive();
      if (packet == null) return;
      final reply = ascii.decode(packet.data, allowInvalid: true);
      if (reply.startsWith('$probe:')) {
        try {
          final address = lanAddress(reply.substring(probe.length + 1));
          if (address.startsWith('${packet.address.address}:'))
            found.add(address);
        } on FormatException {
          /* 忽略未知设备。 */
        }
      }
    }, onError: (Object _) {});
    for (var i = 0; i < 2; i++) {
      socket.send(
        ascii.encode(probe),
        InternetAddress('255.255.255.255'),
        discoveryPort,
      );
      await Future<void>.delayed(const Duration(milliseconds: 850));
    }
    return found;
  } finally {
    socket.close();
  }
}

class SyncClient {
  final String address;
  final String pin;
  String token;
  final http = HttpClient(context: SecurityContext(withTrustedRoots: false));
  // 扫码使用完整指纹，手动输入首次连接时用电脑显示的指纹前缀，配对后固定完整证书。
  SyncClient(String host, this.pin, [this.token = ''])
    : address = lanAddress(host) {
    if (!RegExp(r'^(?:[0-9a-f]{16}|[0-9a-f]{64})$').hasMatch(pin))
      throw const FormatException('请核对证书指纹');
    http.connectionTimeout = const Duration(seconds: 8);
    http.findProxy = (_) => 'DIRECT';
    http.badCertificateCallback = (cert, _, _) =>
        sha256.convert(cert.der).toString().startsWith(pin);
  }

  // 明确拒绝跳转。已撤销的授权必须重新配对。
  Future<HttpClientResponse> get(
    String action,
    Map<String, String> query, {
    String? code,
  }) async {
    final request = await http.getUrl(Uri.https(address, action, query));
    request.followRedirects = false;
    if (code != null) {
      request.headers.set('X-Pair', code);
    } else {
      request.headers.set('X-Device', token);
    }
    final reply = await request.close().timeout(const Duration(seconds: 90));
    if (reply.statusCode == 401) throw StateError('授权已撤销，请重新配对');
    if (reply.statusCode == 403) throw StateError('配对码错误或失效，请在电脑上刷新');
    if (reply.statusCode != 200 && reply.statusCode != 206)
      throw StateError('电脑曲库已变化或不可用，请刷新后重试');
    return reply;
  }

  // 限制控制报文大小，音频另走流式传输。
  Future<Map<String, dynamic>> read(HttpClientResponse response) async {
    final bytes = <int>[];
    await for (final block in response.timeout(const Duration(seconds: 25))) {
      if (bytes.length + block.length > 32 * 1024 * 1024)
        throw StateError('清单过大');
      bytes.addAll(block);
    }
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  // 配对只提交一次性口令，保存独立设备凭证和证书摘要。
  Future<Map<String, dynamic>> pair(String code, String name) async {
    final response = await get('/pair', {'device': name}, code: code);
    final auth = await read(response);
    token = auth['token'];
    return {
      ...auth,
      'address': address,
      'pin': sha256.convert(response.certificate!.der).toString(),
    };
  }

  // 每次根据当前两端清单比较，允许跨过任意多次电脑修改。
  Future<Map<String, dynamic>> manifest() async =>
      read(await get('/manifest', {}));

  // 部分下载按摘要隔离，续传必须核对服务端接受的字节范围，完整后再校验摘要。
  Future<File> download(
    Directory cache,
    String digest,
    int size,
    void Function(int) progress,
  ) async {
    if (!validHash.hasMatch(digest) || size < 0)
      throw const FormatException('无效文件');
    final file = File(path.join(cache.path, digest));
    final start = file.existsSync() ? file.lengthSync() : 0;
    if (start < size || !file.existsSync()) {
      final reply = await get('/file', {'sha': digest, 'start': '$start'});
      if (reply.contentLength != size - start ||
          start > 0 &&
              (reply.statusCode != 206 ||
                  reply.headers.value('Content-Range') !=
                      'bytes $start-${size - 1}/$size'))
        throw StateError('文件大小已变化');
      final output = await file.open(mode: FileMode.append);
      try {
        await for (final block in reply.timeout(const Duration(seconds: 25))) {
          await output.writeFrom(block);
          progress(block.length);
        }
        await output.flush();
      } finally {
        await output.close();
      }
    }
    if (file.lengthSync() != size) throw StateError('下载中断，请再次同步以续传');
    if ((await sha256.bind(file.openRead()).first).toString() != digest) {
      await file.delete();
      throw StateError('文件校验失败，请重新同步');
    }
    return file;
  }

  // 用户取消时中断网络请求，已写入的分块保留。
  void close() => http.close(force: true);
}
