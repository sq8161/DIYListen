// 文件名：collection_panel.dart。功能：展示个人导航、歌单操作与重复歌曲核对。用途：从侧栏、歌曲右键菜单和多选工具条整理本地曲库。
import 'package:material_ui/material_ui.dart';
import 'collections.dart';
import 'library_model.dart';
import 'report_panel.dart';
import 'playlist_dialog.dart';
import 'history_panel.dart';

// 输入框内提示重名或非法名称，避免保存失败后丢失用户输入。
Future<int?> namePlaylist(
  BuildContext context,
  LibraryModel model, {
  SongList? list,
}) {
  var name = list?.name ?? '';
  String? error;
  return showDialog<int>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, redraw) {
        // 创建和重命名走同一条验证路径，只有提交成功后才关闭弹窗。
        void submit() {
          try {
            final id = model.savePlaylistName(name, id: list?.id);
            Navigator.pop(context, id);
          } on FormatException catch (failure) {
            redraw(() => error = failure.message);
          } catch (failure) {
            redraw(() => error = '无法保存歌单：$failure');
          }
        }

        return AlertDialog(
          title: Text(list == null ? '新建歌单' : '重命名歌单'),
          content: SizedBox(
            width: 330,
            child: TextFormField(
              initialValue: name,
              autofocus: true,
              maxLength: 40,
              decoration: InputDecoration(
                labelText: '歌单名称',
                errorText: error,
                border: const OutlineInputBorder(),
              ),
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: submit, child: const Text('保存')),
          ],
        );
      },
    ),
  );
}

// 保存当前多选快照。添加到已有歌单或新歌单都不改变浏览位置和当前播放队列。
Future<void> addToPlaylist(
  BuildContext context,
  LibraryModel model,
  List<int> ids,
) async {
  final saved = model.collections!;
  int? target = await showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('添加${ids.length}首歌曲到歌单'),
      children: [
        ListTile(
          leading: const Icon(Icons.playlist_add_rounded),
          title: const Text('新建歌单'),
          onTap: () => Navigator.pop(context, 0),
        ),
        for (final list in saved.lists.values)
          ListTile(
            leading: const Icon(Icons.queue_music),
            title: Text(list.name),
            trailing: Text('${list.ids.length}首'),
            onTap: () => Navigator.pop(context, list.id),
          ),
      ],
    ),
  );
  if (!context.mounted || target == null) return;
  if (target == 0) target = await namePlaylist(context, model);
  if (!context.mounted || target == null) return;
  final list = saved.lists[target];
  if (list == null) return;
  final merged = {...list.ids, ...ids.where(model.tracksById.containsKey)};
  final count = merged.length - list.ids.length;
  if (model.changeCollection((saved) => saved.replace(list.id, merged))) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(count == 0 ? '所选歌曲已在歌单中' : '已添加$count首到“${list.name}”'),
        ),
      );
  }
}

// 确认只移除歌单及关联，不删除磁盘上的歌曲和资源。
Future<void> managePlaylist(
  BuildContext context,
  LibraryModel model,
  SongList list,
  String action,
  TextEditingController search,
) async {
  if (action == 'rename') {
    await namePlaylist(context, model, list: list);
    return;
  }
  if (action == 'export') {
    await saveSongList(context, model, list);
    return;
  }
  if (action != 'remove') return;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('移除歌单？'),
      content: Text('将移除“${list.name}”及其歌曲顺序。音乐文件、收藏和播放记录都会保留。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('移除歌单'),
        ),
      ],
    ),
  );
  if (context.mounted && confirmed == true) {
    if (model.playlistId == list.id) search.clear();
    model.changeCollection((saved) => saved.remove(list.id));
  }
}

