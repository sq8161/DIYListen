// 文件名：lyric_studio.dart。功能：检索、试听和编辑歌词时间轴。用途：让缺词歌曲通过同一个草稿完成预览和绑定。
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show Player, Media;
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'desktop_settings.dart';
import 'library_model.dart';

import 'lyric_alignment.dart';
import 'lyric_workshop.dart';
import 'lyrics.dart';

// 关闭工坊时向属性页返回已绑定的新路径，防止再次保存属性时覆盖它。
Future<String?> showLyricStudio(
  BuildContext context,
  LibraryModel model,
  Track song, {
  List<LyricMatch> matches = const [],
}) => showDialog<String>(
  context: context,
  barrierDismissible: false,
  builder: (_) => LyricStudio(model, song, matches),
);

class LyricStudio extends StatefulWidget {
  final LibraryModel model;
  final Track song;
  final List<LyricMatch> matches;
  // 批量查词结果可以直接进入同一编辑器，不发起第二次查询。
  const LyricStudio(this.model, this.song, this.matches, {super.key});
  // 将试听和草稿限制在当前窗口。
  @override
  State<LyricStudio> createState() => _StudioState();
}

class _StudioState extends State<LyricStudio> {
  final search = LyricSearch();
  final draft = LyricDraft();
  final scroll = ScrollController();
  final keys = FocusNode();
  late final title = TextEditingController(text: widget.song.title);
  late final artist = TextEditingController(text: widget.song.artist);
  late final audio = (
    file: path.join(widget.model.root, widget.song.file),
    library: widget.model.audio.library,
    durationMs: durationOfSong(widget.song),
  );
  late List<LyricMatch> matches = widget.matches;
  late int length = audio.durationMs;
  List<double> wave = [];
  Player? preview;
  StreamSubscription<Duration>? positions;
  StreamSubscription<bool>? playing;
  int? resumeTicket;
  int position = 0, begin = 0;
  int? end;
  double speed = 1;
  bool running = false,
      busy = false,
      loading = false,
      enhanced = true,
      aligning = false;
  String message = '点击歌词选行，按Enter标记时间，按空格试听';
  String hint = '仅发送歌名和歌手，不上传音频';
  // 读取当前草稿的不可变行，历史回退不会影响其他窗口。
  List<LyricLine> get lines => draft.frame.lines;
  // 当前行与播放器位置分离，方便等待下一句起唱。
  int get index => draft.frame.cursor;

  // 本地绑定优先，打开窗口不会联网或改变主播放器。
  @override
  void initState() {
    super.initState();
    final file = widget.song.lyric(widget.model.catalog!.lyrics).file;
    if (file != null) {
      try {
        draft.frame = (
          lines: draftLines(
            File(path.join(widget.model.root, file)).readAsStringSync(),
          ),
          cursor: 0,
          origin: null,
        );
      } catch (_) {
        message = '无法读取当前歌词，可以另存新文件';
      }
    }
    loadWave();
  }

  // 静音解码不占用主播放队列。长音频仍可使用常规进度条。
  Future<void> loadWave() async {
    if (length > 1200000) return;
    try {
      final peaks = await compute(songWave, audio);
      if (mounted) setState(() => wave = peaks);
    } catch (_) {
      /* 解码失败时保留原有进度条。 */
    }
  }

  // 试听只暂停原来的播放会话，不改变队列、统计和断点。
  Future<void> listen({int? seek}) async {
    if (loading) return;
    keys.requestFocus();
    loading = true;
    try {
      final model = widget.model;
      if (seek == null && !running && model.player.state.playing) {
        resumeTicket = model.request;
        await model.player.pause();
      }
      if (!mounted) return;
      final player = preview ??= Player();
      if (positions == null) {
        await player.open(Media(Uri.file(audio.file).toString()), play: false);
        if (!mounted) return;
        await player.setVolume(model.muted ? 0 : model.volume);
        await player.setRate(speed);
        if (!mounted) return;
        positions = player.stream.position.listen((time) {
          if (!mounted) return;
          final duration = player.state.duration.inMilliseconds;
          setState(() {
            if (duration > 0) length = duration;
            position = time.inMilliseconds;
          });
        });
        playing = player.stream.playing.listen((value) {
          if (mounted) setState(() => running = value);
        });
      }
      if (seek != null) {
        await player.seek(Duration(milliseconds: seek));
        if (mounted) setState(() => position = seek);
      } else {
        await player.playOrPause();
      }
    } catch (_) {
      if (mounted) setState(() => message = '试听失败，请检查音频文件和输出设备');
    } finally {
      loading = false;
    }
  }

