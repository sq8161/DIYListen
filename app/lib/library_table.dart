// 文件名：library_table.dart。功能：管理歌曲列表、多选、分组、列定制与资源核对。用途：在独立浏览视图中组织和编辑曲库，不改变播放快照。
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'catalog.dart';
import 'music_wall.dart';
import 'transfer_panel.dart';
import 'collections.dart';
import 'collection_panel.dart';
import 'library_model.dart';
import 'playback_bar.dart';
import 'table_settings.dart';
import 'track_editor.dart';
import 'lyric_studio.dart';
import 'resource_center.dart';
import 'cover_search.dart';
import 'smart_editor.dart';
import 'smart_library.dart';

class LibraryTable extends StatefulWidget {
  final LibraryModel model;
  final TextEditingController search;
  final Widget Function(Track, double) cover;
  // 搜索框与左栏共用输入状态，封面复用主窗口的图片缓存。
  const LibraryTable(this.model, this.search, this.cover, {super.key});
  // 多选和滚动位置只属于当前浏览窗口。
  @override
  State<LibraryTable> createState() => _LibraryTableState();
}

class _LibraryTableState extends State<LibraryTable> {
  final selected = <int>{};
  final vertical = ScrollController(), horizontal = ScrollController();
  final keyboard = FocusNode();
  int? anchor;
  BrowseView view = BrowseView.list;
  String? group;
  (List<Track>, BrowseView)? groupedSource;
  Map<String, List<Track>> groups = {};

  // 返回分组时保留搜索和来源库，清空已不在当前视图中的多选状态。
  void browse(BrowseView next, [String? name]) {
    setState(() {
      view = next;
      group = name;
      selected.clear();
      anchor = null;
    });
  }

  // 所有起播入口都冻结同一个可见子集，切回其他分组时继续沿用原队列。
  void playTracks(List<Track> tracks, [Track? start]) {
    if (tracks.isEmpty) return;
    final song = start ?? tracks.first;
    model.queue.replace(tracks.map(LibraryModel.idOf), song.id);
    model.play(song);
  }

  // 编辑时先移除原有临时条件，避免放宽条件后预览仍被旧规则截断。
  Future<void> editFilter() async {
    final songs = model.filteredSongs(ignoreTemporary: true);
    final current = group == null
        ? songs
        : groupTracks(songs, view)[group] ?? <Track>[];
    final result = await showDialog<SmartLibrary>(
      context: context,
      builder: (_) => SmartEditor(
        initial: model.temporaryFilter,
        tracks: model.libraryTracks,
        currentTracks: current,
        contextData: model.ruleContext,
        libraries: model.custom,
      ),
    );
    if (!mounted || result == null) return;
    try {
      if (result.name.isNotEmpty) {
        model.commitRule(result);
        widget.search.clear();
      } else {
        model.applyFilter(result.criteria.isEmpty ? null : result);
      }
      selected.clear();
      anchor = null;
      if (vertical.hasClients) vertical.jumpTo(0);
    } catch (error) {
      model.showError(error);
    }
  }

