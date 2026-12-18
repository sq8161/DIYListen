// 文件名：cover_search.dart。功能：查找发行封面、裁剪和批量绑定。用途：只在用户确认后将选中图片保存到曲库。
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'catalog.dart';
import 'library_model.dart';
import 'resource_search.dart';
import 'lyric_workshop.dart';

// 仅保留本次会话的任务状态，不持久化请求地址或图像缓存。
final resourceTasks = ValueNotifier<List<String>>([]);
// 工作台显示最近任务，限制批量查询对内存的影响。
void recordTask(String label) {
  resourceTasks.value = [label, ...resourceTasks.value.take(99)];
}

typedef CoverHit = ({AlbumHit album, Uint8List bytes, int width, int height});
typedef Crop = ({double zoom, double x, double y});
const centered = (zoom: 1.0, x: .5, y: .5);

// 先检查尺寸再交给解码器，防止错误响应变成图片文件。
Future<CoverHit> inspectCover(AlbumHit album, Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > 12000000)
        throw const FormatException('图片尺寸过大');
      return (
        album: album,
        bytes: bytes,
        width: descriptor.width,
        height: descriptor.height,
      );
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

// 预览和导出使用同一个源矩形，保留原图的像素比例。
Rect cropBounds(CoverHit hit, Crop crop) {
  final size = math.min(hit.width, hit.height) / crop.zoom;
  return Rect.fromLTWH(
    (hit.width - size) * crop.x,
    (hit.height - size) * crop.y,
    size,
    size,
  );
}

