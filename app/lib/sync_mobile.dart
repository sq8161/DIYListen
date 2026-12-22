// 文件名：sync_mobile.dart。功能：扫码配对、选择差异、下载并提交曲库副本。用途：移动端首次同步及后续增量更新。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'sync_protocol.dart';
import 'sync_plan.dart';

const _channel = MethodChannel('diylisten/mobile');

// 在后台读取本地索引，不把原生连接对象传给界面线程。
SyncPlan _compare(({SyncRow manifest, String? root}) inputs) =>
    SyncPlan(inputs.manifest, inputs.root)..compare();

// 只对全新目录构造索引。原生端会在校验结束后才切换目录指针。
void _stage(({SyncPlan plan, String target, String cache}) inputs) =>
    inputs.plan.stage(inputs.target, inputs.cache);

// 传输字节和剩余空间使用相同单位。
String _size(int bytes) => bytes >= 1000000000
    ? '${(bytes / 1e9).toStringAsFixed(2)}GB'
    : bytes >= 1000000
    ? '${(bytes / 1e6).toStringAsFixed(1)}MB'
    : '${(bytes / 1000).ceil()}KB';

class MobileSync extends StatefulWidget {
  final String? root;
  final void Function(String) validate;
  // 手机已有曲库可按摘要升级，空库可直接拉取。
  const MobileSync(this.root, this.validate, {super.key});
  // 认证和下载只在此路由处于活动状态时执行。
  @override
  State<MobileSync> createState() => _MobileSyncState();
}

class _MobileSyncState extends State<MobileSync> {
  final host = TextEditingController(),
      pin = TextEditingController(),
      code = TextEditingController();
  Set<String> found = {};
  SyncClient? client;
  SyncPlan? plan;
  SyncRow? auth;
  Directory? home;
  List<String> history = [];
  bool busy = false,
      manual = false,
      aborted = false,
      downloading = false,
      finished = false;
  String? problem;
  String status = '';
  int received = 0, total = 0;
  // 应用私有凭证独立于可导出的曲库数据库。
  File get stateFile => File(path.join(home!.path, 'lan.json'));
  // 文件按摘要寻址，跨重试复用已传输的字节。
  Directory get cache => Directory(path.join(home!.path, 'lan-parts'));

  // 只发送设备发现广播，由用户决定何时读取远程清单。
  @override
  void initState() {
    super.initState();
    initialize();
  }

  // 关闭页面后不再保留网络会话。
  @override
  void dispose() {
    client?.close();
    host.dispose();
    pin.dispose();
    code.dispose();
    super.dispose();
  }

  // 恢复电脑身份和本地历史，网络变化后仍可手动修改地址。
  Future<void> initialize() async {
    try {
      home = Directory((await _channel.invokeMethod<String>('syncHome'))!);
      if (!mounted) return;
      if (stateFile.existsSync()) {
        final saved = jsonDecode(stateFile.readAsStringSync());
        auth = saved['auth'];
        history = List<String>.from(saved['history']);
        host.text = auth?['address'] ?? '';
      }
      setState(() {});
      await discover();
    } catch (_) {
      if (mounted) setState(() => problem = '读取配对信息失败，请重新扫码');
    }
  }

  // 凭证和最近十次操作一并原子写入，避免中断时损坏已有授权。
  void persist() {
    File('${stateFile.path}.new')
      ..writeAsStringSync(
        jsonEncode({'auth': auth, 'history': history.take(10).toList()}),
        flush: true,
      )
      ..renameSync(stateFile.path);
  }

  // 发现结果仅填入地址，身份仍以扫码或手动核对的指纹为准。
  Future<void> discover() async {
    try {
      final addresses = await discoverHosts();
      if (!mounted) return;
      setState(() {
        found = addresses;
        if (!busy && host.text.isEmpty && found.length == 1)
          host.text = found.single;
      });
    } catch (_) {
      /* 部分路由器禁止广播，仍可扫码。 */
    }
  }

