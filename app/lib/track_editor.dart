// 文件名：track_editor.dart。功能：编辑单曲属性、批量标签与资源绑定。用途：分离项目内保存、差异预览和用户确认写回。
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'lyric_studio.dart';
import 'library_model.dart';
import 'playback_bar.dart';
import 'tag_header.dart';

// 格式和数值共享同一显示逻辑，未知位深和码率不显示为零。
String technical(Track song, String name) {
  final raw = song.raw;
  final ms = int.tryParse(raw['duration'] ?? '') ?? 0;
  return switch (name) {
    '格式' => path.extension(song.file).substring(1).toUpperCase(),
    '时长' => ms == 0 ? '—' : playbackTime(ms),
    '码率' => ms == 0 ? '—' : '${raw['bitrate']}kbps',
    '采样率' =>
      (int.tryParse(raw['sampleRate'] ?? '') ?? 0) == 0
          ? '—'
          : '${raw['sampleRate']}Hz',
    '位深' => raw['bits'] == null ? '—' : '${raw['bits']}bit',
    '文件大小' => '${(song.bytes / 1048576).toStringAsFixed(1)}MB',
    _ => '—',
  };
}

// 确认保存后才显示成功提示，关闭对话框不会丢弃正在执行的写入。
Future<void> editTracks(
  BuildContext context,
  LibraryModel model,
  List<Track> songs,
) async {
  if (songs.isEmpty) return;
  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => TrackEditor(model, songs),
  );
  if (result != null && context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(result)));
  }
}

class TrackEditor extends StatefulWidget {
  final LibraryModel model;
  final List<Track> songs;
  // 保存本次选择的稳定快照，避免扫描或切歌改变编辑对象。
  const TrackEditor(this.model, this.songs, {super.key});
  // 只在编辑窗口存在期间持有输入控制器。
  @override
  State<TrackEditor> createState() => _TrackEditorState();
}

class _TrackEditorState extends State<TrackEditor> {
  final inputs = <String, TextEditingController>{};
  final included = <String>{}, mixed = <String>{};
  bool write = false, saving = false;
  String? cover, lyric;
  String error = '';
  // 单曲模式使用原有手动绑定，批量模式始终保留每首歌各自的绑定。
  Track get first => widget.songs.first;
  // 批量字段需要明确选中，未勾选字段即使输入相同也不写入。
  bool get batch => widget.songs.length > 1;

  // 多值字段留空并显示差异提示，防止误用第一首歌覆盖所有歌曲。
  @override
  void initState() {
    super.initState();
    cover = first.manualCover;
    lyric = first.manualLyric;
    for (final key in tagLabels.keys) {
      final values = widget.songs.map((song) => song.value(key)).toSet();
      if (values.length > 1) mixed.add(key);
      inputs[key] = TextEditingController(
        text: values.length == 1 ? values.first : '',
      );
    }
  }

  // 随弹窗卸载释放全部文本控制器。
  @override
  void dispose() {
    for (final input in inputs.values) {
      input.dispose();
    }
    super.dispose();
  }

  // 生成最小差异，单曲写回时允许把先前仅存于项目的修正同步到文件。
  Map<String, String> patch() {
    final result = <String, String>{};
    for (final entry in inputs.entries) {
      final key = entry.key, value = entry.value.text.trim();
      if (batch
          ? included.contains(key)
          : value != first.value(key) ||
                write && first.overrides.contains(key)) {
        result[key] = value;
      }
    }
    return result;
  }

