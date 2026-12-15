// 文件名：tag_write.dart。功能：预检、备份、验证并替换歌曲标签。用途：在后台隔离区完成批量写回，失败时回退已提交的文件。
import 'dart:ffi';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;
import 'tag_header.dart';

typedef TagChange = ({String file, String digest, Map<String, String> patch});
typedef PreparedTag = ({
  TagChange change,
  File source,
  File backup,
  File staged,
  String updated,
});
typedef WriteBatch = ({String root, List<TagChange> changes});

// 对完整文件或标签后的音频区做流式校验，内存占用与音频长度无关。
Future<String> fileDigest(File file, [int start = 0]) async =>
    (await sha256.bind(file.openRead(start)).first).toString();

// 不信任项目数据库中的路径，逐层拒绝软链接、越界路径和非音频文件。
File checkedMusic(String root, String relative) {
  final parts = path.split(relative);
  if (parts.length < 2 ||
      parts.first != 'music' ||
      parts.contains('..') ||
      relative.contains(':') ||
      !['.mp3', '.flac'].contains(path.extension(relative).toLowerCase())) {
    throw FileSystemException('只能写回music中的MP3或FLAC', relative);
  }
  var target = root;
  for (final part in parts) {
    target = path.join(target, part);
    if (FileSystemEntity.isLinkSync(target))
      throw FileSystemException('不能写入链接', relative);
  }
  final file = File(target);
  if (!path.isWithin(
    Directory(root).resolveSymbolicLinksSync(),
    file.resolveSymbolicLinksSync(),
  ))
    throw FileSystemException('文件超出项目', relative);
  return file;
}

// 同一卷上使用系统替换操作，禁止先删除原件。只读和占用错误交给系统拒绝。
void replaceAudio(File staged, File target) {
  if (!Platform.isWindows) {
    staged.renameSync(target.path);
    return;
  }
  final kernel = DynamicLibrary.open('kernel32.dll');
  final move = kernel
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
        int Function(Pointer<Utf16>, Pointer<Utf16>, int)
      >('MoveFileExW');
  using((arena) {
    final from = staged.path.toNativeUtf16(allocator: arena),
        to = target.path.toNativeUtf16(allocator: arena);
    if (move(from, to, 9) == 0)
      throw FileSystemException('替换失败，请检查只读属性、文件占用和写入权限', target.path);
  });
}

// 将备份中的音频原样接到新标签之后，再从工作副本重新读回每个修改项。
Future<PreparedTag> prepareTag(
  String root,
  Directory backupRoot,
  TagChange change,
) async {
  final source = checkedMusic(root, change.file);
  final format = path.extension(change.file).toLowerCase();
  final backup = File(path.join(backupRoot.path, change.file));
  await backup.parent.create(recursive: true);
  await source.copy(backup.path);
  if (await fileDigest(backup) != change.digest)
    throw FileSystemException('文件已发生变化，请刷新后再编辑', change.file);
  final original = TagHeader(backup, format);
  final staged = File(backup.path + '.pending');
  final output = staged.openWrite();
  try {
    output.add(original.rewrite(change.patch));
    await output.addStream(backup.openRead(original.audioStart));
    await output.flush();
  } finally {
    await output.close();
  }
  final verified = TagHeader(staged, format);
  for (final field in change.patch.entries) {
    if ((verified.values[field.key] ?? '') != field.value)
      throw FileSystemException('写入标签复读不一致', change.file);
  }
  if (await fileDigest(backup, original.audioStart) !=
      await fileDigest(staged, verified.audioStart)) {
    throw FileSystemException('音频内容校验失败', change.file);
  }
  return (
    source: source,
    change: change,
    backup: backup,
    staged: staged,
    updated: await fileDigest(staged),
  );
}

// 全部候选通过预检后才开始替换。失败时仅恢复仍与本次写入一致的文件，不覆盖外部编辑。
Future<String> writeTags(WriteBatch batch) async {
  if (batch.changes.isEmpty) throw StateError('没有需要写入的字段');
  final folder = Directory(path.join(batch.root, '.diylisten-backups'));
  if (FileSystemEntity.isLinkSync(folder.path)) throw StateError('备份目录不能是链接');
  await folder.create();
  final dest = await folder.createTemp(
    'tags-${DateTime.now().millisecondsSinceEpoch}-',
  );
  final prepared = <PreparedTag>[], committed = <PreparedTag>[];
  final temporary = <File>[];
  try {
    for (final change in batch.changes) {
      validateTags(change.patch);
      checkedMusic(batch.root, change.file);
      temporary.add(File(path.join(dest.path, change.file) + '.pending'));
      prepared.add(await prepareTag(batch.root, dest, change));
    }
    for (final job in prepared) {
      final current = checkedMusic(batch.root, job.change.file);
      if (await fileDigest(current) != job.change.digest)
        throw FileSystemException('源文件发生变化，写回已取消', current.path);
      replaceAudio(job.staged, current);
      committed.add(job);
      if (await fileDigest(current) != job.updated)
        throw FileSystemException('替换后摘要校验失败', current.path);
    }
    return dest.path;
  } catch (error) {
    final failed = <String>[];
    for (final job in committed.reversed) {
      try {
        final target = checkedMusic(batch.root, job.change.file);
        if (await fileDigest(target) != job.updated)
          throw StateError('文件存在新的修改');
        await job.backup.copy(job.staged.path);
        replaceAudio(job.staged, target);
        if (await fileDigest(target) != job.change.digest)
          throw StateError('恢复校验失败');
      } catch (_) {
        failed.add(job.change.file);
      }
    }
    final status = failed.isEmpty ? '原件未改动或已恢复' : '需要手动恢复：${failed.join('、')}';
    throw StateError('$error。$status。备份位于${dest.path}');
  } finally {
    // 只清理本次唯一备份目录内生成的工作副本，原件备份始终保留。
    for (final file in temporary) {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // 文件被外部占用时保留临时副本，不掩盖真实的提交或回退结果。
      }
    }
  }
}