// 对照完整相对路径和文件大小，只给相同内容的副本提供折叠操作，不合并不同录音版本。
void checkDuplicates(BuildContext context, LibraryModel model) {
  bool similar = false;
  showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, redraw) {
        final groups = duplicateGroups(
          model.tracksById.values,
          similar: similar,
        );
        return Dialog(
          child: SizedBox(
            width: 720,
            height: 530,
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '重复歌曲检查',
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final option in [false, true])
                        ChoiceChip(
                          selected: option == similar,
                          label: Text(option ? '同歌名与歌手' : '文件完全相同'),
                          onSelected: (_) => redraw(() => similar = option),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    similar
                        ? '共${groups.length}组。可能包含现场版、不同音质或标签差异，请根据路径核对。'
                        : '共${groups.length}组。折叠仅影响普通媒体库，不会删除文件或改动歌单。',
                  ),
                  const Divider(height: 24),
                  Expanded(
                    child: groups.isEmpty
                        ? const Center(child: Text('没有发现匹配的重复歌曲'))
                        : ListView.builder(
                            itemCount: groups.length,
                            itemBuilder: (context, index) {
                              final group = groups[index];
                              final digest = group.first.digest;
                              final kept = model.collections!.preferred[digest];
                              return Card(
                                child: Column(
                                  children: [
                                    ListTile(
                                      title: Text(
                                        '${group.first.title} · ${group.first.artist}',
                                      ),
                                      subtitle: Text('${group.length}个文件'),
                                      trailing: similar || kept == null
                                          ? null
                                          : TextButton(
                                              onPressed: () {
                                                model.changeCollection(
                                                  (saved) => saved.prefer(
                                                    digest,
                                                    null,
                                                  ),
                                                );
                                                redraw(() {});
                                              },
                                              child: const Text('显示全部副本'),
                                            ),
                                    ),
                                    for (final song in group)
                                      ListTile(
                                        dense: true,
                                        title: SelectableText(song.file),
                                        subtitle: Text(
                                          '${song.album} · ${(song.bytes / 1048576).toStringAsFixed(2)}MB',
                                        ),
                                        trailing: similar
                                            ? null
                                            : OutlinedButton(
                                                onPressed: kept == song.id
                                                    ? null
                                                    : () {
                                                        model.changeCollection(
                                                          (saved) =>
                                                              saved.prefer(
                                                                digest,
                                                                song.id,
                                                              ),
                                                        );
                                                        redraw(() {});
                                                      },
                                                child: Text(
                                                  kept == song.id
                                                      ? '已选用'
                                                      : '只显示此份',
                                                ),
                                              ),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

// 把常用视图、个人报告和歌单加入原有导航，窄侧栏使用紧凑图标和省略标题。
List<Widget> personalNavigation(
  BuildContext context,
  LibraryModel model,
  TextEditingController search,
) {
  final saved = model.collections;
  if (saved == null) return [];
  final accent = Theme.of(context).colorScheme.primary;
  // 导航只切换浏览范围，清空搜索词，播放器仍使用之前的快照。
  void select(CollectionView section, {int? id}) {
    search.clear();
    model.choose('', section: section, list: id);
    if (Scaffold.maybeOf(context)?.isDrawerOpen == true)
      Scaffold.of(context).closeDrawer();
  }

  // 统一高亮、命中范围和窄窗口文字裁切。
  Widget item(
    IconData icon,
    String title,
    VoidCallback action, {
    bool selected = false,
    Widget? trailing,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 10),
    minLeadingWidth: 18,
    horizontalTitleGap: 8,
    dense: true,
    visualDensity: VisualDensity.compact,
    leading: Icon(icon, size: 18),
    selected: selected,
    selectedTileColor: accent.withValues(alpha: .12),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    title: Tooltip(
      message: title,
      child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    trailing: trailing,
    onTap: action,
  );
  return [
    for (final (section, icon) in [
      (CollectionView.favorites, Icons.favorite_border_rounded),
      (CollectionView.recent, Icons.history_rounded),
      (CollectionView.added, Icons.library_add_outlined),
    ])
      item(
        icon,
        section.title,
        () => select(section),
        selected: model.view == section,
      ),
    item(
      Icons.manage_history_rounded,
      '播放历史',
      () => openHistory(context, model),
    ),
    item(Icons.insights_rounded, '听歌报告', () => openReport(context, model)),
    item(Icons.copy_all_rounded, '重复歌曲', () => checkDuplicates(context, model)),
    const Divider(),
    Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              '我的歌单',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: '导入歌单（M3U或M3U8）',
            color: accent,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.playlist_add_rounded, size: 19),
            onPressed: () async {
              final id = await importSongList(context, model);
              if (context.mounted && id != null)
                select(CollectionView.playlist, id: id);
            },
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: '新建歌单',
            color: accent,
            icon: const Icon(Icons.add, size: 20),
            onPressed: () async {
              final id = await namePlaylist(context, model);
              if (context.mounted && id != null)
                select(CollectionView.playlist, id: id);
            },
          ),
        ],
      ),
    ),
    for (final list in saved.lists.values)
      item(
        Icons.queue_music_rounded,
        list.name,
        () => select(CollectionView.playlist, id: list.id),
        selected: model.playlistId == list.id,
        trailing: PopupMenuButton<String>(
          tooltip: '管理歌单',
          icon: const Icon(Icons.more_horiz, size: 17),
          padding: EdgeInsets.zero,
          onSelected: (action) =>
              managePlaylist(context, model, list, action, search),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'rename', child: Text('重命名')),
            PopupMenuItem(value: 'export', child: Text('导出歌单（M3U8）')),
            PopupMenuItem(value: 'remove', child: Text('移除歌单')),
          ],
        ),
      ),
  ];
}
