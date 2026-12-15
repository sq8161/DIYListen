// 文件名：main.dart。功能：实现DIYListen的桌面曲库、属性编辑和歌词页面。用途：Windows首个可运行版本的界面入口。
import 'dart:io';
import 'dart:ui' show AppExitResponse;
import 'playback_bar.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:path/path.dart' as path;

import 'catalog.dart';
import 'library_model.dart';
import 'lyrics.dart';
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
  late final AppLifecycleListener lifecycle;
  bool dark = true, expanded = false;
  final search = TextEditingController();
  final activeColumns = <String>{'歌手', '专辑', '格式'};
  final tableScroll = ScrollController();
  // 注册状态通知并异步打开项目。
  @override
  void initState() {
    super.initState();
    model = LibraryModel(widget.root);
    lifecycle = AppLifecycleListener(onExitRequested: saveBeforeExit);
    model.addListener(redraw);
    model.initialize();
  }

  // Windows关闭窗口时先提交最后一次采样，避免依赖进程退出时的组件销毁顺序。
  Future<AppExitResponse> saveBeforeExit() async {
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
    model.dispose();
    search.dispose();
    tableScroll.dispose();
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
                      Expanded(child: lyrics(song)),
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
                      Expanded(child: library(context)),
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
                              Expanded(flex: 4, child: lyrics(song)),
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
    final file = track.cover(model.catalog!.covers).file;
    // 父容器高度不足时等比缩小整张专辑图，不裁掉封面上下部分。
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size > 80 ? 14 : 6),
        child: SizedBox.square(
          dimension: size,
          child: file == null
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

  // 搜索只修改当前视图。
  void filterSongs(String query) {
    model.query = query;
    redraw();
  }

  // 切换主题并沿用当前播放进度。
  void toggleTheme() {
    dark = !dark;
    redraw();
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

  // 每次选择列头时重排浏览列表，保持队列快照。
  void sortBy(String key) {
    model.descending = model.sort == key && !model.descending;
    model.sort = key;
    redraw();
  }

  // 列选择仅控制显示，不能隐藏曲名。
  void toggleColumn(String column) {
    if (!activeColumns.remove(column)) activeColumns.add(column);
    redraw();
  }

  // 给日期和歌曲名称分配更多空间，表头和行共用相同宽度比例。
  int columnWeight(String column) => switch (column) {
    '歌名' => 4,
    '最近播放' => 4,
    '格式' => 1,
    _ => 2,
  };

  // 根据窗口宽度绘制列表，在歌曲行上提供右键属性编辑。
  Widget library(BuildContext context) {
    final tracks = model.visible;
    final accent = Theme.of(context).colorScheme.primary;
    // 按需构建列表行，避免一次创建数千个封面组件。
    Widget row(BuildContext context, int index) {
      final track = tracks[index],
          active = model.current?.id == tracks[index].id;
      return GestureDetector(
        onSecondaryTap: () => edit(context, track),
        onDoubleTap: () => model.play(track, fromList: true),
        child: Container(
          height: 60,
          padding: const EdgeInsets.only(left: 6),
          decoration: BoxDecoration(
            color: active ? accent.withAlpha(24) : null,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: '播放',
                onPressed: () => model.play(track, fromList: true),
                icon: Icon(
                  active ? Icons.graphic_eq : Icons.play_arrow,
                  size: 18,
                  color: active ? accent : null,
                ),
              ),
              Expanded(
                flex: columnWeight('歌名'),
                child: Row(
                  children: [
                    cover(track, 38),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: active ? accent : null),
                      ),
                    ),
                  ],
                ),
              ),
              for (final column in activeColumns)
                Expanded(
                  flex: columnWeight(column),
                  child: Text(
                    switch (column) {
                      '专辑' => track.album,
                      '播放次数' => '${model.stats[track.id]?.plays ?? 0}',
                      '累计时长' => playbackTime(
                        model.stats[track.id]?.elapsedMs ?? 0,
                      ),
                      '最近播放' => playedAt(
                        model.stats[track.id]?.lastPlayed ?? 0,
                      ),
                      '歌手' => track.artist,
                      _ =>
                        path.extension(track.file).substring(1).toUpperCase(),
                    },
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              PopupMenuButton<String>(
                tooltip: '歌曲操作',
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'next',
                    enabled: !active,
                    child: const Text('下一首播放'),
                  ),
                  PopupMenuItem(
                    value: 'append',
                    enabled: !active,
                    child: const Text('加入队列末尾'),
                  ),
                  const PopupMenuItem(value: 'edit', child: Text('编辑属性')),
                ],
                onSelected: (action) {
                  if (action == 'edit') {
                    edit(context, track);
                    return;
                  }
                  model.enqueue(track.id, next: action == 'next');
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        duration: const Duration(seconds: 1),
                        content: Text(
                          action == 'next'
                              ? '下一首播放《${track.title}》'
                              : '已将《${track.title}》加入队列末尾',
                        ),
                      ),
                    );
                },
                icon: const Icon(Icons.more_horiz, size: 18),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              if (MediaQuery.sizeOf(context).width < 740) const DrawerButton(),
              Expanded(
                child: TextField(
                  controller: search,
                  onChanged: filterSongs,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索歌曲、歌手、专辑',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              IconButton(
                tooltip: model.lastScan == null
                    ? '刷新'
                    : '增量刷新（上次核对${model.lastScan!.checked}个文件，读取${model.lastScan!.tagReads}首标签）',
                onPressed: model.refresh,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: '切换深浅主题',
                onPressed: toggleTheme,
                icon: Icon(
                  dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${model.heading}  ·  ${tracks.length}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              FilledButton(
                onPressed: tracks.isEmpty
                    ? null
                    : () => model.play(tracks.first, fromList: true),
                child: const Text('播放全部'),
              ),
              PopupMenuButton<String>(
                tooltip: '显示列',
                onSelected: toggleColumn,
                itemBuilder: columnItems,
                icon: const Icon(Icons.view_column_outlined),
              ),
            ],
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, bounds) {
                final units = activeColumns.fold(
                  columnWeight('歌名'),
                  (sum, name) => sum + columnWeight(name),
                );
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: math.max(bounds.maxWidth, 94.0 + units * 44),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            const SizedBox(width: 46),
                            for (final name in ['歌名', ...activeColumns])
                              Expanded(
                                flex: columnWeight(name),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: name == '格式'
                                      ? Text(name)
                                      : TextButton(
                                          style: TextButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 2,
                                            ),
                                          ),
                                          onPressed: () => sortBy(name),
                                          child: Text(
                                            name +
                                                (model.sort == name
                                                    ? (model.descending
                                                          ? ' ↓'
                                                          : ' ↑')
                                                    : ''),
                                          ),
                                        ),
                                ),
                              ),
                            const SizedBox(width: 48),
                          ],
                        ),
                        Expanded(
                          child: tracks.isEmpty
                              ? Center(
                                  child: Text(
                                    model.catalog == null
                                        ? '正在读取项目…'
                                        : '没有匹配的歌曲',
                                  ),
                                )
                              : ListView.builder(
                                  controller: tableScroll,
                                  itemCount: tracks.length,
                                  itemBuilder: row,
                                ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // 按当前可见性标记列菜单。
  List<PopupMenuEntry<String>> columnItems(BuildContext context) => [
    for (final key in ['歌手', '专辑', '格式', '播放次数', '累计时长', '最近播放'])
      CheckedPopupMenuItem(
        value: key,
        checked: activeColumns.contains(key),
        child: Text(key),
      ),
  ];
  // 由播放时钟推送进度，只更新歌词区域，不重建整个曲库。
  Widget lyrics(Track song) {
    if (model.lines.isEmpty)
      return Center(
        child: Text('歌词 · ${song.lyric(model.catalog!.lyrics).reason}'),
      );
    // 对已有时间标记使用分段进度，普通LRC使用相邻行插值。
    Widget buildLines(BuildContext context, AsyncSnapshot<Duration> snapshot) {
      final ms = (snapshot.data ?? model.player.state.position).inMilliseconds;
      final lines = model.lines;
      final active = currentLine(lines, ms);
      final accent = Theme.of(context).colorScheme.primary;
      // 逐行处理点击跳转，仅对当前行施加高亮。
      Widget line(int index) {
        final item = lines[index];
        final next = index + 1 < lines.length
            ? lines[index + 1].start
            : item.start + 6000;
        final letters = item.text.runes.toList();
        final split = index == active
            ? (item.progress(ms, next) * letters.length).round()
            : 0;
        return TextButton(
          onPressed: () =>
              model.seek(Duration(milliseconds: math.max(0, item.start))),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: String.fromCharCodes(letters.take(split)),
                  style: TextStyle(color: accent),
                ),
                TextSpan(text: String.fromCharCodes(letters.skip(split))),
              ],
            ),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: expanded ? 22 : 14,
              fontWeight: index == active ? FontWeight.bold : null,
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withAlpha(index == active ? 255 : 155),
            ),
          ),
        );
      }

      return Center(
        child: SingleChildScrollView(
          child: Column(
            children: [
              for (
                int i = math.max(0, active - (expanded ? 4 : 1));
                i < math.min(lines.length, active + (expanded ? 5 : 3));
                i++
              )
                line(i),
            ],
          ),
        ),
      );
    }

    return StreamBuilder<Duration>(
      stream: model.player.stream.position,
      builder: buildLines,
    );
  }

  // 将编辑草稿与实际歌曲隔离，点击保存后才提交更改。
  Future<void> edit(BuildContext context, Track track) async {
    final title = TextEditingController(text: track.title),
        artist = TextEditingController(text: track.artist),
        album = TextEditingController(text: track.album);
    String? cover = track.manualCover, lyric = track.manualLyric;
    final catalog = model.catalog!;
    // 显示当前绑定来源以及可选资源，保留已经丢失的手动路径。
    Widget binding(
      String label,
      ResourceIndex index,
      String? selected,
      Binding result,
      ValueChanged<String?> change,
    ) {
      return DropdownButtonFormField<String>(
        isExpanded: true,
        initialValue: selected ?? '',
        decoration: InputDecoration(labelText: '$label · ${result.reason}'),
        items: [
          DropdownMenuItem(
            value: '',
            child: Text(
              '自动识别 ${selected == null ? result.file ?? '' : ''}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          for (final name in {...index.files, ?selected})
            DropdownMenuItem(
              value: name,
              child: Text(name, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (value) => change(value == '' ? null : value),
      );
    }

    // 输入属性后实时预览候选，只更新对话框。
    Widget form(BuildContext context, StateSetter update) {
      final draft =
          Track(
              track.file,
              title.text.trim(),
              artist.text.trim(),
              album.text.trim(),
            )
            ..tagsEdited =
                track.tagsEdited ||
                title.text.trim() != track.title ||
                artist.text.trim() != track.artist
            ..manualCover = cover
            ..manualLyric = lyric;
      return AlertDialog(
        title: const Text('编辑属性'),
        content: SizedBox(
          width: 450,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final field in {
                  '歌名': title,
                  '歌手': artist,
                  '专辑': album,
                }.entries)
                  TextField(
                    controller: field.value,
                    decoration: InputDecoration(labelText: field.key),
                    onChanged: (_) => update(noChange),
                  ),
                binding(
                  '歌词',
                  catalog.lyrics,
                  lyric,
                  draft.lyric(catalog.lyrics),
                  (value) => update(() => lyric = value),
                ),
                binding(
                  '封面',
                  catalog.covers,
                  cover,
                  draft.cover(catalog.covers),
                  (value) => update(() => cover = value),
                ),
                const SizedBox(height: 12),
                const Text('保存至项目数据库，原音频保持不变。'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: draft.title.isEmpty
                ? null
                : () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      );
    }

    final route = DialogRoute<bool>(
      context: context,
      builder: (_) => StatefulBuilder(builder: form),
    );
    final ok = await Navigator.of(context).push(route);
    if (ok == true && mounted)
      model.save(
        track,
        title: title.text.trim(),
        artist: artist.text.trim(),
        album: album.text.trim(),
        cover: cover,
        lyric: lyric,
      );
    // 退出动画结束前输入框仍可能参与布局，等待卸载后再释放控制器。
    await route.completed;
    title.dispose();
    artist.dispose();
    album.dispose();
  }
}
