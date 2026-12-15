// 文件名：main.dart。功能：实现DIYListen的桌面曲库、属性编辑和歌词页面。用途：Windows首个可运行版本的界面入口。
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show compute;
import 'library_table.dart';
import 'dart:ui' show AppExitResponse;
import 'playback_bar.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path/path.dart' as path;

import 'catalog.dart';
import 'library_model.dart';
import 'lyric_controller.dart';
import 'lyric_panel.dart';
import 'smart_editor.dart';
import 'smart_library.dart';

// 在创建播放器之前初始化原生媒体后端，并定位独立音乐项目。
void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(ListenApp(root: findRoot(args)));
}

class ListenApp extends StatefulWidget {
  final String root;
  // 用项目根目录启动，支持开发环境与解压后的便携目录。
  const ListenApp({super.key, required this.root});
  // 窗口持有唯一播放器，切换页面不打断音乐。
  @override
  State<ListenApp> createState() => _ListenAppState();
}

class _ListenAppState extends State<ListenApp> {
  late final LibraryModel model;
  late final LyricController lyricController;
  late final AppLifecycleListener lifecycle;
  bool expanded = false;
  // 主题由项目配置决定，切换视图时沿用同一配色。
  bool get dark => model.dark;
  final artwork = <String, Future<Uint8List?>>{};
  final search = TextEditingController();
  // 注册状态通知并异步打开项目。
  @override
  void initState() {
    super.initState();
    model = LibraryModel(widget.root);
    lyricController = LyricController(model);
    lifecycle = AppLifecycleListener(onExitRequested: saveBeforeExit);
    model.addListener(redraw);
    model.initialize();
  }

  // Windows关闭窗口时先提交最后一次采样，避免依赖进程退出时的组件销毁顺序。
  Future<AppExitResponse> saveBeforeExit() async {
    if (model.writing) return AppExitResponse.cancel;
    lyricController.finish();
    model.flush();
    return AppExitResponse.exit;
  }

  // 模型完成一次操作时只提交一次界面更新。
  void redraw() {
    if (mounted) setState(noChange);
  }

  // 现有状态在回调前更新，通知Flutter重新构建。
  void noChange() {}
  // 释放窗口、文件监听和媒体设备。
  @override
  void dispose() {
    lifecycle.dispose();
    model.removeListener(redraw);
    lyricController.dispose();
    model.dispose();
    search.dispose();

    super.dispose();
  }