// 将指定正方形区域编码为PNG，无需写入下载临时文件。
Future<Uint8List> cropCover(CoverHit hit, Crop crop) async {
  final codec = await ui.instantiateImageCodec(hit.bytes);
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final bounds = cropBounds(hit, crop);
      final size = bounds.width.round().clamp(1, 1600);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        image,
        bounds,
        Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      try {
        final output = await picture.toImage(size, size);
        try {
          return (await output.toByteData(
            format: ui.ImageByteFormat.png,
          ))!.buffer.asUint8List();
        } finally {
          output.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

// 批量和单曲复用同一个选择器，按歌曲单独保存裁剪区域。
Future<void> coverSearch(
  BuildContext context,
  LibraryModel model,
  List<Track> songs,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _CoverPicker(model, songs),
);

class _CoverPicker extends StatefulWidget {
  final LibraryModel model;
  final List<Track> songs;
  // 固定打开时的曲目快照，绑定前再次核对文件身份。
  const _CoverPicker(this.model, this.songs);
  // 网络和预览状态只在对话框中保留。
  @override
  State<_CoverPicker> createState() => _PickerState();
}

class _PickerState extends State<_CoverPicker> {
  final album = TextEditingController(),
      artist = TextEditingController(),
      title = TextEditingController();
  final results = <int, List<CoverHit>>{};
  final chosen = <int, ({CoverHit hit, Crop crop})>{};
  final saved = <int>{};
  final cache = <String, CoverHit>{};
  final status = <int, String>{};
  int current = 0;
  HttpClient? client;
  bool saving = false, searching = false;
  String message = '仅向MusicBrainz和Cover Art Archive查询，选中后确认保存';
  // 当前查询的具体版本。
  Track get song => widget.songs[current];

  // 初始仅填入标签，不自动发出联网请求。
  @override
  void initState() {
    super.initState();
    select(0);
  }

  // 切换歌曲同步查询条件，已选封面和裁剪参数按歌曲保留。
  void select(int i) {
    current = i;
    title.text = song.title;
    artist.text = song.artist;
    album.text = song.album;
  }

  // 退出时中断图像下载。
  @override
  void dispose() {
    client?.close(force: true);
    title.dispose();
    album.dispose();
    artist.dispose();
    super.dispose();
  }

  // 按发行编号缓存相同专辑的候选，避免反复下载封面。
  Future<void> find(bool all) async {
    if (searching || saving) return;
    setState(() {
      searching = true;
      message = '正在检索发行版本…';
    });
    final connection = await lyricClient();
    if (!mounted) {
      connection.close(force: true);
      return;
    }
    client = connection;
    final list = all ? widget.songs : [song];
    for (final track in list) {
      if (!mounted || connection != client) break;
      if (saved.contains(track.id)) continue;
      final hits = <CoverHit>[];
      final id = track.id;
      setState(() {
        status[id] = '查询中';
        message = '检索 ${track.title}';
      });
      try {
        final records = await albums(
          connection,
          all ? track.album : album.text,
          all ? track.title : title.text,
          all ? track.artist : artist.text,
        );
        for (final release in records.take(8)) {
          if (!mounted || connection != client || hits.length >= 4) break;
          try {
            final cover =
                cache[release.id] ??
                await inspectCover(
                  release,
                  await albumPhoto(connection, release.id),
                );
            if (cache.length >= 40) cache.remove(cache.keys.first);
            cache[release.id] = cover;
            hits.add(cover);
          } catch (_) {
            continue;
          }
        }
        if (!mounted || connection != client) break;
        status[id] = hits.isEmpty ? '未取得图片' : '${hits.length}张';
        if (hits.isEmpty) {
          results.remove(id);
        } else {
          results[id] = hits;
        }
      } catch (_) {
        status[id] = '检索失败，可重试';
      }
      if (!mounted) break;
      recordTask('封面 · ${track.title} · ${status[id]}');
      setState(() {});
    }
    connection.close(force: true);
    if (mounted)
      setState(() {
        searching = false;
        message = client == null ? '已停止' : '点击候选预览，可调整裁剪。清空专辑名可按歌曲查找';
        client = null;
      });
  }

  // 只写入逐项明确勾选的图片，单曲失败不会回滚其他成功条目。
  Future<void> save() async {
    setState(() => saving = true);
    for (final track in widget.songs) {
      final entry = chosen[track.id];
      if (entry == null || !mounted) continue;
      try {
        final png = await cropCover(entry.hit, entry.crop);
        if (!mounted) break;
        await widget.model.bindCover(track, png);
        saved.add(track.id);
        chosen.remove(track.id);
        status[track.id] = '已绑定';
      } catch (e) {
        status[track.id] = '保存失败';
        message = '$e';
      }
      recordTask('${track.title} · 封面${status[track.id]}');
    }
    if (!mounted) return;
    setState(() => saving = false);
    if (chosen.isEmpty) Navigator.pop(context);
  }

  // 预览矩形按缩放和位移计算，避免把矩形封面强制拉伸。
  Widget preview(CoverHit hit, Crop crop) {
    final area = cropBounds(hit, crop);
    // 平移使用归一化坐标，边缘永远不会露出空白。
    void adjust(double zoom, double x, double y) => setState(
      () => chosen[song.id] = (hit: hit, crop: (zoom: zoom, x: x, y: y)),
    );
    return SingleChildScrollView(
      child: Column(
        children: [
          SizedBox.square(
            dimension: 190,
            child: ClipRect(
              child: Stack(
                children: [
                  Positioned(
                    left: -area.left * 190 / area.width,
                    top: -area.top * 190 / area.width,
                    width: hit.width * 190 / area.width,
                    height: hit.height * 190 / area.width,
                    child: Image.memory(hit.bytes, fit: BoxFit.fill),
                  ),
                ],
              ),
            ),
          ),
          Text('${hit.width} × ${hit.height} · Cover Art Archive'),
          Text(
            '${hit.album.artist} · ${hit.album.title}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          for (final key in ['缩放', '水平', '垂直'])
            Row(
              children: [
                Text(key),
                Expanded(
                  child: Slider(
                    value: key == '缩放'
                        ? crop.zoom
                        : key == '水平'
                        ? crop.x
                        : crop.y,
                    min: key == '缩放' ? 1 : 0,
                    max: key == '缩放' ? 3 : 1,
                    onChanged: saving
                        ? null
                        : (v) => adjust(
                            key == '缩放' ? v : crop.zoom,
                            key == '水平' ? v : crop.x,
                            key == '垂直' ? v : crop.y,
                          ),
                  ),
                ),
              ],
            ),
          TextButton(
            onPressed: saving
                ? null
                : () => setState(() => chosen.remove(song.id)),
            child: const Text('取消选择'),
          ),
        ],
      ),
    );
  }

  // 左侧歌曲列表、中间候选、右侧裁剪，同一界面支持逐项确认。
  @override
  Widget build(BuildContext context) {
    final batch = widget.songs.length > 1;
    final selected = chosen[song.id];
    final locked = searching || saving;
    return AlertDialog(
      insetPadding: const EdgeInsets.all(16),
      title: Text(
        '搜索封面 · ${song.title}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 930,
        height: 500,
        child: Column(
          children: [
            Row(
              children: [
                for (final item in [
                  (artist, '歌手'),
                  (album, '专辑'),
                  (title, '歌名'),
                ])
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: TextField(
                        controller: item.$1,
                        enabled: !locked,
                        decoration: InputDecoration(
                          labelText: item.$2,
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ),
                FilledButton.tonal(
                  onPressed: locked ? null : () => find(false),
                  child: const Text('搜索'),
                ),
                if (batch)
                  TextButton(
                    onPressed: locked ? null : () => find(true),
                    child: const Text('全部查找'),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (locked) const LinearProgressIndicator(),
            Expanded(
              child: Row(
                children: [
                  if (batch)
                    Expanded(
                      flex: 3,
                      child: ListView.builder(
                        itemCount: widget.songs.length,
                        itemBuilder: (_, i) {
                          final track = widget.songs[i];
                          return ListTile(
                            dense: true,
                            selected: i == current,
                            onTap: () => setState(() => select(i)),
                            title: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              chosen.containsKey(track.id)
                                  ? '已勾选'
                                  : status[track.id] ?? track.artist,
                            ),
                          );
                        },
                      ),
                    ),
                  Expanded(
                    flex: 4,
                    child: ListView(
                      children: [
                        if (results[song.id] == null)
                          Center(child: Text(status[song.id] ?? '点击搜索查看封面')),
                        for (final hit in results[song.id] ?? <CoverHit>[])
                          ListTile(
                            selected: selected?.hit == hit,
                            leading: Image.memory(
                              hit.bytes,
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                            ),
                            title: Text(
                              hit.album.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${hit.album.artist} · ${hit.width}×${hit.height}',
                            ),
                            onTap: saving || saved.contains(song.id)
                                ? null
                                : () => setState(
                                    () => chosen[song.id] = (
                                      hit: hit,
                                      crop: centered,
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ),
                  const VerticalDivider(),
                  Expanded(
                    flex: 5,
                    child: selected == null
                        ? const Center(child: Text('选中图片后可裁剪'))
                        : preview(selected.hit, selected.crop),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (searching)
          TextButton(
            onPressed: () {
              client?.close(force: true);
              client = null;
            },
            child: const Text('停止'),
          ),
        FilledButton(
          onPressed: locked || chosen.isEmpty ? null : save,
          child: Text('确认绑定（${chosen.length}）'),
        ),
      ],
    );
  }
}
