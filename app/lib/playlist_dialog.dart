// 文件名：playlist_dialog.dart。功能：预览、核对与导入导出本地歌单。用途：从侧栏交换播放顺序，保留原有歌单和播放快照。
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'collections.dart';
import 'desktop_settings.dart';
import 'library_model.dart';
import 'playlist_files.dart';

// 只读取用户主动选择的歌单，打开预览前不修改数据库，取消时继续浏览原列表。
Future<int?> importSongList(BuildContext context, LibraryModel model) async {
  try {
    final selected = await DesktopController.channel.invokeMethod<String>(
      'playlistFile',
    );
    if (selected == null || !context.mounted) return null;
    final contents = await readPlaylist(File(selected));
    if (!context.mounted || model.closed) return null;
    final preview = parsePlaylist(
      contents,
      selected,
      model.root,
      model.tracksById.values,
    );
    final name = path
        .basenameWithoutExtension(selected)
        .replaceFirst(RegExp(r'^DIYListen - '), '');
    return await showDialog<int>(
      context: context,
      builder: (_) => PlaylistDialog(model, preview, name),
    );
  } catch (error) {
    if (!model.closed)
      model.showError(
        error is FormatException ? error.message : '读取歌单失败：$error',
      );
    return null;
  }
}

// 导出使用歌单原顺序，即使当前页面有筛选也不漏掉在线成员。明确报告跳过的离线歌曲。
Future<void> saveSongList(
  BuildContext context,
  LibraryModel model,
  SongList list,
) async {
  try {
    final songs = list.ids.map(model.find).whereType<Track>().toList();
    if (songs.isEmpty) throw const FormatException('没有可导出的在线歌曲');
    final folder = await DesktopController.channel.invokeMethod<String>(
      'folder',
    );
    if (folder == null || !context.mounted) return;
    final output = await exportPlaylist(model.root, folder, list.name, songs);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('歌单导出完成'),
        content: SelectableText(
          '已导出${songs.length}首，跳过${list.ids.length - songs.length}首离线歌曲。歌单只记录路径，不包含音频文件。\n\n${output.path}',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  } catch (error) {
    if (!model.closed)
      model.showError(
        error is FormatException ? error.message : '导出歌单失败：$error',
      );
  }
}

class PlaylistDialog extends StatefulWidget {
  final LibraryModel model;
  final PlaylistPreview preview;
  final String initialName;
  // 同名和路径失效的条目保留在预览中，未确认的候选不进入歌单。
  const PlaylistDialog(this.model, this.preview, this.initialName, {super.key});
  // 用户的逐条选择只在本次弹窗内有效。
  @override
  State<PlaylistDialog> createState() => _PlaylistDialogState();
}

class _PlaylistDialogState extends State<PlaylistDialog> {
  late String name = widget.initialName;
  String error = '';
  bool pendingOnly = false;

  // 重新核对音频身份，扫描期间文件被替换时禁止使用旧的预览。
  void submit() {
    final model = widget.model, songs = widget.preview.selected;
    try {
      if (model.closed || model.restoring || model.writing)
        throw const FormatException('曲库正在更新，请稍后重试');
      for (final song in songs) {
        final current = model.find(song.id);
        if (current == null ||
            current.digest != song.digest ||
            current.file != song.file) {
          throw const FormatException('歌曲已变化，请重新导入核对');
        }
      }
      final id = model.collections!.importList(
        name,
        songs.map(LibraryModel.idOf),
      );
      model.invalidateLibrary();
      Navigator.pop(context, id);
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
    } catch (failure) {
      setState(() => error = '无法创建歌单：$failure');
    }
  }

  // 弹出候选的实际目录和标签，让不同版本和同名文件可以明确区分。
  Future<void> resolve(PlaylistEntry entry) async {
    final selected = await showDialog<Track>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('选择曲库中的文件'),
        content: SizedBox(
          width: 480,
          height: 310,
          child: ListView.builder(
            itemCount: entry.choices.length,
            itemBuilder: (_, index) {
              final song = entry.choices[index];
              return ListTile(
                title: Text('${song.artist} · ${song.title}'),
                subtitle: Text(song.file),
                onTap: () => Navigator.pop(dialog, song),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (mounted && selected != null) setState(() => entry.selected = selected);
  }

  // 预览只构建可见条目，按原顺序标出重复项，手动取消前一条时后续同曲自动保留。
  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final seen = <int>{};
    final duplicates = <PlaylistEntry>{};
    final unresolved = <PlaylistEntry>[];
    int missing = 0;
    for (final entry in preview.entries) {
      final song = entry.selected;
      if (song == null) {
        if (entry.choices.isEmpty) missing++;
        unresolved.add(entry);
      } else if (!seen.add(song.id)) {
        duplicates.add(entry);
      }
    }
    final rows = pendingOnly ? unresolved : preview.entries;
    return AlertDialog(
      title: const Text('导入歌单'),
      content: SizedBox(
        width: 580,
        height: 410,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              initialValue: name,
              decoration: InputDecoration(
                labelText: '新歌单名称',
                errorText: error.isEmpty ? null : error,
              ),
              onChanged: (value) {
                name = value;
                if (error.isNotEmpty) setState(() => error = '');
              },
            ),
            const SizedBox(height: 12),
            Text(
              '已选${seen.length}首 · 重复${duplicates.length} · 待选${unresolved.length - missing} · 缺失$missing · 忽略${preview.ignored}',
            ),
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('仅查看待选和缺失项'),
              value: pendingOnly,
              onChanged: (flag) => setState(() => pendingOnly = flag ?? false),
            ),
            const Divider(height: 1),
            Expanded(
              child: rows.isEmpty
                  ? Center(child: Text(pendingOnly ? '没有待处理条目' : '没有可用的本地歌曲路径'))
                  : ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (_, index) {
                        final entry = rows[index], song = entry.selected;
                        final missing = entry.choices.isEmpty;
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Checkbox(
                            value: song != null,
                            onChanged: missing
                                ? null
                                : (checked) {
                                    if (checked == true) {
                                      resolve(entry);
                                    } else {
                                      setState(() => entry.selected = null);
                                    }
                                  },
                          ),
                          title: Tooltip(
                            message: entry.source,
                            child: Text(
                              entry.source,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          subtitle: Text(
                            song == null
                                ? (missing ? '曲库中未找到，跳过' : '待确认，未选择时跳过')
                                : '${duplicates.contains(entry) ? "重复跳过 · " : ""}${song.file}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: missing
                              ? null
                              : TextButton(
                                  onPressed: () => resolve(entry),
                                  child: Text(song == null ? '选择' : '核对'),
                                ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: seen.isEmpty ? null : submit,
          child: Text('导入${seen.length}首'),
        ),
      ],
    );
  }
}