  // 只恢复本窗口暂停过且仍为同一次播放的曲目。
  @override
  void dispose() {
    final model = widget.model;
    positions?.cancel();
    playing?.cancel();
    preview?.dispose();
    if (!model.closed &&
        resumeTicket == model.request &&
        !model.player.state.playing)
      unawaited(model.player.play());
    search.close();
    keys.dispose();
    scroll.dispose();
    title.dispose();
    artist.dispose();
    super.dispose();
  }

  // 打轴和撤销后让选中行留在视口中部，避免每个播放帧强制滚动。
  void reveal() {
    keys.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final target = index * 46.0 - scroll.position.viewportDimension / 2 + 23;
      scroll.jumpTo(target.clamp(0, scroll.position.maxScrollExtent));
    });
  }

  // 查词结果只在用户选取后替换草稿；网络错误不会清除已有内容。
  Future<void> lookup() async {
    if (busy) return;
    setState(() {
      busy = true;
      hint = '正在查询LRCLIB…';
      matches = [];
    });
    try {
      final found = await search.find(widget.song, title.text, artist.text);
      if (mounted)
        setState(() {
          matches = found;
          hint = found.isEmpty
              ? '未找到，试试修改歌名或粘贴文本'
              : '${found.length}个候选，点击预览并核对版本';
        });
    } catch (error) {
      if (mounted)
        setState(
          () => hint = error is FormatException
              ? error.message
              : '搜索失败，请检查网络或稍后再试',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // 文本和在线结果共用解析路径并加入撤销历史。
  void useText(String source, int? origin) {
    try {
      final parsed = draftLines(source);
      if (parsed.isEmpty) throw const FormatException('没有可用歌词');
      setState(() {
        draft.replace(parsed, origin: origin);
        message = parsed.any((l) => l.start < 0)
            ? '纯文本可自动对齐，也可以在每句起唱时按Enter'
            : '请试听核对版本和时间，确认后另存并绑定';
      });
      reveal();
    } on FormatException catch (error) {
      setState(() => message = error.message);
    }
  }

  // 使用系统对话框读取选中的UTF-8文本，限制文件类型和大小，不在项目外保存引用。
  Future<void> importFile(
    BuildContext dialog,
    TextEditingController input,
  ) async {
    try {
      final file = await DesktopController.channel.invokeMethod<String>(
        'lyricFile',
      );
      if (file == null || !dialog.mounted) return;
      if (!['.txt', '.lrc'].contains(path.extension(file).toLowerCase()) ||
          File(file).lengthSync() > 800000)
        throw const FormatException();
      input.text = File(file).readAsStringSync();
    } catch (_) {
      if (dialog.mounted)
        ScaffoldMessenger.of(dialog).showSnackBar(
          const SnackBar(content: Text('请选择800KB以内的UTF-8歌词或文本文件')),
        );
    }
  }

  // 支持批量粘贴、导入本地文本和直接修改毫秒标记，取消不影响时间轴。
  Future<void> edit() async {
    final input = TextEditingController(text: lyricText(lines));
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('粘贴或编辑歌词'),
        content: SizedBox(
          width: 620,
          height: 380,
          child: TextField(
            controller: input,
            autofocus: true,
            expands: true,
            minLines: null,
            maxLines: null,
            textAlignVertical: TextAlignVertical.top,
            decoration: const InputDecoration(
              hintText: '每行一句，或粘贴带时间的LRC内容',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => importFile(context, input),
            child: const Text('打开TXT或LRC'),
          ),
          TextButton(onPressed: input.clear, child: const Text('清空')),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, input.text),
            child: const Text('导入草稿'),
          ),
        ],
      ),
    );
    if (mounted && result != null) useText(result, null);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    input.dispose();
  }

  // 模型安装和丢弃草稿都须明确确认，不把关闭窗口视为同意。
  Future<bool> confirm(String caption, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(caption),
          content: SizedBox(width: 410, child: Text(body)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  // 仅将已有文字与本地音频对齐。使用已有的行时间约束片段，生成结果须试听。
  Future<void> align() async {
    if (lines.isEmpty || busy) return;
    if (!Platform.isWindows || length > 1200000) {
      setState(() => message = '自动对齐支持Windows上20分钟以内的中文歌曲');
      return;
    }
    setState(() {
      busy = true;
      aligning = true;
      message = '检查中文对齐组件…';
    });
    try {
      final home = alignmentHome();
      if (!await compute(validAlignmentKit, home)) {
        if (!mounted ||
            !await confirm(
              '下载中文对齐组件？',
              '首次使用需从GitHub下载约60MB的sherpa-onnx和普通话模型，保存在本机。仅在本地处理音频。伴奏、间奏可能导致偏差，请试听校正。',
              '下载并校验',
            )) {
          if (mounted) setState(() => message = '已取消，仍可手动打轴');
          return;
        }
        final client = await lyricClient();
        try {
          String last = '';
          await installAlignmentKit(client, home, (status) {
            if (status != last && mounted)
              setState(() => message = last = status);
          });
        } finally {
          client.close(force: true);
        }
      }
      if (!mounted) return;
      setState(() => message = '正在本机分析音频，生成中文逐字草稿…');
      final AlignmentJob job = (
        home: home,
        audio: audio,
        lines: lines.map((l) => l.text).toList(),
        start: begin,
        end: end,
        anchors: {
          for (final (i, line) in lines.indexed)
            if (line.start >= 0) i: line.start,
        },
      );
      final aligned = await compute(alignSong, job);
      if (mounted) {
        setState(() {
          draft.replace(aligned, origin: draft.frame.origin);
          enhanced = true;
          message = '已生成估算时间，请逐段试听。偏差较大时撤销并先标记各段首句';
        });
        reveal();
      }
    } catch (error) {
      if (mounted)
        setState(
          () => message = error is FormatException
              ? error.message
              : error is StateError
              ? '${error.message}'
              : '对齐失败，请检查网络、磁盘和音频文件',
        );
    } finally {
      if (mounted)
        setState(() {
          busy = false;
          aligning = false;
        });
    }
  }

  // 对当前行打点或按固定步长微调，保留原始逐字间距。
  void mark([int? shift]) {
    if (busy || lines.isEmpty) return;
    try {
      setState(() {
        final old = lines[index].start;
        final time = shift == null
            ? position
            : (old < 0 ? position : old) + shift;
        draft.stamp(time, advance: shift == null);
        message = '已标记 ${lyricClock(time)}，可用左右方向键微调选中行';
      });
      reveal();
    } on FormatException catch (error) {
      setState(() => message = error.message);
    }
  }

  // 保存前验证时间及音频身份，重复编辑产生独立文件。
  Future<void> save() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final text = exportLyrics(draft.frame, length, enhanced: enhanced);
      final file = await widget.model.bindLyrics(widget.song, text);
      if (mounted) Navigator.pop(context, file);
    } catch (error) {
      if (mounted)
        setState(
          () => message = error is FormatException ? error.message : '$error',
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // 返回前显式确认尚未保存的草稿。
  Future<void> leave() async {
    if (aligning) {
      if (await confirm('退出对齐？', '本次后台计算结束后会丢弃结果，未保存的编辑也会丢失。', '退出工坊') &&
          mounted)
        Navigator.pop(context);
      return;
    }
    if (busy) return;
    if (draft.past.isNotEmpty &&
        !await confirm('放弃本次编辑？', '草稿尚未保存，之前的歌词文件会保留。', '放弃草稿'))
      return;
    if (mounted) Navigator.pop(context);
  }

  // 快捷键只在时间轴获得焦点时生效，避免拦截歌名输入和编辑框的快捷键。
  KeyEventResult key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || busy) return KeyEventResult.ignored;
    final code = event.logicalKey;
    if (code == LogicalKeyboardKey.enter ||
        code == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) mark();
    } else if (code == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) listen();
    } else if (HardwareKeyboard.instance.isControlPressed &&
        (code == LogicalKeyboardKey.keyZ || code == LogicalKeyboardKey.keyY)) {
      undo(code == LogicalKeyboardKey.keyZ);
    } else if (HardwareKeyboard.instance.isControlPressed &&
        code == LogicalKeyboardKey.keyS) {
      save();
    } else if (code == LogicalKeyboardKey.arrowLeft ||
        code == LogicalKeyboardKey.arrowRight) {
      mark(
        (code == LogicalKeyboardKey.arrowLeft ? -1 : 1) *
            (HardwareKeyboard.instance.isShiftPressed ? 1000 : 100),
      );
    } else if (lines.isNotEmpty &&
        (code == LogicalKeyboardKey.arrowUp ||
            code == LogicalKeyboardKey.arrowDown)) {
      setState(
        () => draft.select(
          (index + (code == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(
            0,
            lines.length - 1,
          ),
        ),
      );
      reveal();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // 撤销、重做共用滚动恢复逻辑。
  void undo(bool back) {
    setState(() => draft.history(back));
    reveal();
  }

  // 固定显示歌手和时长，以便核对同名曲、现场版及艺名翻译。
  Widget sources() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: title,
        onSubmitted: (_) => lookup(),
        decoration: const InputDecoration(
          labelText: '歌名',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: artist,
        onSubmitted: (_) => lookup(),
        decoration: const InputDecoration(
          labelText: '歌手（可留空）',
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 10),
      FilledButton.tonalIcon(
        onPressed: busy ? null : lookup,
        icon: const Icon(Icons.search),
        label: const Text('搜索LRCLIB'),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(hint, style: Theme.of(context).textTheme.bodySmall),
      ),
      Expanded(
        child: ListView.builder(
          itemCount: matches.length,
          itemBuilder: (context, i) {
            final match = matches[i];
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              selected: draft.frame.origin == match.id,
              selectedTileColor: Theme.of(
                context,
              ).colorScheme.secondaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              title: Text(
                '${match.synced ? "同步" : "文本"} · ${match.title}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${match.artist} · ${lyricClock(match.seconds * 1000).split(".").first}\n${match.album}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: busy ? null : () => useText(match.source, match.id),
            );
          },
        ),
      ),
    ],
  );

  // 选中行为手动打点目标，播放高亮仅用于试听核验。
  Widget timeline() {
    final colors = Theme.of(context).colorScheme;
    final active = lines.lastIndexWhere(
      (l) => l.start >= 0 && l.start <= position,
    );
    if (lines.isEmpty)
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lyrics_outlined, color: colors.primary, size: 40),
            const SizedBox(height: 12),
            const Text('选择左侧候选，或粘贴已有歌词'),
            const SizedBox(height: 5),
            Text(
              '逐句打轴  ·  本地中文对齐  ·  试听校正',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );
    return ListView.builder(
      controller: scroll,
      itemCount: lines.length,
      itemExtent: 46,
      itemBuilder: (context, i) {
        final line = lines[i];
        return Material(
          color: i == index ? colors.secondaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: busy
                ? null
                : () {
                    keys.requestFocus();
                    setState(() => draft.select(i));
                  },
            child: Row(
              children: [
                SizedBox(
                  width: 36,
                  child: Center(
                    child: Text(
                      '${i + 1}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
                SizedBox(
                  width: 94,
                  child: Text(
                    lyricClock(line.start),
                    style: TextStyle(
                      fontSize: 13,
                      color: line.start < 0 ? colors.outline : colors.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Expanded(
                  child: Tooltip(
                    message: line.text,
                    child: Text(
                      line.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: active == i
                          ? TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.bold,
                            )
                          : null,
                    ),
                  ),
                ),
                if (line.start >= 0)
                  IconButton(
                    tooltip: '定位到本句',
                    onPressed: () => listen(seek: line.start),
                    icon: const Icon(Icons.play_circle_outline, size: 18),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  // 可视化当前试听位置和选定演唱区间，点击波形定位。
  Widget transport() {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        SizedBox(
          height: 40,
          child: LayoutBuilder(
            builder: (context, bounds) => MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) => listen(
                  seek: (details.localPosition.dx / bounds.maxWidth * length)
                      .round(),
                ),
                child: CustomPaint(
                  painter: _Wave(
                    wave,
                    length == 0 ? 0 : position / length,
                    colors.primary,
                    colors.outlineVariant,
                  ),
                  size: Size.infinite,
                ),
              ),
            ),
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            children: [
              IconButton.filled(
                tooltip: '空格播放或暂停',
                onPressed: () => listen(),
                icon: Icon(running ? Icons.pause : Icons.play_arrow),
              ),
              const SizedBox(width: 8),
              Text(
                '${lyricClock(position)} / ${lyricClock(length)}',
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 14),
              DropdownButton<double>(
                value: speed,
                items: [
                  for (final value in [.5, .75, 1.0])
                    DropdownMenuItem(value: value, child: Text('$value×')),
                ],
                onChanged: (value) {
                  setState(() => speed = value!);
                  preview?.setRate(speed);
                  keys.requestFocus();
                },
              ),
              const SizedBox(width: 14),
              TextButton(
                onPressed: busy ? null : () => setState(() => begin = position),
                child: Text('起唱 ${lyricClock(begin)}'),
              ),
              TextButton(
                onPressed: busy ? null : () => setState(() => end = position),
                child: Text('结束 ${lyricClock(end ?? length)}'),
              ),
              IconButton(
                tooltip: '恢复整首范围',
                onPressed: busy
                    ? null
                    : () => setState(() {
                        begin = 0;
                        end = null;
                      }),
                icon: const Icon(Icons.restart_alt),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: busy || lines.isEmpty ? null : () => mark(),
                icon: const Icon(Icons.keyboard_return),
                label: const Text('标记并前进'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // 左侧管理来源，右侧共用同一时间轴。最小窗口时压缩工具栏，保留列表滚动空间。
  @override
  Widget build(BuildContext context) {
    final canEdit = !busy && lines.isNotEmpty;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) leave();
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(14),
        child: SizedBox(
          width: 1030,
          height: 710,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.lyrics_outlined),
                    const SizedBox(width: 10),
                    Text('歌词工坊', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        '${widget.song.title}  ·  ${widget.song.artist}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (lines.any((l) => l.parts.isNotEmpty)) ...[
                      Checkbox(
                        value: enhanced,
                        onChanged: busy
                            ? null
                            : (value) => setState(() => enhanced = value!),
                      ),
                      const Text('逐字LRC'),
                      const SizedBox(width: 14),
                    ],
                    FilledButton(
                      onPressed: canEdit ? save : null,
                      child: const Text('另存并绑定'),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: busy && !aligning ? null : leave,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(flex: 3, child: sources()),
                      const VerticalDivider(width: 30),
                      Expanded(
                        flex: 7,
                        child: Focus(
                          focusNode: keys,
                          autofocus: true,
                          onKeyEvent: key,
                          child: Column(
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Row(
                                  children: [
                                    TextButton.icon(
                                      onPressed: busy ? null : edit,
                                      icon: const Icon(Icons.edit_note),
                                      label: const Text('粘贴或编辑'),
                                    ),
                                    FilledButton.tonalIcon(
                                      onPressed: canEdit ? align : null,
                                      icon: const Icon(Icons.auto_awesome),
                                      label: const Text('中文自动对齐'),
                                    ),
                                    IconButton(
                                      tooltip: '撤销（Ctrl+Z）',
                                      onPressed: busy || draft.past.isEmpty
                                          ? null
                                          : () => undo(true),
                                      icon: const Icon(Icons.undo),
                                    ),
                                    IconButton(
                                      tooltip: '重做（Ctrl+Y）',
                                      onPressed: busy || draft.future.isEmpty
                                          ? null
                                          : () => undo(false),
                                      icon: const Icon(Icons.redo),
                                    ),
                                    TextButton(
                                      onPressed: canEdit
                                          ? () => mark(-100)
                                          : null,
                                      child: const Text('−100ms'),
                                    ),
                                    TextButton(
                                      onPressed: canEdit
                                          ? () => mark(100)
                                          : null,
                                      child: const Text('+100ms'),
                                    ),
                                  ],
                                ),
                              ),
                              if (busy)
                                const LinearProgressIndicator(minHeight: 2)
                              else
                                const Divider(height: 2),
                              Expanded(child: timeline()),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  message,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                transport(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Wave extends CustomPainter {
  final List<double> peaks;
  final double progress;
  final Color played, remaining;
  // 只保留抽样峰值和播放比例，缩放窗口时不必重新解码。
  const _Wave(this.peaks, this.progress, this.played, this.remaining);
  // 无波形时绘制普通进度，正常情况下分色显示真实峰值。
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (double x = 1; x < size.width; x += 3) {
      final ratio = x / size.width;
      final height = peaks.isEmpty
          ? 1.0
          : 1 + peaks[(ratio * peaks.length).floor()] * 17;
      canvas.drawLine(
        Offset(x, 20 - height),
        Offset(x, 20 + height),
        paint..color = ratio <= progress ? played : remaining,
      );
    }
    canvas.drawLine(
      Offset(progress * size.width, 0),
      Offset(progress * size.width, 40),
      paint..color = played,
    );
  }

  // 仅在试听进度、采样或主题变化时重绘。
  @override
  bool shouldRepaint(_Wave old) =>
      old.peaks != peaks ||
      old.progress != progress ||
      old.played != played ||
      old.remaining != remaining;
}

// 缺失歌词批量查询只返回候选，必须逐首打开工坊决定是否保存。
Future<void> batchLyrics(
  BuildContext context,
  LibraryModel model,
  List<Track> songs,
) => showDialog<void>(
  context: context,
  builder: (_) => _BatchLyrics(model, songs),
);

class _BatchLyrics extends StatefulWidget {
  final LibraryModel model;
  final List<Track> songs;
  // 固定本次检查的曲目范围，防止新增文件触发意外联网。
  const _BatchLyrics(this.model, this.songs);
  // 批量对话框独立维护进度与取消状态。
  @override
  State<_BatchLyrics> createState() => _BatchState();
}

class _BatchState extends State<_BatchLyrics> {
  final search = LyricSearch();
  final results = <int, List<LyricMatch>>{};
  final failed = <int>{};
  bool started = false;
  // 用户点击开始后串行检索并限速，服务拒绝请求时停止队列。
  Future<void> start() async {
    setState(() => started = true);
    for (final song in widget.songs) {
      if (!mounted) break;
      if (results.containsKey(song.id)) continue;
      try {
        results[song.id] = await search.find(song, song.title, song.artist);
        failed.remove(song.id);
      } catch (error) {
        failed.add(song.id);
        if (error is HttpException || failed.length >= 3) break;
      }
      if (!mounted) return;
      setState(() {});
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    if (mounted) setState(() => started = false);
  }

  // 关闭后释放连接，不在后台继续发送曲库信息。
  @override
  void dispose() {
    search.close();
    super.dispose();
  }

  // 已另存的项目立即更新状态，未找到的歌曲仍可进入手工编辑。
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('批量查词 · ${results.length}/${widget.songs.length}'),
    content: SizedBox(
      width: 560,
      height: 400,
      child: Column(
        children: [
          const Text('开始后向LRCLIB发送歌名和歌手。点击单曲预览候选，确认后才会绑定。'),
          if (started) const LinearProgressIndicator(),
          Expanded(
            child: ListView.builder(
              itemCount: widget.songs.length,
              itemBuilder: (context, i) {
                final song = widget.model.find(widget.songs[i].id);
                if (song == null) return const SizedBox.shrink();
                final found = results[song.id];
                final saved =
                    song.lyric(widget.model.catalog!.lyrics).file != null;
                return ListTile(
                  title: Text(song.title),
                  subtitle: Text(song.artist),
                  trailing: Text(
                    saved
                        ? '已绑定'
                        : failed.contains(song.id)
                        ? '查询失败'
                        : found == null
                        ? '待查询'
                        : found.isEmpty
                        ? '无候选'
                        : '${found.length}个候选',
                  ),
                  onTap: () async {
                    await showLyricStudio(
                      context,
                      widget.model,
                      song,
                      matches: found ?? const [],
                    );
                    if (mounted) setState(() {});
                  },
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
        child: Text(started ? '停止并关闭' : '关闭'),
      ),
      FilledButton(
        onPressed: started || results.length == widget.songs.length
            ? null
            : start,
        child: Text(failed.isEmpty ? '开始搜索' : '重试'),
      ),
    ],
  );
}