  // 统一管理网络、索引和输入错误。中断后保留部分文件供续传。
  Future<void> run(String text, Future<void> Function() operation) async {
    if (busy || home == null) return;
    setState(() {
      busy = true;
      status = text;
      problem = null;
      aborted = false;
    });
    try {
      await operation();
    } catch (error) {
      if (!mounted) return;
      problem = aborted
          ? '已暂停，下次同步将继续传输'
          : error is HandshakeException
          ? '电脑证书不匹配，请核对指纹后重新配对'
          : error is SocketException
          ? '连接失败，请确认电脑已开启同步且处于同一局域网'
          : error is PlatformException
          ? error.message
          : error.toString();
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          downloading = false;
        });
    }
  }

  // 取消扫码不影响已配对的电脑。
  Future<void> scan() async {
    final raw = await _channel.invokeMethod<String>('scanPair');
    if (raw == null || !mounted) return;
    final uri = Uri.parse(raw);
    if (uri.scheme != 'diylisten' ||
        uri.host != 'pair' ||
        uri.pathSegments.length != 3 ||
        !validHash.hasMatch(uri.pathSegments[1]))
      throw const FormatException('请扫描DIYListen配对二维码');
    host.text = uri.pathSegments[0];
    pin.text = uri.pathSegments[1];
    code.text = uri.pathSegments[2];
    await connect(true);
  }

  // 已授权设备无需再次输入配对码，首次配对后始终使用完整证书指纹。
  Future<void> connect(bool pairing) async {
    plan = null;
    client?.close();
    final address = host.text.trim();
    if (pairing) {
      if (!RegExp(r'^\d{8}$').hasMatch(code.text.trim()))
        throw const FormatException('请输入8位配对码');
      final connection = client = SyncClient(
        address,
        pin.text.trim().toLowerCase(),
      );
      final paired = await connection.pair(
        code.text.trim(),
        await _channel.invokeMethod<String>('deviceName') ?? 'Android',
      );
      auth = paired;
      persist();
      manual = false;
      code.clear();
      connection.close();
    }
    final connection = client = SyncClient(
      address,
      auth!['pin'],
      auth!['token'],
    );
    final remote = await connection.manifest();
    if (remote['origin'] != auth!['origin']) throw StateError('电脑已切换曲库，请重新配对');
    auth!['address'] = connection.address;
    persist();
    plan = await compute(_compare, (manifest: remote, root: widget.root));
    received = 0;
  }

  // 删除须逐项勾选，并在提交前再次列出数量和部分曲名。
  Future<bool> approve(List<SyncChange> removals) async {
    if (removals.isEmpty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text('从手机移除${removals.length}个文件？'),
            scrollable: true,
            content: Text(
              '收藏和评分将保留在离线记录中。\n\n${removals.take(8).map((item) => item.name).join("\n")}${removals.length > 8 ? "\n…" : ""}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('确认移除'),
              ),
            ],
          ),
        ) ??
        false;
  }

  // 下载、校验及试读均在提交前完成。失败只丢弃暂存目录，保留旧库和断点。
  Future<void> apply() async {
    final selection = plan!;
    final removed = selection.changes
        .where((item) => item.action == '删除' && item.selected)
        .toList();
    if (!await approve(removed) || !mounted) return;
    cache.createSync();
    total = selection.remaining(cache);
    received = 0;
    final available = await _channel.invokeMethod<int>('space');
    if (available == null || available < total + 16 * 1024 * 1024)
      throw StateError('空间不足，请预留${_size(total + 16 * 1024 * 1024)}');
    final files = selection.downloads();
    setState(() => downloading = true);
    final ticker = Stopwatch()..start();
    int count = 0;
    for (final entry in files.entries) {
      if (aborted || !mounted) throw StateError('已暂停');
      status = '正在下载与校验 ${++count}/${files.length}';
      await client!.download(cache, entry.key, entry.value, (bytes) {
        received += bytes;
        if (mounted && ticker.elapsedMilliseconds > 120) {
          setState(() {});
          ticker.reset();
        }
      });
    }
    if (aborted || !mounted) throw StateError('已暂停');
    setState(() {
      downloading = false;
      status = '正在验证并切换曲库';
    });
    final target = (await _channel.invokeMethod<String>('stage'))!;
    try {
      await compute(_stage, (
        plan: selection,
        target: target,
        cache: cache.path,
      ));
      widget.validate(target);
      await _channel.invokeMethod<void>('commit', target);
    } catch (_) {
      if (widget.root != null) await compute(recoverSync, widget.root!);
      await _channel.invokeMethod<void>('discard');
      rethrow;
    }
    finished = true;
    history.insert(
      0,
      '${DateTime.now().toString().substring(0, 16)} · 传输${_size(received)} · 移除${removed.length}个文件',
    );
    // 清理失败不能把已经提交成功的同步报告为失败。
    try {
      persist();
    } on FileSystemException {
      /* 仍可使用已提交的曲库。 */
    }
    try {
      await cache.delete(recursive: true);
    } on FileSystemException {
      /* 已验证的缓存可在下次同步后回收。 */
    }
    if (mounted) Navigator.pop(context, true);
  }

  // 电脑连接区允许无相机设备通过地址、指纹和口令配对。
  Widget connection() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('在电脑的“设置中心 → 设备与同步”开启局域网同步。请连接同一Wi-Fi。'),
      const SizedBox(height: 16),
      if (auth != null && !manual) ...[
        TextField(
          controller: host,
          decoration: const InputDecoration(
            labelText: '电脑地址',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: () => run('正在核对曲库', () => connect(false)),
          icon: const Icon(Icons.sync),
          label: const Text('检查变化'),
        ),
      ],
      OutlinedButton.icon(
        onPressed: () => run('正在扫码配对', scan),
        icon: const Icon(Icons.qr_code_scanner),
        label: const Text('扫描电脑二维码'),
      ),
      TextButton(
        onPressed: () => setState(() => manual = !manual),
        child: Text(manual ? '收起手动配对' : '手动配对'),
      ),
      if (manual) ...[
        TextField(
          controller: host,
          decoration: const InputDecoration(labelText: '电脑地址（可省略端口）'),
        ),
        TextField(
          controller: pin,
          decoration: const InputDecoration(labelText: '电脑显示的16位证书指纹'),
        ),
        TextField(
          controller: code,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '8位配对码'),
        ),
        FilledButton(
          onPressed: () => run('正在配对并核对曲库', () => connect(true)),
          child: const Text('配对并检查'),
        ),
      ],
      Row(
        children: [
          const Expanded(child: Text('发现的电脑')),
          IconButton(
            onPressed: discover,
            tooltip: '重新查找',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      for (final address in found)
        ListTile(
          leading: const Icon(Icons.computer),
          title: Text(address),
          onTap: () => setState(() {
            host.text = address;
            manual = auth == null;
          }),
        ),
      if (history.isNotEmpty) ...[
        const Divider(),
        const Text('最近同步'),
        for (final record in history)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(record),
          ),
      ],
    ],
  );

  // 保留未勾选的旧资源。删除项始终从未选中开始，防止把电脑暂时离线当成清库。
  Widget preview(SyncPlan selection) {
    final matched = selection.changes
        .where((item) => item.action == '已匹配')
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '待传输 ${_size(selection.remaining(cache))}',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        Text('已匹配$matched个文件 · 保留手机收藏、评分和歌词校准'),
        const SizedBox(height: 12),
        for (final action in ['新增', '更新', '改名', '属性', '删除'])
          group(
            action,
            selection.changes.where((item) => item.action == action).toList(),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: selection.updateLists,
          onChanged: (value) => setState(() => selection.updateLists = value),
          title: const Text('更新电脑歌单和智能库，保留手机自建歌单'),
        ),
        const Text('切换曲库时会停止播放。同步期间请保持应用在前台。'),
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: () => run('正在准备文件', apply),
          icon: const Icon(Icons.sync),
          label: const Text('开始同步'),
        ),
        TextButton(
          onPressed: () => setState(() => plan = null),
          child: const Text('返回连接页'),
        ),
      ],
    );
  }

  // 展开后逐项选择，也可一次取消整类操作。
  Widget group(String action, List<SyncChange> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    final count = items.where((row) => row.selected).length;
    return ExpansionTile(
      key: PageStorageKey(action),
      tilePadding: EdgeInsets.zero,
      leading: Checkbox(
        value: count == 0
            ? false
            : count == items.length
            ? true
            : null,
        tristate: true,
        onChanged: (_) => setState(() {
          for (final row in items) {
            row.selected = count != items.length;
          }
        }),
      ),
      title: Text('$action  $count / ${items.length}'),
      children: [
        for (final row in items)
          CheckboxListTile(
            title: Text(row.name),
            subtitle: action == '改名' ? Text('原路径 ${row.old!['file']}') : null,
            value: row.selected,
            onChanged: (value) => setState(() => row.selected = value!),
          ),
      ],
    );
  }

  // 暂停只开放给下载阶段，切库期间阻止页面退出。
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy || finished,
    child: Scaffold(
      appBar: AppBar(title: const Text('局域网同步')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  problem!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (busy) ...[
              Text(status),
              const SizedBox(height: 16),
              LinearProgressIndicator(
                value: downloading && total > 0
                    ? (received / total).clamp(0, 1)
                    : null,
              ),
              if (downloading) ...[
                Text('${_size(received)} / ${_size(total)}'),
                TextButton(
                  onPressed: () {
                    aborted = true;
                    client?.close();
                  },
                  child: const Text('暂停传输'),
                ),
              ],
            ] else if (plan != null)
              preview(plan!)
            else
              connection(),
          ],
        ),
      ),
    ),
  );
}