  // 以统一配色组织三栏界面、播放页和底部传输控制。
  @override
  Widget build(BuildContext context) {
    final palette =
        ColorScheme.fromSeed(
          seedColor: const Color(0xff53dab3),
          brightness: dark ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: dark ? const Color(0xff64e4bf) : const Color(0xff007859),
          surface: dark ? const Color(0xff15181f) : Colors.white,
        );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'DIYListen',
      theme: ThemeData(
        colorScheme: palette,
        fontFamily: 'Microsoft YaHei UI',
        useMaterial3: true,
      ),
      home: Builder(builder: workspace),
    );
  }

  // 在窄窗口保留曲库与播放器，通过底部按钮访问放大歌词。
  Widget workspace(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final song = model.current;
    final canvas = Theme.of(context).colorScheme.surface;
    final panel = dark ? const Color(0xff1b2029) : const Color(0xfff3f6fa);
    return Scaffold(
      backgroundColor: canvas,
      drawer: width < 740 ? Drawer(child: navigation(context)) : null,
      body: Column(
        children: [
          if (model.notice.isNotEmpty)
            Material(
              color: panel,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      model.notice,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    onPressed: model.refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    onPressed: clearNotice,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          Expanded(
            child: expanded && song != null
                ? Row(
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: toggleStage,
                                icon: const Icon(Icons.arrow_back),
                                label: const Text('返回媒体库'),
                              ),
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.all(32),
                                child: Center(child: cover(song, 460)),
                              ),
                            ),
                            titleBlock(song),
                          ],
                        ),
                      ),
                      Expanded(
                        child: SyncedLyrics(
                          lyricController,
                          expanded: expanded,
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      if (width >= 740)
                        Container(
                          width: width > 1100 ? 220 : 184,
                          color: panel,
                          child: navigation(context),
                        ),
                      Expanded(child: LibraryTable(model, search, cover)),
                      if (width >= 960 && song != null)
                        Container(
                          width: math.min(370, width * .265),
                          color: panel,
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      '正在播放',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    onPressed: toggleStage,
                                    icon: const Icon(
                                      Icons.open_in_full,
                                      size: 18,
                                    ),
                                  ),
                                ],
                              ),
                              Flexible(
                                flex: 5,
                                child: Center(
                                  child: GestureDetector(
                                    onTap: toggleStage,
                                    child: cover(song, 310),
                                  ),
                                ),
                              ),
                              titleBlock(song),
                              Expanded(
                                flex: 4,
                                child: SyncedLyrics(
                                  lyricController,
                                  expanded: expanded,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
          if (song != null)
            ColoredBox(
              color: panel,
              child: PlaybackBar(
                key: ValueKey(model.request),
                model: model,
                toggleStage: toggleStage,
                lyricController: lyricController,
              ),
            ),
        ],
      ),
    );
  }

  // 显示标签与星级，重复点击同一星级即可取消。
  Widget titleBlock(Track track) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(height: 14),
      Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
      ),
      Text(
        '${track.artist} · ${track.album}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (int star = 1; star <= 5; star++)
            IconButton(
              onPressed: () =>
                  model.save(track, rating: track.rating == star ? 0 : star),
              icon: Icon(
                star <= track.rating ? Icons.star : Icons.star_border,
                size: 19,
              ),
            ),
        ],
      ),
    ],
  );
  // 利用图片解码器识别实际格式，不能加载的资源使用占位图。
  Widget cover(Track track, double size) {
    final match = track.cover(model.catalog!.covers);
    final file = match.file;
    // 父容器高度不足时等比缩小整张专辑图，不裁掉封面上下部分。
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size > 80 ? 14 : 6),
        child: SizedBox.square(
          dimension: size,
          child: match.reason == '内嵌封面'
              ? embeddedImage(track, size)
              : file == null
              ? const Icon(Icons.album)
              : Image.file(
                  File(path.join(model.root, file)),
                  key: ValueKey((file, model.coverVersions[file])),
                  fit: BoxFit.cover,
                  cacheWidth: size > 80 ? 800 : 100,
                  errorBuilder: coverError,
                ),
        ),
      ),
    );
  }

  // 只有外部封面缺失才读取内嵌图，限制缓存项目数，避免大曲库常驻所有原图。
  Widget embeddedImage(Track song, double size) {
    if (artwork.length >= 24 && !artwork.containsKey(song.digest))
      artwork.remove(artwork.keys.first);
    final future = artwork.putIfAbsent(
      song.digest,
      () => compute(readArtwork, path.join(model.root, song.file)),
    );
    return FutureBuilder<Uint8List?>(
      key: ValueKey(song.digest),
      future: future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return bytes == null
            ? const Icon(Icons.album)
            : Image.memory(
                bytes,
                fit: BoxFit.cover,
                cacheWidth: size > 80 ? 800 : 100,
                errorBuilder: coverError,
              );
      },
    );
  }

  // 文件损坏或在监控间隙消失时仍保留播放入口。
  Widget coverError(BuildContext context, Object error, StackTrace? trace) =>
      const Icon(Icons.album);
  // 新建与编辑共用一份草稿，避免对话框取消时留下空库。
  Future<void> editLibrary(
    BuildContext context, [
    SmartLibrary? library,
  ]) async {
    final rule = await showDialog<SmartLibrary>(
      context: context,
      builder: (_) => SmartEditor(
        initial: library,
        tracks: model.catalog!.tracks,
        libraries: model.custom,
      ),
    );
    if (!mounted || rule == null) return;
    try {
      model.commitRule(rule);
      search.clear();
    } catch (error) {
      model.showError(error);
    }
  }

  // 只移除用户点选并确认的规则，文件和个人属性不受影响。
  Future<void> removeLibrary(BuildContext context, SmartLibrary rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除智能库'),
        content: Text('移除“${rule.name}”的筛选规则？所有歌曲、封面和歌词都会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除规则'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      if (model.selectedRule == rule.id) search.clear();
      model.removeRule(rule.id!);
    } catch (error) {
      model.showError(error);
    }
  }

  // 显示自定义库的实时匹配数量与规则菜单，使用ID保持改名后的选择。
  Widget customItem(
    BuildContext context,
    SmartLibrary rule,
    List<Track> tracks,
  ) {
    final active = model.selectedRule == rule.id;
    final count = tracks.where(rule.matches).length;
    return Material(
      color: active ? const Color(0x2051d5aa) : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () {
                search.clear();
                model.choose('', rule: rule.id);
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 15,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Tooltip(
                        message: rule.name,
                        child: Text(
                          rule.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    Text('$count', style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '管理智能库',
            iconSize: 17,
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.more_horiz),
            onSelected: (action) => action == 'edit'
                ? editLibrary(context, rule)
                : removeLibrary(context, rule),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('编辑规则')),
              PopupMenuItem(value: 'remove', child: Text('移除智能库')),
            ],
          ),
        ],
      ),
    );
  }

  // 由用户规则和实时标签生成侧栏计数，按歌手成员拆分合唱。
  Widget navigation(BuildContext context) {
    final counts = <String, int>{};
    final tracks = model.catalog?.tracks ?? <Track>[];
    for (final song in tracks) {
      for (final name in [
        ...artistsOf(song.artist),
        if (song.album.isNotEmpty) '专辑 · ${song.album}',
      ]) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    final names = counts.keys.toList()..sort();
    final accent = Theme.of(context).colorScheme.primary;
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 19, 8, 24),
          child: Row(
            children: [
              Icon(Icons.graphic_eq, color: accent),
              const SizedBox(width: 6),
              const Text(
                'DIYListen',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        navItem('', tracks.length),
        Padding(
          padding: const EdgeInsets.only(left: 12, top: 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '我的智能库',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
              IconButton(
                tooltip: '新建智能库',
                color: accent,
                onPressed: model.catalog == null
                    ? null
                    : () => editLibrary(context),
                icon: const Icon(Icons.add, size: 20),
              ),
            ],
          ),
        ),
        if (model.custom.isEmpty)
          TextButton.icon(
            onPressed: model.catalog == null
                ? null
                : () => editLibrary(context),
            icon: const Icon(Icons.tune, size: 16),
            label: const Text('按条件建库'),
          ),
        for (final rule in model.custom) customItem(context, rule, tracks),
        for (final album in [false, true])
          ExpansionTile(
            key: PageStorageKey(album),
            initiallyExpanded: !album,
            dense: true,
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            title: Text(
              album ? '专辑' : '歌手',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            children: [
              for (final name in names)
                if (name.startsWith('专辑 · ') == album)
                  navItem(name, counts[name]!),
            ],
          ),
      ],
    );
  }

  // 允许动态选择自动生成的库。
  Widget navItem(String name, int count) => ListTile(
    dense: true,
    selected: model.selectedRule == null && model.filter == name,
    selectedTileColor: const Color(0x2051d5aa),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    title: Text(
      name.isEmpty ? '全部歌曲' : name.replaceFirst('专辑 · ', ''),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: Text('$count'),
    onTap: () => select(name),
  );
  // 清空旧筛选，避免新媒体库意外显示为空。
  void select(String filter) {
    search.clear();
    model.choose(filter);
  }

  // 共享同一个模型，以便放大播放后返回原来的库。
  void toggleStage() {
    expanded = !expanded;
    redraw();
  }

  // 允许用户关闭非阻塞错误提示。
  void clearNotice() {
    model.notice = '';
    redraw();
  }
}
