// 文件名：sync_test.dart。功能：验证真实HTTPS配对与同步副本。用途：防止升级覆盖手机数据、误删及中断重传回归。
import 'dart:io';
import 'package:diylisten/mobile.dart';
import 'package:diylisten/smart_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:diylisten/library_store.dart';
import 'package:diylisten/sync_host.dart';
import 'package:diylisten/sync_plan.dart';
import 'package:diylisten/sync_protocol.dart';
import 'package:path/path.dart' as path;

// 构造隔离曲库，仅清理本次临时测试生成的文件。
void main() {
  test(
    '证书配对、续传、旧库匹配、增删改名和个人记录保护',
    roundTrip,
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

// 在Windows回环接口建立实际服务，让手机传输层完成每轮文件核对与索引更新。
Future<void> roundTrip() async {
  final base = Directory.systemTemp.createTempSync('DIYListen-LAN-');
  addTearDown(() => base.deleteSync(recursive: true));
  Directory folder(String name) =>
      Directory(path.join(base.path, name))..createSync();
  final source = folder('source');
  final cache = folder('lan-parts');
  final old = folder('old');
  for (final parent in [source, old]) {
    for (final kind in ['music', 'cover', 'lyric'])
      Directory(path.join(parent.path, kind)).createSync();
    File(
      path.join(parent.path, 'music', '测试.mp3'),
    ).writeAsBytesSync(List.generate(32000, (i) => i % 256));
    await scanIndex((root: parent.path, targets: <String>{}));
  }
  final local = LibraryStore(old.path);
  final id = local.snapshot().tracks.single.id;
  local.rate(id, 5);
  local.db.execute('INSERT INTO favorites VALUES(?,123)', [id]);
  local.db.execute('INSERT INTO lyric_offsets VALUES(?,-350)', [id]);
  // 自建列表与电脑歌单同名时也保持独立，首轮同步及歌曲改名后都按手机编号查找。
  final lists = PhoneLists(local);
  lists.save(PhoneList('手选', [id], []));
  lists.save(
    const PhoneList('高分收藏', [], [
      Criterion(Field.rating, Comparison.atLeast, '4'),
      Criterion(Field.favorite, Comparison.equal, 'yes'),
    ]),
  );
  expect(() => lists.save(PhoneList('手选', [id], [])), throwsStateError);
  local.close();
  final host = SyncHost(source.path, folder('credentials'), () async {
    await scanIndex((root: source.path, targets: <String>{}));
  }, () {});
  addTearDown(host.close);
  await host.start('127.0.0.1', port: 0);
  final address = '127.0.0.1:${host.server!.port}';
  final client = SyncClient(address, host.fingerprint);
  addTearDown(client.close);
  await expectLater(client.manifest(), throwsStateError);
  final code = host.code;
  await client.pair(code, 'Android');
  await expectLater(client.pair(code, 'Android'), throwsStateError);
  final first = SyncPlan(await client.manifest(), old.path)..compare();
  expect(first.downloads(), isEmpty);
  final one = folder('one');
  first.stage(one.path, cache.path);
  File(
    path.join(source.path, 'music', '测试.mp3'),
  ).renameSync(path.join(source.path, 'music', '改名.mp3'));
  final words = File(path.join(source.path, 'lyric', '改名.lrc'))
    ..writeAsStringSync('[00:01]示例歌词');
  final next = SyncPlan(await client.manifest(), one.path)..compare();
  expect(next.changes.any((change) => change.action == '改名'), isTrue);
  final hash = next.downloads().keys.single;
  File(
    path.join(cache.path, hash),
  ).writeAsBytesSync(words.readAsBytesSync().take(3).toList());
  int received = 0;
  await client.download(
    cache,
    hash,
    words.lengthSync(),
    (bytes) => received += bytes,
  );
  expect(received, words.lengthSync() - 3);
  final two = folder('two');
  next.stage(two.path, cache.path);
  final check = LibraryStore(two.path);
  expect(check.snapshot().tracks.single.rating, 5);
  expect(check.db.select('SELECT * FROM favorites').single['track_id'], id);
  expect(
    check.db.select('SELECT * FROM lyric_offsets').single['delay_ms'],
    -350,
  );
  check.close();
  final mobile = PhoneLibrary(two.path, await indexMobile(two.path));
  try {
    expect(mobile.group(2).single.id, id);
    expect(mobile.group(3).single.id, id);
    mobile.collections.like([id], false);
    expect(mobile.group(2), isEmpty);
    expect(mobile.group(3).single.id, id);
    mobile.collections.like([id], true);
    expect(
      mobile.local.save(
        PhoneList('手选改名', [id], [], id: mobile.local.entries.last.id),
      ),
      3,
    );
    mobile.local.remove(mobile.local.entries.last);
    expect(PhoneLists(mobile.store).entries.single.name, '高分收藏');
    expect(mobile.catalog.tracks.single.id, id);
  } finally {
    mobile.store.close();
  }
  words.deleteSync();
  final removed = SyncPlan(await client.manifest(), two.path)..compare();
  final deletion = removed.changes.singleWhere(
    (change) => change.action == '删除',
  );
  expect(deletion.selected, isFalse);
  deletion.selected = true;
  final three = folder('library-three');
  removed.stage(three.path, cache.path);
  expect(Directory(path.join(three.path, 'lyric')).listSync(), isEmpty);
  expect(Directory(path.join(two.path, 'lyric')).listSync(), hasLength(1));
  // 模拟文件已移动、目录指针尚未提交时进程退出，连续执行恢复也应保留原件。
  recoverSync(two.path);
  recoverSync(two.path);
  expect(Directory(path.join(two.path, 'music')).listSync(), hasLength(1));
  host.remember(host.devices.keys.single, null);
  await expectLater(client.manifest(), throwsStateError);
}
