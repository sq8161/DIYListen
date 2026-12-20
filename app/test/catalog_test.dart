// 文件名：catalog_test.dart。功能：验证命名规则、歌词时间和用户样本。用途：在构建前发现自动绑定回归。
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:diylisten/catalog.dart';
import 'package:diylisten/lyrics.dart';
import 'package:diylisten/library_store.dart';

// 注册独立测试，其中真实曲库验证仅读取磁盘，不写入用户目录。
void main() {
  test('封面先专辑再歌曲再歌手，重名不猜测，手动失效不替换', coverPriority);
  test('两种歌词顺序、合唱与现场版本', lyricNames);
  test('多行复唱与行内时间分别解释', lineTiming);
  test(
    '通过副本验证真实样本及冷、热扫描',
    verifyProject,
    // 完整复制、计算摘要和两次扫描共享该时限，避免大曲库复制中途触发清理。
    timeout: const Timeout(Duration(minutes: 12)),
    skip: !Directory('../music').existsSync(),
  );
}

// 通过人为构造的冲突验证真实样本没覆盖到的优先级分支。
void coverPriority() {
  final song = Track('music/一.mp3', '歌曲', '甲&乙', '专辑');
  final all = ResourceIndex({'专辑.jpg', '歌曲.webp', '甲.png'});
  expect(song.cover(all).file, '专辑.jpg');
  song.album = '另一个';
  expect(song.cover(all).file, '歌曲.webp');
  song.title = '其他';
  expect(song.cover(all).file, '甲.png');
  expect(song.cover(ResourceIndex({'甲.png', '乙.png'})).file, isNull);
  song.manualCover = '歌曲.webp';
  expect(song.cover(all).reason, '手动');
  expect(song.cover(ResourceIndex({'甲.png'})).reason, '手动文件缺失');
}

// 用标签不同于文件名的样本验证后备匹配不会抹去版本信息。
void lyricNames() {
  final song = Track('music/雨(Live)-甲,乙.mp3', '雨', '甲/乙', '雨');
  for (final name in ['雨-甲&乙.lrc', '甲,乙 - 雨.lrc', '雨(Live) - 甲,乙.lrc']) {
    expect(song.lyric(ResourceIndex({name})).file, name);
  }
  expect(song.lyric(ResourceIndex({'雨-甲,乙.lrc', '甲,乙-雨.lrc'})).file, isNull);
}

// 验证首行前、边界、百分秒以及多个词共用一行时的着色位置。
void lineTiming() {
  final lines = parseLrc(
    '[00:01.00][00:05.00]重复\n[00:02.00]甲[00:03.50]乙[00:04.00]',
  );
  expect(lines.length, 3);
  expect(currentLine(lines, 0), -1);
  expect(currentLine(lines, 2000), 1);
  expect(lines[1].text, '甲乙');
  expect(lines[1].progress(3500, 5000), .5);
  expect(lines[1].progress(4000, 5000), 1);
  expect(lines.last.start, 5000);
}

// 输出每首歌的匹配依据，样本数量只用于本次实测报告，业务逻辑不依赖具体曲名。
Future<void> verifyProject() async {
  final sample = await Directory.systemTemp.createTemp('diylisten-sample-');
  final root = sample.path;
  // 仅清理此测试新建的独立临时目录，原曲库始终只读。
  Future<void> cleanup() async {
    await sample.delete(recursive: true);
  }

  addTearDown(cleanup);
  for (final folder in formats.keys) {
    final target = Directory(path.join(root, folder))..createSync();
    final original = Directory(path.join('..', folder));
    for (final file
        in original.listSync(followLinks: false).whereType<File>()) {
      await file.copy(path.join(target.path, path.basename(file.path)));
    }
  }
  final cold = await scanIndex((root: root, targets: <String>{}));
  final cached = await scanIndex((root: root, targets: <String>{}));
  expect(cold.tagReads, cold.catalog.tracks.length);
  expect(cached.tagReads, 0);
  expect(cached.changed, isEmpty);
  print(
    'cold=${cold.tagReads}, cached=${cached.tagReads}, checked=${cached.checked}',
  );
  final catalog = cached.catalog;
  expect(catalog.tracks, isNotEmpty);
  int inline = 0;
  for (final song in catalog.tracks) {
    final cover = song.cover(catalog.covers),
        lyric = song.lyric(catalog.lyrics);
    print(
      '${song.file} | ${song.album} | ${cover.reason} ${cover.file} | ${lyric.reason} ${lyric.file}',
    );
    // 缺少外部资源是有效输入。用磁盘文件独立核对名称，避免匹配回归被误判为缺失。
    for (final (match, resource, keys) in [
      (cover, catalog.covers, song.coverKeys),
      (lyric, catalog.lyrics, song.lyricKeys),
    ]) {
      final candidates = keys.values
          .map(
            (names) => resource.files
                .where(
                  (file) => names
                      .map(keyOf)
                      .contains(keyOf(path.basenameWithoutExtension(file))),
                )
                .toList(),
          )
          .firstWhere((files) => files.isNotEmpty, orElse: () => []);
      if (candidates.any((f) => path.extension(f).toLowerCase() == '.lrc'))
        candidates.removeWhere(
          (f) => path.extension(f).toLowerCase() == '.txt',
        );
      expect(
        match.file,
        candidates.length == 1 ? candidates.single : null,
        reason: song.file,
      );
      if (candidates.isEmpty)
        expect(
          match.reason,
          resource == catalog.covers && song.raw['art'] == '1' ? '内嵌封面' : '未匹配',
        );
    }
    if (lyric.file == null) continue;
    final contents = File(path.join(root, lyric.file!)).readAsStringSync();
    if (path.extension(lyric.file!).toLowerCase() == '.txt') {
      expect(contents.trim(), isNotEmpty);
      continue;
    }
    final lines = parseLrc(contents);
    expect(lines, isNotEmpty);
    if (lines.any(isTimed)) inline++;
  }
  print(
    'tracks=${catalog.tracks.length}, enhanced=$inline, warnings=${catalog.warnings}',
  );
  expect(catalog.warnings, isEmpty);
}

// 区分含有真实行内时间标记的LRC。
bool isTimed(LyricLine line) => line.parts.isNotEmpty;
