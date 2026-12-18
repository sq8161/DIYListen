// 文件名：resource_center.dart。功能：汇总曲库资源状况、任务与可选模型。用途：集中处理缺词、缺图和待校正内容。
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'cover_search.dart';
import 'library_model.dart';
import 'lyric_alignment.dart';
import 'lyric_studio.dart';
import 'lyric_workshop.dart';
import 'track_editor.dart';

typedef Inventory = ({Map<String, List<int>> groups, List<String> unused});

// 在隔离区按绑定路径读取一次，避免几千首曲目阻塞主线程。
Inventory inventory(({String root, Catalog catalog}) request) {
  final catalog = request.catalog;
  final groups = <String, List<int>>{
    for (final key in ['缺失歌词', '缺失封面', '纯文本歌词', '待校正歌词', '失效绑定']) key: [],
  };
  final unused = {...catalog.lyrics.files, ...catalog.covers.files};
  final states = <String, String>{};
  for (final track in catalog.tracks) {
    final lyric = track.lyric(catalog.lyrics),
        cover = track.cover(catalog.covers);
    unused.remove(lyric.file);
    unused.remove(cover.file);
    if (cover.file == null && cover.reason != '内嵌封面')
      groups['缺失封面']!.add(track.id);
    if (lyric.reason.contains('缺失') || cover.reason.contains('缺失'))
      groups['失效绑定']!.add(track.id);
    final file = lyric.file;
    if (file == null) {
      groups['缺失歌词']!.add(track.id);
      continue;
    }
    final category = states.putIfAbsent(file, () {
      try {
        final source = File(path.join(request.root, file));
        if (source.lengthSync() > 800000) return '待校正歌词';
        final lines = draftLines(source.readAsStringSync());
        if (lines.isEmpty) return '待校正歌词';
        if (lines.every((line) => line.start < 0)) return '纯文本歌词';
        if (lines.any((line) => line.estimated || line.start < 0))
          return '待校正歌词';
        return '';
      } catch (_) {
        return '待校正歌词';
      }
    });
    groups[category]?.add(track.id);
  }
  return (groups: groups, unused: unused.toList()..sort());
}

// 管理页沿用主窗口主题，关闭不会改变当前播放列表。
Future<void> resourceReport(BuildContext context, LibraryModel model) =>
    showDialog<void>(context: context, builder: (_) => ResourceCenter(model));

class ResourceCenter extends StatefulWidget {
  final LibraryModel model;
  // 资源操作共用现有媒体库和数据库连接。
  const ResourceCenter(this.model, {super.key});
  // 每次打开重新核对文件和组件，避免外部变更后展示过时状态。
  @override
  State<ResourceCenter> createState() => _CenterState();
}

class _CenterState extends State<ResourceCenter> {
  String tab = '资源概览', status = '';
  Inventory? report;
  int ticket = 0;
  final installed = <bool, bool>{};
  HttpClient? client;
  bool downloading = false;
  // 进入时异步检查本地文件，无网络副作用。
  @override
  void initState() {
    super.initState();
    refresh();
    check();
  }

  // 回收窗口持有的连接。
  @override
  void dispose() {
    client?.close(force: true);
    super.dispose();
  }

  // 使用递增请求编号防止旧结果覆盖最新绑定。
  Future<void> refresh() async {
    final request = ++ticket;
    try {
      final result = await compute(inventory, (
        root: widget.model.root,
        catalog: widget.model.catalog!,
      ));
      if (mounted && ticket == request) setState(() => report = result);
    } catch (_) {
      if (mounted) setState(() => status = '无法检查资源，请刷新重试');
    }
  }

  // 运行库与可选人声模型分别校验。
  Future<void> check() async {
    if (!Platform.isWindows) return;
    for (final vocals in [false, true]) {
      final valid = await compute(
        vocals ? validVocals : validAlignmentKit,
        alignmentHome(),
      );
      if (mounted) setState(() => installed[vocals] = valid);
    }
  }

  // 点击下载时明确组件来源与大小，可中断请求，下载失败不影响已安装的文件。
  Future<void> download(bool vocals) async {
    setState(() {
      downloading = true;
      status = '正在连接GitHub…';
    });
    final name = vocals ? '人声分离' : '中文对齐';
    try {
      final connection = await lyricClient();
      if (!mounted) {
        connection.close(force: true);
        return;
      }
      client = connection;
      await installAlignmentKit(connection, alignmentHome(), (label) {
        if (mounted && status != label) setState(() => status = label);
      }, vocals: vocals);
      await check();
      status = '$name组件已校验';
    } catch (_) {
      status = '$name下载已停止或失败，请检查网络后重试';
    } finally {
      client?.close(force: true);
      client = null;
      recordTask(status);
      if (mounted) setState(() => downloading = false);
    }
  }

  // 资源分组保留编号，发起操作时重新读取最新曲目信息。
  List<Track> tracks(String key) => [
    for (final id in report?.groups[key] ?? <int>[])
      if (widget.model.find(id) case final track?) track,
  ];