  // 列表与两种封面墙共享工具条，窄窗口仍为曲目数量保留空间。
  Widget viewBar(int count) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        if (group != null) ...[
          IconButton(
            tooltip: '返回封面墙',
            onPressed: () => browse(view),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          Expanded(
            child: Text(
              groupTitle(group!, view),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
          ),
        ] else ...[
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Row(
                children: [
                  for (final (target, icon, label) in const [
                    (BrowseView.list, Icons.view_list_rounded, '列表'),
                    (BrowseView.albums, Icons.album_outlined, '专辑'),
                    (BrowseView.artists, Icons.people_outline_rounded, '歌手'),
                  ])
                    TextButton.icon(
                      onPressed: () => browse(target),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: const Size(60, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                        foregroundColor: view == target
                            ? colors.onPrimaryContainer
                            : colors.onSurfaceVariant,
                        backgroundColor: view == target
                            ? colors.primaryContainer
                            : null,
                      ),
                      icon: Icon(icon, size: 17),
                      label: Text(label),
                    ),
                ],
              ),
            ),
          ),
          const Spacer(),
        ],
        Text(
          '$count${group != null || view == BrowseView.list
              ? "首"
              : view == BrowseView.albums
              ? "张专辑"
              : "位歌手"}',
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        ),
      ],
    );
  }

  String scope = '';
  // 通过共享模型访问已经过滤和排序的曲库。
  LibraryModel get model => widget.model;
  // 当前媒体库拥有自己的一组列设置。
  TableSettings get table => model.table;
  // 释放所有与窗口相关的交互资源。
  @override
  void dispose() {
    vertical.dispose();
    horizontal.dispose();
    keyboard.dispose();
    super.dispose();
  }

  // 使用歌曲ID保留排序后的选择，Shift范围以当前列表顺序计算。
  void select(Track track, List<Track> tracks, {bool toggle = false}) {
    keyboard.requestFocus();
    final keys = HardwareKeyboard.instance;
    setState(() {
      final start = tracks.indexWhere((t) => t.id == anchor);
      if (keys.isShiftPressed && start >= 0) {
        final end = tracks.indexOf(track);
        if (!keys.isControlPressed) selected.clear();
        for (int i = math.min(start, end); i <= math.max(start, end); i++) {
          selected.add(tracks[i].id);
        }
      } else {
        anchor = track.id;
        if (!toggle && !keys.isControlPressed) selected.clear();
        if (!selected.add(track.id)) selected.remove(track.id);
      }
    });
  }

  // 右键和行尾按钮共用操作，对多选只执行明确选择的批量命令。
  List<PopupMenuEntry<String>> actions(Track song) => [
    const PopupMenuItem(value: 'art', child: Text('搜索封面')),
    const PopupMenuItem(value: 'lyrics', child: Text('歌词工坊')),
    const PopupMenuItem(value: 'edit', child: Text('编辑属性')),
    if (selected.length > 1 && selected.contains(song.id))
      PopupMenuItem(value: 'batch', child: Text('批量编辑（${selected.length}首）')),
    const PopupMenuDivider(),
    PopupMenuItem(
      value: 'like',
      child: Text(
        model.collections?.favorites.containsKey(song.id) == true
            ? '取消喜欢'
            : '我喜欢',
      ),
    ),
    PopupMenuItem(
      value: 'list',
      child: Text(
        selected.contains(song.id) && selected.length > 1
            ? '添加选中的${selected.length}首到歌单'
            : '添加到歌单',
      ),
    ),
    if (model.playlist != null)
      PopupMenuItem(
        value: 'remove',
        child: Text(
          selected.contains(song.id) && selected.length > 1
              ? '从歌单移除选中的${selected.length}首'
              : '从歌单移除',
        ),
      ),
    const PopupMenuDivider(),
    PopupMenuItem(
      value: 'next',
      enabled: song.id != model.current?.id,
      child: const Text('下一首播放'),
    ),
    PopupMenuItem(
      value: 'append',
      enabled: song.id != model.current?.id,
      child: const Text('加入队列末尾'),
    ),
  ];

  // 选择操作后重新验证可见曲目，已移走的歌曲不会进入编辑列表。
  void act(String action, Track song) {
    if (action == 'like') {
      model.toggleFavorite(song.id);
      return;
    }
    if (action == 'list' || action == 'remove') {
      final ids = selected.contains(song.id)
          ? model.visible
                .where((track) => selected.contains(track.id))
                .map(LibraryModel.idOf)
                .toList()
          : [song.id];
      if (action == 'list') {
        addToPlaylist(context, model, ids);
      } else {
        final list = model.playlist;
        if (list != null) {
          final removed = ids.toSet();
          model.changeCollection(
            (saved) => saved.replace(
              list.id,
              list.ids.where((id) => !removed.contains(id)),
            ),
          );
        }
      }
      return;
    }
    if (action == 'art') {
      coverSearch(context, model, [song]);
      return;
    }
    if (action == 'lyrics') {
      showLyricStudio(context, model, song);
      return;
    }
    if (action == 'edit') {
      editTracks(context, model, [song]);
      return;
    }
    if (action == 'batch') {
      editTracks(
        context,
        model,
        model.visible.where((t) => selected.contains(t.id)).toList(),
      );
      return;
    }
    model.enqueue(song.id, next: action == 'next');
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 1),
          content: Text(action == 'next' ? '下一首播放《${song.title}》' : '已加入队列末尾'),
        ),
      );
  }

  // 菜单按鼠标位置展开，独立于播放时钟。
  Future<void> menu(Offset point, Track song) async {
    final area = Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = RelativeRect.fromRect(
      area.globalToLocal(point) & const Size(1, 1),
      Offset.zero & area.size,
    );
    final action = await showMenu<String>(
      context: context,
      position: position,
      items: actions(song),
    );
    if (mounted && action != null) act(action, song);
  }

  // 列标题负责排序与拖放，窄边拖动只改变该列宽度。
  Widget header(String name, double width) {
    final accent = Theme.of(context).colorScheme.primary;
    final active = table.sort == name;
    return DragTarget<String>(
      onAcceptWithDetails: (drop) {
        table.move(drop.data, name);
        model.saveView();
      },
      builder: (context, candidates, rejected) => Container(
        width: width,
        height: 38,
        color: candidates.isEmpty ? null : accent.withAlpha(42),
        child: Row(
          children: [
            Expanded(
              child: Draggable<String>(
                data: name,
                axis: Axis.horizontal,
                feedback: Material(
                  elevation: 6,
                  borderRadius: BorderRadius.circular(7),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(name),
                  ),
                ),
                child: InkWell(
                  onTap: () {
                    table.descending = active && !table.descending;
                    table.sort = name;
                    model.saveView();
                  },
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      name + (active ? (table.descending ? ' ↓' : ' ↑') : ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: active ? accent : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) => table.widths[name] = width,
                onHorizontalDragUpdate: (details) => setState(
                  () => table.widths[name] =
                      (table.width(name) + details.delta.dx).clamp(64, 600),
                ),
                onHorizontalDragEnd: (_) => model.saveView(),
                onDoubleTap: () {
                  table.widths.remove(name);
                  model.saveView();
                },
                child: const SizedBox(
                  width: 16,
                  height: 28,
                  child: VerticalDivider(indent: 6, endIndent: 6),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 技术字段和播放统计分别读取原始标签和实时统计缓存。
  String value(Track song, String name) => switch (name) {
    '播放次数' => '${model.stats[song.id]?.plays ?? 0}',
    '累计时长' => playbackTime(model.stats[song.id]?.elapsedMs ?? 0),
    '最近播放' => playedAt(model.stats[song.id]?.lastPlayed ?? 0),
    '评分' => song.rating == 0 ? '—' : '★ ${song.rating}',
    '歌词' => song.lyric(model.catalog!.lyrics).reason,
    '封面' => song.cover(model.catalog!.covers).reason,
    '格式' || '时长' || '采样率' || '码率' || '位深' || '文件大小' => technical(song, name),
    _ => song.value(fieldKey(name)),
  };

  // 定位时先恢复能看到当前曲目的列表，再按分组头和行高计算精确偏移。
  void locate() {
    browse(BrowseView.list);
    final id = model.current?.id;
    if (id == null) return;
    if (!model.visible.any((song) => song.id == id)) {
      widget.search.clear();
      model.choose('');
    }
    final tracks = model.visible;
    final index = tracks.indexWhere((song) => song.id == id);
    if (index < 0) return;
    int headers = 0;
    if (table.grouped) {
      for (int i = 0; i <= index; i++) {
        if (i == 0 || tracks[i - 1].album != tracks[i].album) headers++;
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !vertical.hasClients) return;
      vertical.animateTo(
        (index * 56 + headers * 48 - vertical.position.viewportDimension * .4)
            .clamp(0, vertical.position.maxScrollExtent),
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      );
      if (horizontal.hasClients) horizontal.jumpTo(0);
    });
  }

  // 为用户提供统一的列选择和布局复位入口。
  Widget columnsMenu() => PopupMenuButton<String>(
    tooltip: '显示列与布局',
    icon: const Icon(Icons.view_column_outlined),
    onSelected: (name) {
      if (name == 'reset') {
        model.table = TableSettings();
        if (model.view != CollectionView.library) table.sort = '默认顺序';
      } else if (!table.columns.remove(name)) {
        table.columns.add(name);
      }
      if (table.sort != '默认顺序' && !table.columns.contains(table.sort)) {
        table.sort = '歌名';
        table.descending = false;
      }
      model.saveView();
    },
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'reset', child: Text('恢复默认布局')),
      const PopupMenuDivider(),
      for (final name in columnNames.skip(1))
        CheckedPopupMenuItem(
          value: name,
          checked: table.columns.contains(name),
          child: Text(name),
        ),
    ],
  );

  // 列头复选框和Ctrl+A共用当前筛选后的可见集合。
  void markAll(List<Track> tracks, bool all) {
    setState(() {
      selected.clear();
      if (all) selected.addAll(tracks.map(LibraryModel.idOf));
    });
  }

  // 固定行高支持快速定位，分组头只负责展示，不作为播放或多选对象。
  Widget grid(List<Track> tracks) {
    final accent = Theme.of(context).colorScheme.primary;
    final movable = group == null && model.canReorder;
    final groupAt = <int>{};
    if (table.grouped) {
      for (int i = 0; i < tracks.length; i++) {
        if (i == 0 || tracks[i - 1].album != tracks[i].album) groupAt.add(i);
      }
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        final widths = {for (final col in table.columns) col: table.width(col)};
        final controls = movable ? 150.0 : 120.0;
        // 新增歌单手柄占用的空间优先从默认歌名列借用，避免把行末菜单挤到视口外。
        // 用户手动指定过列宽时仍使用原值，窄窗口通过横向滚动访问剩余字段。
        if (!table.widths.containsKey('歌名')) {
          final others = widths.entries
              .where((item) => item.key != '歌名')
              .fold<double>(controls, (sum, item) => sum + item.value);
          widths['歌名'] = math.max(120.0, bounds.maxWidth - others);
        }
        final total = widths.values.fold<double>(controls, (sum, w) => sum + w);
        // 每行按列头的实际宽度对齐，鼠标双击起播，单击只选择。
        Widget row(BuildContext context, int index) {
          final song = tracks[index];
          final active = song.id == model.current?.id,
              checked = selected.contains(song.id);
          return Column(
            key: ValueKey(song.id),
            children: [
              if (groupAt.contains(index))
                SizedBox(
                  height: 48,
                  child: Row(
                    children: [
                      widget.cover(song, 36),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          song.album.isEmpty ? '未知专辑' : song.album,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: accent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(child: Divider()),
                    ],
                  ),
                ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => select(song, tracks),
                onSecondaryTapUp: (event) => menu(event.globalPosition, song),
                onDoubleTap: () => playTracks(tracks, song),
                child: Container(
                  height: 56,
                  decoration: BoxDecoration(
                    color: checked
                        ? accent.withAlpha(44)
                        : active
                        ? accent.withAlpha(20)
                        : null,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      if (movable)
                        ReorderableDragStartListener(
                          index: index,
                          child: const MouseRegion(
                            cursor: SystemMouseCursors.grab,
                            child: SizedBox(
                              width: 30,
                              height: 50,
                              child: Icon(Icons.drag_indicator, size: 18),
                            ),
                          ),
                        ),
                      SizedBox(
                        width: 36,
                        child: Checkbox(
                          value: checked,
                          onChanged: (_) => select(song, tracks, toggle: true),
                        ),
                      ),
                      SizedBox(
                        width: 40,
                        child: IconButton(
                          tooltip: '播放',
                          onPressed: () => playTracks(tracks, song),
                          icon: Icon(
                            active ? Icons.graphic_eq : Icons.play_arrow,
                            size: 18,
                            color: active ? accent : null,
                          ),
                        ),
                      ),
                      for (final col in table.columns)
                        SizedBox(
                          width: widths[col],
                          child: Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: Row(
                              children: [
                                if (col == '歌名' &&
                                    !table.grouped &&
                                    widths[col]! >= 110) ...[
                                  widget.cover(song, 36),
                                  const SizedBox(width: 10),
                                ],
                                Expanded(
                                  child: Text(
                                    value(song, col),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: active && col == '歌名'
                                          ? accent
                                          : null,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      SizedBox(
                        width: 44,
                        child: PopupMenuButton<String>(
                          tooltip: '歌曲操作',
                          itemBuilder: (_) => actions(song),
                          onSelected: (action) => act(action, song),
                          icon: const Icon(Icons.more_horiz, size: 18),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }

        return Scrollbar(
          controller: horizontal,
          thumbVisibility: total > bounds.maxWidth,
          notificationPredicate: (notification) =>
              notification.metrics.axis == Axis.horizontal,
          child: SingleChildScrollView(
            controller: horizontal,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: math.max(total, bounds.maxWidth),
              child: Column(
                children: [
                  Row(
                    children: [
                      if (movable) const SizedBox(width: 30),
                      SizedBox(
                        width: 36,
                        child: Checkbox(
                          tristate: true,
                          value: selected.isEmpty
                              ? false
                              : selected.length == tracks.length
                              ? true
                              : null,
                          onChanged: tracks.isEmpty
                              ? null
                              : (_) => markAll(
                                  tracks,
                                  selected.length != tracks.length,
                                ),
                        ),
                      ),
                      const SizedBox(width: 40),
                      for (final col in table.columns)
                        header(col, widths[col]!),
                    ],
                  ),
                  Expanded(
                    child: tracks.isEmpty
                        ? Center(
                            child: Text(
                              model.catalog == null
                                  ? '正在读取项目…'
                                  : model.catalog!.tracks.isEmpty
                                  ? '将歌曲放入项目的music目录，曲库会自动更新'
                                  : model.playlist != null &&
                                        model.query.isEmpty
                                  ? '右键曲库中的歌曲，选择“添加到歌单”'
                                  : '没有匹配的歌曲',
                            ),
                          )
                        : movable
                        ? ReorderableListView.builder(
                            scrollController: vertical,
                            buildDefaultDragHandles: false,
                            itemExtent: 56,
                            itemCount: tracks.length,
                            itemBuilder: row,
                            onReorderItem: (from, to) {
                              final list = model.playlist;
                              if (list != null && model.canReorder) {
                                model.changeCollection(
                                  (saved) => saved.reorder(
                                    list.id,
                                    tracks.map(LibraryModel.idOf).toList(),
                                    from,
                                    to,
                                  ),
                                );
                              }
                            },
                          )
                        : ListView.builder(
                            controller: vertical,
                            itemCount: tracks.length,
                            itemBuilder: row,
                            itemExtentBuilder: (index, dimensions) =>
                                groupAt.contains(index) ? 104 : 56,
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // 搜索和切换库时清空旧选择，避免批量操作修改已经不可见的歌曲。
  @override
  Widget build(BuildContext context) {
    final visible = model.visible;
    if (scope != model.scope) {
      group = null;
      scope = model.scope;
      selected.clear();
      anchor = null;
    }
    // 播放状态变更时复用已分组的只读视图，避免反复拆分歌手名。
    if (groupedSource != (visible, view)) {
      groupedSource = (visible, view);
      groups = view == BrowseView.list ? {} : groupTracks(visible, view);
    }
    final wall = view != BrowseView.list && group == null;
    final tracks = group == null ? visible : groups[group] ?? <Track>[];
    if (selected.isNotEmpty)
      selected.retainAll(tracks.map(LibraryModel.idOf).toSet());
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              if (MediaQuery.sizeOf(context).width < 740) const DrawerButton(),
              Expanded(
                child: TextField(
                  controller: widget.search,
                  onChanged: (query) => setState(() {
                    selected.clear();
                    model.query = query;
                    if (vertical.hasClients) vertical.jumpTo(0);
                  }),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: model.query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空搜索',
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => setState(() {
                              widget.search.clear();
                              model.query = '';
                              selected.clear();
                              if (vertical.hasClients) vertical.jumpTo(0);
                            }),
                          ),
                    hintText: '搜索歌曲、歌手、专辑',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              IconButton(
                tooltip: '高级筛选',
                isSelected: model.temporaryFilter != null,
                selectedIcon: Badge(
                  label: Text('${model.temporaryFilter?.criteria.length ?? 0}'),
                  child: const Icon(Icons.filter_alt),
                ),
                icon: const Icon(Icons.filter_alt_outlined),
                onPressed: model.catalog == null ? null : editFilter,
              ),
              IconButton(
                tooltip: '定位正在播放',
                onPressed: model.current == null ? null : locate,
                icon: const Icon(Icons.my_location_outlined),
              ),
              IconButton(
                tooltip: '资源管理中心',
                onPressed: model.catalog == null
                    ? null
                    : () => resourceReport(context, model),
                icon: const Icon(Icons.folder_open_outlined),
              ),
              IconButton(
                tooltip: model.lastScan == null
                    ? '刷新'
                    : '刷新（核对${model.lastScan!.checked}个文件，读取${model.lastScan!.tagReads}首）',
                onPressed: model.refresh,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: '切换深浅主题',
                onPressed: model.toggleTheme,
                icon: Icon(
                  model.dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          viewBar(wall ? groups.length : tracks.length),
          if (model.temporaryFilter case final rule?)
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    style: TextButton.styleFrom(
                      alignment: Alignment.centerLeft,
                    ),
                    onPressed: editFilter,
                    child: Text(
                      '${rule.matchAll ? "全部" : "任一"} · ${rule.criteria.map((r) => r.field.label + r.comparison.label + (r.comparison.unary
                              ? ""
                              : r.field.flag
                              ? (r.value == "yes" ? "是" : "否")
                              : r.value)).join("、")}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '清除筛选',
                  onPressed: () => model.applyFilter(null),
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  selected.isEmpty ? model.heading : '已选${selected.length}首',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (selected.isNotEmpty) ...[
                IconButton(
                  tooltip: '导出选中歌曲',
                  icon: const Icon(Icons.drive_file_move_outline),
                  onPressed: () => showExport(
                    context,
                    model,
                    tracks.where((song) => selected.contains(song.id)).toList(),
                  ),
                ),
                IconButton(
                  tooltip: '添加选中歌曲到歌单',
                  onPressed: () => addToPlaylist(
                    context,
                    model,
                    tracks
                        .where((song) => selected.contains(song.id))
                        .map(LibraryModel.idOf)
                        .toList(),
                  ),
                  icon: const Icon(Icons.playlist_add),
                ),
                IconButton(
                  tooltip: '取消选择',
                  onPressed: () => markAll(tracks, false),
                  icon: const Icon(Icons.close),
                ),
                FilledButton(
                  onPressed: () => editTracks(
                    context,
                    model,
                    tracks.where((t) => selected.contains(t.id)).toList(),
                  ),
                  child: Text(selected.length == 1 ? '编辑属性' : '批量编辑'),
                ),
              ] else
                FilledButton(
                  onPressed: tracks.isEmpty ? null : () => playTracks(tracks),
                  child: const Text('播放全部'),
                ),
              if (!wall &&
                  selected.isEmpty &&
                  model.view != CollectionView.library &&
                  (table.sort != '默认顺序' || table.grouped))
                IconButton(
                  tooltip: '恢复默认顺序',
                  onPressed: model.restoreOrder,
                  icon: const Icon(Icons.sort_rounded),
                ),
              if (!wall && selected.isEmpty)
                IconButton(
                  tooltip: table.grouped ? '取消分组' : '按专辑分组',
                  onPressed: () {
                    table.grouped = !table.grouped;
                    model.saveView();
                  },
                  icon: Icon(
                    Icons.album_outlined,
                    color: table.grouped
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                ),
              if (!wall && selected.isEmpty) columnsMenu(),
            ],
          ),
          Expanded(
            child: wall && model.catalog != null
                ? MusicWall(
                    key: ValueKey((scope, model.query)),
                    view: view,
                    groups: groups,
                    covers: model.catalog!.covers,
                    cover: widget.cover,
                    open: (name) => browse(view, name),
                    play: playTracks,
                  )
                : Focus(
                    focusNode: keyboard,
                    onKeyEvent: (node, event) {
                      if (event is KeyDownEvent &&
                          HardwareKeyboard.instance.isControlPressed &&
                          event.logicalKey == LogicalKeyboardKey.keyA) {
                        markAll(tracks, true);
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: grid(tracks),
                  ),
          ),
        ],
      ),
    );
  }
}