  // 逐首列出将要修改的实际文件字段，任何替换之前都必须再次确认。
  Future<bool> confirm(Map<String, String> changes) async {
    final differences = <String>[];
    for (final song in widget.songs) {
      final fields = <String>[];
      for (final e in changes.entries) {
        final before = song.raw[e.key] ?? '';
        if (before != e.value)
          fields.add(
            '${tagLabels[e.key]}  ${before.isEmpty ? '（空）' : before} → ${e.value.isEmpty ? '（清空）' : e.value}',
          );
      }
      if (fields.isNotEmpty) differences.add([song.file, ...fields].join('\n'));
    }
    if (differences.isEmpty) throw StateError('没有需要写回的差异，可取消勾选后保存至项目。');
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('确认写回${differences.length}个音频文件'),
            content: SizedBox(
              width: 520,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '原件将备份至项目的.diylisten-backups目录。仅修改下列文字标签，歌词、封面绑定和评分留在项目内。',
                  ),
                  const Divider(),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: differences.length,
                      separatorBuilder: (_, _) => const Divider(),
                      itemBuilder: (_, i) => SelectableText(differences[i]),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('返回修改'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('备份并写回'),
              ),
            ],
          ),
        ) ??
        false;
  }

  // 失败时留在原窗口，保留输入并显示原因，允许改为仅保存项目。
  Future<void> save() async {
    if (saving) return;
    final changes = patch();
    try {
      if (batch && changes.isEmpty) throw StateError('请勾选要批量修改的属性');
      validateTags(changes);
      if (write && !await confirm(changes)) return;
      if (!mounted) return;
      setState(() {
        saving = true;
        error = '';
      });
      final backup = await widget.model.updateTracks(
        widget.songs,
        changes,
        write: write,
        cover: cover,
        lyric: lyric,
      );
      if (mounted)
        Navigator.pop(
          context,
          backup == null
              ? '已保存${widget.songs.length}首歌曲的项目属性'
              : '标签已写回，原件备份位于$backup',
        );
    } catch (problem) {
      if (mounted)
        setState(() {
          saving = false;
          error = problem.toString();
        });
    }
  }

  // 单曲预览只读取输入草稿，命中冲突的候选优先列出并标明来源。
  Widget binding(
    String label,
    ResourceIndex index,
    String? selected,
    Binding result,
    Map<String, List<String>> levels,
    ValueChanged<String?> change,
  ) {
    final candidates = <String>{};
    for (final names in levels.values) {
      for (final name in names) {
        if (name.isNotEmpty)
          candidates.addAll(index.entries[keyOf(name)] ?? []);
      }
    }
    final options = {...candidates, ...index.files, ?selected}..remove('');
    return DropdownButtonFormField<String>(
      key: ValueKey((label, selected)),
      isExpanded: true,
      initialValue: selected ?? '@auto',
      decoration: InputDecoration(
        labelText: '$label · ${result.reason}',
        isDense: true,
        border: const OutlineInputBorder(),
      ),
      items: [
        DropdownMenuItem(
          value: '@auto',
          child: Text(
            selected == null
                ? '自动识别  ${result.file ?? result.reason}'
                : '恢复自动识别',
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const DropdownMenuItem(value: '', child: Text('解除绑定')),
        for (final file in options)
          DropdownMenuItem(
            value: file,
            child: Text(
              '${candidates.contains(file) ? '候选 · ' : ''}$file',
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (value) =>
          setState(() => change(value == '@auto' ? null : value)),
    );
  }

  // 以当前输入重新计算歌词、专辑与歌手回退，不提前修改真实曲目。
  Widget resources() {
    final catalog = widget.model.catalog!;
    final draft =
        Track(
            first.file,
            inputs['title']!.text.trim(),
            inputs['artist']!.text.trim(),
            inputs['album']!.text.trim(),
          )
          ..manualLyric = lyric
          ..manualCover = cover
          ..raw = first.raw;
    draft.tagsEdited =
        first.tagsEdited ||
        draft.title != first.title ||
        draft.artist != first.artist;
    return Column(
      children: [
        binding(
          '歌词',
          catalog.lyrics,
          lyric,
          draft.lyric(catalog.lyrics),
          draft.lyricKeys,
          (value) => lyric = value,
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: saving
                ? null
                : () async {
                    final result = await showLyricStudio(
                      context,
                      widget.model,
                      widget.model.find(first.id) ?? first,
                    );
                    if (mounted && result != null)
                      setState(() => lyric = result);
                  },
            icon: const Icon(Icons.lyrics_outlined),
            label: const Text('搜索或制作歌词'),
          ),
        ),
        binding(
          '封面',
          catalog.covers,
          cover,
          draft.cover(catalog.covers),
          draft.coverKeys,
          (value) => cover = value,
        ),
      ],
    );
  }

  // 单曲可直接修改，批量先选择字段，避免将不同歌名意外设为同一值。
  Widget field(String key) => Row(
    children: [
      if (batch)
        Checkbox(
          value: included.contains(key),
          onChanged: (checked) => setState(() {
            if (checked == true) {
              included.add(key);
            } else {
              included.remove(key);
            }
          }),
        ),
      Expanded(
        child: TextField(
          controller: inputs[key],
          enabled: !batch || included.contains(key),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: tagLabels[key],
            hintText: mixed.contains(key) ? '多种值' : '',
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      ),
    ],
  );

  // 长路径和大量字段置于滚动区，保存动作始终留在底部。
  @override
  Widget build(BuildContext context) {
    final writable = widget.songs.every((song) => song.raw['writable'] == '1');
    final theme = Theme.of(context);
    return PopScope(
      canPop: !saving,
      child: Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  batch ? '批量编辑 · ${widget.songs.length}首歌曲' : '编辑属性',
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                if (batch)
                  const Text('只更新勾选的字段。勾选后留空将清除对应值。')
                else ...[
                  SelectableText(
                    first.file,
                    maxLines: 1,
                    style: theme.textTheme.bodySmall,
                  ),
                  Text(
                    [
                      for (final item in [
                        '格式',
                        '时长',
                        '码率',
                        '采样率',
                        '位深',
                        '文件大小',
                      ])
                        technical(first, item),
                    ].join('  ·  '),
                    style: TextStyle(color: theme.colorScheme.primary),
                  ),
                ],
                const SizedBox(height: 14),
                Flexible(
                  child: AbsorbPointer(
                    absorbing: saving,
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          for (int i = 0; i < tagLabels.length; i += 2)
                            Padding(
                              padding: const EdgeInsets.only(top: 7, bottom: 9),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: field(tagLabels.keys.elementAt(i)),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: field(
                                      tagLabels.keys.elementAt(i + 1),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (!batch) ...[
                            const SizedBox(height: 9),
                            resources(),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                if (error.isNotEmpty)
                  Text(
                    error,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                if (saving) const LinearProgressIndicator(),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Checkbox(
                          value: write,
                          onChanged: !writable || saving
                              ? null
                              : (value) => setState(() => write = value!),
                        ),
                        Text(writable ? '同时写回音频标签' : '此选择仅支持项目内保存'),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          onPressed: saving
                              ? null
                              : () => Navigator.pop(context),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: saving ? null : save,
                          child: Text(
                            saving
                                ? '正在保存…'
                                : write
                                ? '预览写回'
                                : '保存到项目',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
