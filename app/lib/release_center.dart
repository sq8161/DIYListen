// 文件名：release_center.dart。功能：查询GitHub正式版并展示更新状态。用途：用户手动检查新版本，无需提交任何项目内容。
import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'brand.dart';
import 'desktop_settings.dart';

const appVersion = '2.0.1';

// 只接受三段数字的正式标签，按数值比较，避免把次版本10排在9之前。
bool isNewer(String candidate, String installed) {
  final pattern = RegExp(r'^v?([0-9]{1,8})\.([0-9]{1,8})\.([0-9]{1,8})$');
  final latest = pattern.firstMatch(candidate);
  final current = pattern.firstMatch(installed);
  if (latest == null || current == null) throw const FormatException('版本格式不正确');
  for (int index = 1; index <= 3; index++) {
    final difference = int.parse(latest[index]!) - int.parse(current[index]!);
    if (difference != 0) return difference > 0;
  }
  return false;
}

// 只接受当前仓库正式版入口的标准标签地址，不跟随跳转或解析网页脚本。
String releaseRedirect(String? location) {
  final match = RegExp(
    r'^https://github\.com/sq8161/DIYListen/releases/tag/(v[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8})$',
  ).firstMatch(location ?? '');
  if (match == null) throw const FormatException('发布页未返回有效的正式版本');
  return match[1]!;
}

// 响应只用于取得版本号，忽略下载链接和富文本。网络失败不阻塞播放器。
Future<String> latestVersion() async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 6)
    ..userAgent = 'DIYListen/$appVersion';
  // 为连接和读取共用总超时时间，关闭客户端以中止未完成的请求。
  Future<String> requestRelease() async {
    final request = await client.getUrl(
      Uri.https('api.github.com', '/repos/sq8161/DIYListen/releases/latest'),
    );
    request.followRedirects = false;
    final response = await request.close();
    // 公共网络共用匿名查询额度。限流时只请求正式发布页的响应头，不发送凭据。
    if (response.statusCode == 429 ||
        (response.statusCode == 403 &&
            response.headers.value('x-ratelimit-remaining') == '0')) {
      await response.drain<void>();
      final page = await client.headUrl(
        Uri.https('github.com', '/sq8161/DIYListen/releases/latest'),
      );
      page.followRedirects = false;
      final redirect = await page.close();
      if (redirect.statusCode == 302)
        return releaseRedirect(
          redirect.headers.value(HttpHeaders.locationHeader),
        );
      throw HttpException('GitHub发布页返回${redirect.statusCode}');
    }
    if (response.statusCode != 200)
      throw HttpException('GitHub返回${response.statusCode}');
    final release = jsonDecode(await response.transform(utf8.decoder).join());
    if (release is! Map ||
        release['draft'] != false ||
        release['prerelease'] != false ||
        release['tag_name'] is! String) {
      throw const FormatException('未找到正式版本');
    }
    return release['tag_name'] as String;
  }

  try {
    return await requestRelease().timeout(const Duration(seconds: 12));
  } finally {
    client.close(force: true);
  }
}

class ReleaseCenter extends StatefulWidget {
  // 仅在用户操作后检查，打开设置不触发联网。
  const ReleaseCenter({super.key});
  // 当前检查状态独立于播放器的高频通知。
  @override
  State<ReleaseCenter> createState() => _ReleaseCenterState();
}

class _ReleaseCenterState extends State<ReleaseCenter> {
  bool waiting = false;
  String notice = '手动查询GitHub正式版，不会自动下载安装。';

  // 在弹窗关闭或切换页面后丢弃迟到的网络结果。
  Future<void> check() async {
    setState(() {
      waiting = true;
      notice = '正在连接GitHub…';
    });
    String result;
    try {
      final tag = await latestVersion();
      result = isNewer(tag, appVersion)
          ? '发现新版本$tag，请前往发布页下载。'
          : '没有更新的正式版。GitHub当前版本为$tag。';
    } catch (_) {
      result = '检查未完成，请检查网络或稍后重试。也可以直接查看发布页。';
    }
    if (mounted)
      setState(() {
        waiting = false;
        notice = result;
      });
  }

  // 交给默认浏览器显示固定仓库的发布页，系统无法打开时提供可复制的地址。
  Future<void> openRelease() async {
    try {
      if (await DesktopController.channel.invokeMethod<bool>('releases') ==
          true)
        return;
    } catch (_) {
      /* 下方提供手动访问方式。 */
    }
    if (mounted) setState(() => notice = '请在浏览器中打开下方地址。');
  }

  // 更新提示和手动下载入口始终同页显示，离线也能看到版本号。
  @override
  Widget build(BuildContext context) => ListView(
    children: [
      const SizedBox(height: 24),
      Center(child: listenMark(76)),
      const SizedBox(height: 16),
      const Center(
        child: Text(
          'DIYListen v$appVersion',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
      ),
      const SizedBox(height: 14),
      const Center(child: Text('© 2026 sq8161 · GPL-3.0-only · 不提供担保')),
      const SizedBox(height: 8),
      const SelectableText(
        '使用Flutter、media_kit及libmpv，含FFmpeg（LGPL-3.0-or-later）。\n'
        '可在程序目录查看LICENSE和THIRD_PARTY_NOTICES.md。\n'
        '源码与构建材料见对应版本的发布页。',
        textAlign: TextAlign.center,
      ),
      Center(
        child: TextButton.icon(
          onPressed: () => showLicensePage(
            context: context,
            applicationName: 'DIYListen',
            applicationVersion: appVersion,
            applicationLegalese: '© 2026 sq8161 · GPL-3.0-only',
          ),
          icon: const Icon(Icons.description_outlined),
          label: const Text('查看Flutter与依赖许可'),
        ),
      ),
      const SizedBox(height: 12),
      Center(child: Text(notice, textAlign: TextAlign.center)),
      const SizedBox(height: 18),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 12,
        runSpacing: 10,
        children: [
          FilledButton.icon(
            onPressed: waiting ? null : check,
            icon: const Icon(Icons.refresh),
            label: const Text('检查更新'),
          ),
          OutlinedButton.icon(
            onPressed: openRelease,
            icon: const Icon(Icons.open_in_new),
            label: const Text('查看发布页'),
          ),
        ],
      ),
      const SizedBox(height: 20),
      const SelectableText(
        'https://github.com/sq8161/DIYListen/releases/latest',
        textAlign: TextAlign.center,
      ),
    ],
  );
}
