// 文件名：sync_desktop.dart。功能：管理电脑端分享网络、扫码和设备授权。用途：为设置中心提供局域网同步入口。
import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:qr/qr.dart';
import 'desktop_settings.dart';
import 'sync_host.dart';
import 'sync_protocol.dart';

class DesktopSyncPanel extends StatefulWidget {
  final DesktopController desktop;
  // 共享服务由主窗口持有。
  const DesktopSyncPanel(this.desktop, {super.key});
  // 网卡列表和错误状态只属于当前面板。
  @override
  State<DesktopSyncPanel> createState() => _DesktopSyncState();
}

class _DesktopSyncState extends State<DesktopSyncPanel> {
  final addresses = <String>[];
  String? address, error;
  bool starting = false;
  Timer? timer;

  // 每次打开设置重新枚举网卡，避免在公网或所有地址上监听。
  @override
  void initState() {
    super.initState();
    interfaces();
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && widget.desktop.sharing != null) setState(() {});
    });
  }

  // 停止界面定时器，分享持续至明确停止或关闭播放器。
  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  // 展示局域网地址，多个网卡时可主动选择与手机同网段的地址。
  Future<void> interfaces() async {
    try {
      final networks = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      for (final net in networks) {
        for (final ip in net.addresses) {
          try {
            lanAddress(ip.address);
            addresses.add(ip.address);
          } on FormatException {
            continue;
          }
        }
      }
      address = addresses.firstOrNull;
      if (address == null) error = '请连接局域网后重新打开此页';
    } catch (_) {
      error = '读取网卡失败';
    }
    if (mounted) setState(() {});
  }

  // 验证索引空闲后方可出具快照，避免把暂时丢失的资源解释为删除。
  Future<void> start() async {
    final desktop = widget.desktop;
    final model = desktop.model;
    if (desktop.sharing != null) return;
    setState(() {
      starting = true;
      error = null;
    });
    final host = SyncHost(
      model.root,
      Directory(
        path.join(Platform.environment['LOCALAPPDATA']!, 'DIYListen', 'LAN'),
      ),
      () async {
        if (model.closed || model.writing || model.monitor.busy)
          throw StateError('正在更新曲库');
        await model.refresh();
        if (model.closed ||
            model.writing ||
            model.monitor.busy ||
            model.monitor.failures != 0 ||
            model.monitor.reconcile)
          throw StateError('曲库暂不可用');
      },
      desktop.refreshDevices,
    );
    desktop.sharing = host;
    try {
      await host.start(address!);
    } catch (failure) {
      host.close();
      if (desktop.sharing == host) desktop.sharing = null;
      error = '开启失败，请检查网络或端口。$failure';
    } finally {
      if (mounted) setState(() => starting = false);
      desktop.refreshDevices();
    }
  }

  // 分享打开时显示完整配对参数，二维码仅在配对窗口内有效。
  @override
  Widget build(BuildContext context) {
    final desktop = widget.desktop, host = desktop.sharing;
    final server = host?.server;
    final valid =
        host != null &&
        host.code.isNotEmpty &&
        host.failures < 5 &&
        host.expires.isAfter(DateTime.now());
    final endpoint = server == null
        ? ''
        : '${server.address.address}:${server.port}';
    return ListView(
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('局域网同步'),
          subtitle: Text(
            server == null ? '允许配对的手机读取当前曲库与歌单' : '正在共享 · $endpoint',
          ),
          value: server != null,
          onChanged:
              starting ||
                  host != null && server == null ||
                  address == null && server == null
              ? null
              : (enable) {
                  if (enable) {
                    start();
                  } else {
                    host?.close();
                    desktop.sharing = null;
                    desktop.refreshDevices();
                  }
                },
        ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (server == null) ...[
          DropdownButton<String>(
            isExpanded: true,
            value: address,
            hint: const Text('选择电脑的局域网地址'),
            items: [
              for (final ip in addresses)
                DropdownMenuItem(value: ip, child: Text(ip)),
            ],
            onChanged: starting
                ? null
                : (selected) => setState(() => address = selected),
          ),
          const Text(
            '请让手机和电脑连接同一路由器，开启后在手机首页点“局域网同步”。关闭设置后仍可连接，退出播放器或切换曲库会停止分享。',
          ),
        ] else if (host != null) ...[
          const Divider(),
          Row(
            children: [
              if (valid) ...[
                CustomPaint(
                  size: const Size.square(176),
                  painter: _PairCode(
                    'diylisten://pair/$endpoint/${host.fingerprint}/${host.code}',
                  ),
                ),
                const SizedBox(width: 18),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      valid ? '手机扫码配对' : '需要连接新手机时请刷新配对码',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (valid) ...[
                      const Text('手动配对时输入以下指纹和配对码'),
                      SelectableText(
                        host.fingerprint.substring(0, 16).toUpperCase(),
                      ),
                      SelectableText(
                        host.code,
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      Text(
                        '剩余${host.expires.difference(DateTime.now()).inSeconds}秒 · 仅可用一次',
                      ),
                    ],
                    TextButton.icon(
                      onPressed: host.renew,
                      icon: const Icon(Icons.refresh),
                      label: const Text('刷新配对码'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const Divider(),
          Text(
            '已配对设备（${host.devices.length}）',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final entry in host.devices.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.smartphone),
              title: Text(entry.value),
              subtitle: Text('设备编号 ${entry.key.substring(0, 8)}'),
              trailing: TextButton(
                onPressed: () => host.remember(entry.key, null),
                child: const Text('撤销授权'),
              ),
            ),
        ],
      ],
    );
  }
}

class _PairCode extends CustomPainter {
  final String uri;
  // 标准二维码包含地址、完整证书摘要和一次性码。
  _PairCode(this.uri);
  // 留足四模块静区，深色主题同样使用纯白底。
  @override
  void paint(Canvas canvas, Size size) {
    final qr = QrImage(
      QrCode.fromData(data: uri, errorCorrectLevel: QrErrorCorrectLevel.M),
    );
    final width = size.width / (qr.moduleCount + 8);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final ink = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (int y = 0; y < qr.moduleCount; y++) {
      for (int x = 0; x < qr.moduleCount; x++) {
        if (qr.isDark(y, x))
          canvas.drawRect(
            Rect.fromLTWH((x + 4) * width, (y + 4) * width, width, width),
            ink,
          );
      }
    }
  }

  // 仅在配对信息变化时刷新二维码。
  @override
  bool shouldRepaint(_PairCode oldDelegate) => uri != oldDelegate.uri;
}
