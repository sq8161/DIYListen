// 文件名：license_test.dart。功能：核查授权入口和离线许可材料。用途：避免升级或重新打包时遗漏声明。
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:diylisten/release_center.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// 分别验证源码材料及用户实际看到的许可入口，不需要联网或启动播放器。
void main() {
  test('项目许可证与GNU原文一致，第三方声明覆盖音频库和内置资源', verifyNotices);
  testWidgets('关于页能离线打开许可列表', openLicenses);
}

// 固定GNU原文摘要，避免意外替换许可条款，同时检查锁定版本和打包清单。
void verifyNotices() {
  final license = File('../LICENSE').readAsBytesSync();
  expect(
    sha256.convert(license).toString(),
    '3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986',
  );
  final notices = File('../THIRD_PARTY_NOTICES.md').readAsStringSync();
  final texts = File('../THIRD_PARTY_LICENSES.txt').readAsStringSync();
  for (final term in [
    'GPL-3.0-only',
    'libmpv-2.dll',
    'FFmpeg',
    'hls.js',
    'ICU',
  ]) {
    expect(notices, contains(term));
  }
  for (final term in [
    'GNU LESSER GENERAL PUBLIC LICENSE',
    'Independent JPEG Group',
    'Dailymotion',
    'media_kit_libs_windows_audio',
  ]) {
    expect(texts, contains(term));
  }
  expect(
    File('pubspec.yaml').readAsStringSync(),
    contains('version: $appVersion+'),
  );
  for (final filename in [
    'LICENSE',
    'THIRD_PARTY_NOTICES.md',
    'THIRD_PARTY_LICENSES.txt',
  ]) {
    expect(
      File('windows/CMakeLists.txt').readAsStringSync(),
      contains('/$filename"'),
    );
    expect(
      File('tool/build_msi.py').readAsStringSync(),
      contains('"$filename"'),
    );
  }
}

// 点击入口后检查实际路由，防止按钮可见但无法打开或返回。
Future<void> openLicenses(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(home: Scaffold(body: ReleaseCenter())),
  );
  final button = find.text('查看Flutter与依赖许可');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(find.byType(LicensePage), findsOneWidget);
  await tester.pageBack();
  await tester.pumpAndSettle();
  expect(button, findsOneWidget);
}