  // 选中缺图或缺词时直接进入对应工作台，失效绑定仍可恢复自动匹配。
  Future<void> inspect(Track track) async {
    if (tab == '缺失封面') {
      await coverSearch(context, widget.model, [track]);
    } else if (tab == '失效绑定') {
      await editTracks(context, widget.model, [track]);
    } else {
      await showLyricStudio(context, widget.model, track);
    }
    if (mounted) refresh();
  }

  // 仅在用户点击批量操作后进入确认界面，强制保留手动指定的默认封面。
  Future<void> batch(bool covers) async {
    final songs = tracks(covers ? '缺失封面' : '缺失歌词');
    if (songs.isEmpty) return;
    if (covers) {
      await coverSearch(context, widget.model, songs);
    } else {
      await batchLyrics(context, widget.model, songs);
    }
    if (mounted) refresh();
  }

  // 模型和任务独立于资源列表，任务状态按本次会话保留。
  Widget content() {
    if (tab == '下载任务')
      return ValueListenableBuilder<List<String>>(
        valueListenable: resourceTasks,
        builder: (_, entries, child) => entries.isEmpty
            ? const Center(child: Text('本次会话暂无任务'))
            : ListView.builder(
                itemCount: entries.length,
                itemBuilder: (_, i) =>
                    ListTile(dense: true, title: Text(entries[i])),
              ),
      );
    if (tab == 'AI模型')
      return ListView(
        children: [
          const Text('从GitHub按需下载，校验后仅在本机使用。人声分离需搭配中文对齐组件。'),
          for (final vocals in [false, true])
            ListTile(
              title: Text(vocals ? 'Spleeter · 人声分离' : 'sherpa-onnx · 中文对齐'),
              subtitle: Text(
                installed[vocals] == null
                    ? '检查中'
                    : installed[vocals]!
                    ? '本地校验通过'
                    : '未安装或需修复',
              ),
              trailing: FilledButton.tonal(
                onPressed: downloading || installed[vocals] != false
                    ? null
                    : () => download(vocals),
                child: Text('下载${vocals ? 35 : 60}MB'),
              ),
            ),
          if (downloading)
            TextButton(
              onPressed: () => client?.close(force: true),
              child: const Text('取消下载'),
            ),
          Text(status),
          if (Platform.isWindows) SelectableText(alignmentHome()),
        ],
      );
    final snapshot = report;
    if (snapshot == null)
      return Center(child: Text(status.isEmpty ? '正在检查曲库…' : status));
    if (tab == '资源概览')
      return ListView(
        children: [
          Text(
            '${widget.model.catalog!.tracks.length}首歌曲',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          for (final key in [...snapshot.groups.keys, '未使用资源'])
            ListTile(
              leading: Icon(
                key.contains('封面')
                    ? Icons.album_outlined
                    : Icons.library_music_outlined,
              ),
              title: Text(key),
              trailing: Text(
                '${snapshot.groups[key]?.length ?? snapshot.unused.length}  ›',
              ),
              onTap: () => setState(() => tab = key),
            ),
          const Text('默认封面也计入缺失封面，只有确认绑定才会更换。待校正包括估算行、未完成及无法解析的歌词。'),
        ],
      );
    if (tab == '未使用资源')
      return ListView.builder(
        itemCount: snapshot.unused.length,
        itemBuilder: (_, i) =>
            ListTile(title: SelectableText(snapshot.unused[i])),
      );
    final songs = tracks(tab);
    if (songs.isEmpty) return const Center(child: Text('这个分组没有待处理曲目'));
    return Column(
      children: [
        if (tab.startsWith('缺失'))
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonalIcon(
              onPressed: () => batch(tab == '缺失封面'),
              icon: const Icon(Icons.manage_search),
              label: Text(tab == '缺失封面' ? '批量搜索封面' : '批量查找歌词'),
            ),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: songs.length,
            itemBuilder: (_, index) {
              final song = songs[index];
              return ListTile(
                title: Text(song.title),
                subtitle: Text('${song.artist} · ${song.album}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => inspect(song),
              );
            },
          ),
        ),
      ],
    );
  }

  // 左栏显示分组，右侧显示可滚动的详细内容。
  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.all(18),
    title: Row(
      children: [
        const Expanded(child: Text('资源管理中心')),
        IconButton(
          tooltip: '重新核对',
          onPressed: refresh,
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: '关闭',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
    content: SizedBox(
      width: 860,
      height: 495,
      child: Row(
        children: [
          SizedBox(
            width: 168,
            child: ListView(
              children: [
                for (final key in [
                  '资源概览',
                  ...?report?.groups.keys,
                  '未使用资源',
                  '下载任务',
                  'AI模型',
                ])
                  ListTile(
                    selected: tab == key,
                    selectedTileColor: Theme.of(
                      context,
                    ).colorScheme.secondaryContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    title: Text(key),
                    dense: true,
                    trailing: report?.groups[key] == null
                        ? null
                        : Text('${report!.groups[key]!.length}'),
                    onTap: () => setState(() => tab = key),
                  ),
              ],
            ),
          ),
          const VerticalDivider(width: 28),
          Expanded(child: content()),
        ],
      ),
    ),
  );
}
