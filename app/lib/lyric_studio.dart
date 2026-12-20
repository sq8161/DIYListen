// 文件名：lyric_studio.dart。功能：检索、试听和编辑歌词时间轴。用途：让缺词歌曲通过同一个草稿完成预览和绑定。
import 'project_storage.dart';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'lyric_timeline.dart';
import 'lyric_shift.dart';
import 'resource_search.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' show Player;
import 'package:path/path.dart' as path;
import 'catalog.dart';
import 'cover_search.dart' show recordTask;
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
  LyricLine? initialLine,
  bool editImmediately = false,
}) => showDialog<String>(
  context: context,
  barrierDismissible: false,
  builder: (_) => LyricStudio(
    model,
    song,
    matches,
    initialLine: initialLine,
    editImmediately: editImmediately,
  ),
);

class LyricStudio extends StatefulWidget {
  final LibraryModel model;
  final Track song;
  final List<LyricMatch> matches;
  final LyricLine? initialLine;
  final bool editImmediately;
  // 批量查词结果可以直接进入同一编辑器，不发起第二次查询。
  const LyricStudio(
    this.model,
    this.song,
    this.matches, {
    super.key,
    this.initialLine,
    this.editImmediately = false,
  });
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
    file: resourcePath(widget.model.root, widget.song.file),
    library: widget.model.audio.library,
    durationMs: durationOfSong(widget.song),
  );
  late List<LyricMatch> matches = widget.matches;
  late int length = audio.durationMs;
  List<double> wave = [];
  Player? preview;
  StreamSubscription<Duration>? positions;
  StreamSubscription<bool>? playing;
  StreamSubscription<bool>? completion;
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
  String hint = 'LRCLIB、lyrics.ovh、MusicBrainz · 仅发送歌名和歌手';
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
            File(resourcePath(widget.model.root, file)).readAsStringSync(),
          ),
          cursor: 0,
          origin: null,
        );
      } catch (_) {
        message = '无法读取当前歌词，可以另存新文件';
      }
    }
    restore();
    final target = widget.initialLine;
    if (target != null) locateLine(target);
    loadWave();
  }

  // 工坊会过滤空行，恢复的草稿也可能已插入新句。只在时间和文字唯一匹配时打开单句编辑。
  void locateLine(LyricLine target) {
    final matches = [
      for (final (i, line) in lines.indexed)
        if (line.start == target.start && line.text == target.text) i,
    ];
    if (matches.length != 1) {
      message = '当前歌词或草稿无法唯一定位该句，请双击要编辑的歌词';
      return;
    }
    final selected = matches.single;
    draft.select(selected);
    // 单纯打开右键菜单不创建草稿、不启动试听，也不调整主播放器进度。
    scrollToSelection();
    if (widget.editImmediately) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true)
          revise(selected);
      });
    }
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
      final player = preview ??= model.backend.createPlayer();
      if (positions == null) {
        await player.open(model.backend.source(audio.file), play: false);
        if (!mounted) return;
        await player.setVolume(model.muted ? 0 : model.volume);
        await player.setRate(speed);
        if (!mounted) return;
        positions = player.stream.position.listen((time) {
          if (!mounted) return;
          if (loop &&
              running &&
              !loading &&
              lines.isNotEmpty &&
              lines[index].start >= 0 &&
              time.inMilliseconds >= lineEnd(lines, index, length)) {
            unawaited(listen(seek: lines[index].start));
            return;
          }
          final duration = player.state.duration.inMilliseconds;
          setState(() {
            if (duration > 0) length = duration;
            position = time.inMilliseconds;
          });
        });
        // 末句可能先收到播放完成事件，此时从当前行恢复循环。
        completion = player.stream.completed.listen((done) async {
          if (!mounted ||
              !done ||
              !loop ||
              loading ||
              lines.isEmpty ||
              lines[index].start < 0)
            return;
          await listen(seek: lines[index].start);
          if (mounted && loop && !player.state.playing) await player.play();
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
    completion?.cancel();
    preview?.dispose();
    if (!model.closed &&
        resumeTicket == model.request &&
        !model.player.state.playing)
      unawaited(model.player.play());
    ticker?.cancel();
    download?.close(force: true);
    search.close();
    keys.dispose();
    scroll.dispose();
    title.dispose();
    artist.dispose();
    super.dispose();
  }

  // 打轴和撤销后让选中行留在视口中部，避免每个播放帧强制滚动。
  void reveal() {
    checkpoint();
    keys.requestFocus();
    scrollToSelection();
  }

  // 等列表完成布局再定位，避免首次从播放页打开工坊时滚动范围还未计算。
  void scrollToSelection() {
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
          recordTask('查词 · ${widget.song.title} · ${found.length}项');
          hint = search.warnings.isNotEmpty
              ? '共${found.length}项 · ${search.warnings.join("、")}'
              : found.isEmpty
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
        anchor = null;
        loop = false;
        draft.replace(parsed, origin: origin);
        message = parsed.any((l) => !l.timed)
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
    if (mounted && result != null && result != lyricText(lines))
      useText(result, null);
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

  DraftStore? autosave;
  int? anchor;
  bool loop = false, vocals = false, cancelled = false;
  double progress = 0;
  Timer? ticker;
  Directory? work;
  HttpClient? download;
  // 按住Shift选择连续行，区间编辑与局部对齐使用同一范围。
  (int, int) get range => anchor == null || anchor! >= lines.length
      ? (index, index)
      : (math.min(anchor!, index), math.max(anchor!, index));

  // 防止旧版本的绑定被自动替换，恢复只载入内存草稿。
  void restore() {
    if (widget.song.id <= 0) return;
    try {
      autosave = DraftStore(widget.model.store!.db);
      final saved = autosave!.read(widget.song.id, widget.song.digest);
      if (saved != null) {
        draft.replace(saved.lines, cursor: saved.cursor, origin: saved.origin);
        message = '已恢复未完成草稿，可撤销恢复到原绑定';
        reveal();
      }
    } catch (_) {
      message = '无法恢复草稿，当前歌词仍可编辑';
    }
  }

  // 所有修改完成后同步写入项目数据库，正式文件仅由保存动作生成。
  void checkpoint() {
    try {
      if (draft.past.isEmpty) {
        autosave?.clear(widget.song.id);
      } else {
        autosave?.write(widget.song.id, widget.song.digest, draft.frame);
      }
    } catch (_) {
      setState(() => message = '草稿保存失败，请及时另存歌词');
    }
  }

  // 一次界面修改只记录一次撤销操作。
  void commitLines(List<LyricLine> replacement, int cursor) {
    if (busy) return;
    setState(() {
      draft.replace(
        replacement,
        cursor: cursor.clamp(0, math.max(0, replacement.length - 1)),
        origin: draft.frame.origin,
      );
      anchor = null;
      loop = false;
    });
    reveal();
  }

  // 双击单句修订内容，插入行默认待标记；拆分位置由文字光标确定。
  Future<void> revise(int i, {bool insert = false}) async {
    final line = insert ? LyricLine(-1, '') : lines[i];
    final input = TextEditingController(text: line.text);
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(insert ? '插入新句' : '编辑第${i + 1}句'),
        content: SizedBox(
          width: 450,
          child: TextField(
            autofocus: true,
            controller: input,
            decoration: const InputDecoration(hintText: '请输入一句歌词'),
          ),
        ),
        actions: [
          if (!insert)
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'split'),
              child: const Text('从光标拆分'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'edit'),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    try {
      final text = input.text.trim();
      if (text.isEmpty) throw const FormatException('歌词不能为空');
      final edited = LyricLine(
        line.start,
        text,
        line.text == text ? line.parts : [],
        line.end,
        false,
        line.timed,
      );
      final copy = [...lines]..replaceRange(i, insert ? i : i + 1, [edited]);
      commitLines(
        action == 'split'
            ? splitLine(copy, i, input.selection.extentOffset, length)
            : copy,
        i,
      );
    } on FormatException catch (error) {
      setState(() => message = error.message);
    }
  }

  // 弹窗内先校验全曲。一次提交写入一份草稿快照，撤销时同时还原逐字及结束时间。
  Future<void> synchronizeSong() async {
    final original = lines;
    List<LyricLine>? shifted;
    final amount = await showLyricShift(
      context,
      widget.song.title,
      validate: (delta) {
        try {
          shifted = shiftSong(original, delta, length);
          return null;
        } on FormatException catch (error) {
          return error.message;
        }
      },
    );
    if (!mounted || amount == null || busy || !identical(original, lines))
      return;
    commitLines(shifted!, index);
    setState(() => message = '整首歌词已${offsetLabel(amount)}，可试听、撤销或另存并绑定');
  }

  // 左右键只微调当前行，菜单支持输入精确的整段偏移量。
  Future<void> operation(String action) async {
    final (first, last) = range;
    if (action == 'insert') {
      await revise(lines.isEmpty ? 0 : index + 1, insert: true);
      return;
    }
    if (lines.isEmpty) return;
    if (action == 'all') {
      await synchronizeSong();
      return;
    }
    if (action == 'delete') {
      commitLines([...lines]..removeRange(first, last + 1), first);
      return;
    }
    if (action == 'merge') {
      final stop = first == last ? first + 1 : last;
      if (stop >= lines.length) return;
      final text = lines.sublist(first, stop + 1).map((l) => l.text).join(' ');
      commitLines(
        [...lines]..replaceRange(first, stop + 1, [
          LyricLine(
            lines[first].start,
            text,
            [],
            lines[stop].end,
            false,
            lines[first].timed,
          ),
        ]),
        first,
      );
      return;
    }
    if (action == 'confirm') {
      commitLines([
        for (final (j, line) in lines.indexed)
          if (j >= first && j <= last)
            LyricLine(
              line.start,
              line.text,
              line.parts,
              line.end,
              false,
              line.timed,
            )
          else
            line,
      ], first);
      return;
    }
    if (action == 'convert') {
      commitLines([
        for (final line in lines)
          LyricLine(
            line.start,
            chinese(line.text),
            [
              for (final part in line.parts)
                (start: part.start, text: chinese(part.text)),
            ],
            line.end,
            line.estimated,
            line.timed,
          ),
      ], index);
      return;
    }
    final input = TextEditingController(text: '100');
    final amount = await showDialog<int>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('第${first + 1}至${last + 1}句偏移'),
        content: TextField(
          controller: input,
          autofocus: true,
          decoration: const InputDecoration(labelText: '毫秒，负数提前'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, int.tryParse(input.text)),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (!mounted || amount == null) return;
    try {
      commitLines(moveRange(lines, first, last, amount, length), index);
    } on FormatException catch (error) {
      setState(() => message = error.message);
    }
  }

  // 开启后从当前句起点试听，结束由播放时钟触发回跳。
  Future<void> repeat() async {
    if (loop) {
      setState(() => loop = false);
      return;
    }
    if (lines.isEmpty || lines[index].start < 0) return;
    await listen(seek: lines[index].start);
    if (!mounted) return;
    setState(() => loop = true);
    if (!running) await listen();
  }

  // 下载立即关闭连接，声学模型则在当前片段完成后安全释放。
  void cancelJob() {
    cancelled = true;
    download?.close(force: true);
    if (work != null)
      File(path.join(work!.path, 'cancel')).writeAsStringSync('1');
    setState(() => message = '正在取消，等待当前片段释放…');
  }

  // 使用明确选区时只替换这些句子，邻句起点作为片段边界。
  Future<void> align() async {
    if (lines.isEmpty || busy) return;
    if (!Platform.isWindows || length > 1200000) {
      setState(() => message = '对齐支持Windows上20分钟以内的歌曲');
      return;
    }
    final (first, last) = anchor == null ? (0, lines.length - 1) : range;
    final selected = lines.sublist(first, last + 1);
    final start = first == 0 ? begin : lines[first].start;
    final stop = last + 1 < lines.length ? lines[last + 1].start : end;
    if (start < 0 || (stop != null && stop <= start)) {
      setState(() => message = '请先标记选区首句和下一段的起点');
      return;
    }
    setState(() {
      busy = aligning = true;
      cancelled = false;
      progress = 0;
      message = '检查本地模型…';
    });
    final port = ReceivePort();
    try {
      final home = alignmentHome();
      for (final separate in [false, if (vocals) true]) {
        if (await compute(separate ? validVocals : validAlignmentKit, home))
          continue;
        if (cancelled ||
            !mounted ||
            !await confirm(
              '下载${separate ? "人声分离" : "中文对齐"}组件？',
              '从GitHub下载约${separate ? 35 : 60}MB，音频只在本机处理。',
              '下载并校验',
            )) {
          throw StateError('已取消');
        }
        download = await lyricClient();
        try {
          await installAlignmentKit(download!, home, (status) {
            if (mounted && message != status) setState(() => message = status);
          }, vocals: separate);
        } finally {
          download?.close(force: true);
          download = null;
        }
      }
      if (!mounted || cancelled) return;
      final session = work = Directory.systemTemp.createTempSync(
        'diylisten-sync-',
      );
      final signal = path.join(session.path, 'cancel');
      final clock = Stopwatch()..start();
      final isolatePort = port.sendPort;
      port.listen((value) {
        progress = value as double;
      });
      final separate = vocals;
      ticker = Timer.periodic(const Duration(milliseconds: 350), (_) {
        if (mounted && !cancelled)
          setState(
            () => message =
                '${separate && progress < .45 ? "分离人声" : "中文对齐"} · ${(progress * 100).round()}% · ${clock.elapsed.inSeconds}秒',
          );
      });
      final AlignmentJob job = (
        home: home,
        audio: audio,
        start: start,
        end: stop,
        lines: selected.map((l) => l.text).toList(),
        anchors: {
          for (final (i, line) in selected.indexed)
            if (line.start >= 0 && (anchor == null || i == 0)) i: line.start,
        },
      );
      final result = await runLocalAlignment(
        job,
        separate,
        isolatePort,
        signal,
      );
      if (!mounted || cancelled) return;
      setState(() {
        draft.replace(
          [...lines]..replaceRange(first, last + 1, result),
          cursor: first,
          origin: draft.frame.origin,
        );
        enhanced = true;
        anchor = null;
        message =
            '已处理${result.length}句，${result.where((l) => l.estimated).length}句采用估算，请试听校正';
      });
      reveal();
    } catch (error) {
      if (mounted)
        setState(
          () => message = cancelled
              ? '已取消，原草稿保留'
              : error is FormatException
              ? error.message
              : '$error',
        );
    } finally {
      port.close();
      ticker?.cancel();
      work?.deleteSync(recursive: true);
      work = null;
      if (mounted)
        setState(() {
          busy = aligning = false;
          if (cancelled) message = '已取消，原草稿保留';
        });
    }
  }

  // 对当前行打点或按固定步长微调，保留原始逐字间距。
  void mark([int? shift]) {
    if (busy || lines.isEmpty) return;
    try {
      setState(() {
        anchor = null;
        loop = false;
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
      recordTask('歌词已绑定 · ${widget.song.title}');
      autosave?.clear(widget.song.id);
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
      cancelJob();
      return;
    }
    if (busy) return;
    if (draft.past.isNotEmpty) {
      final keep = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('保留未完成的草稿？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('继续编辑'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('丢弃'),
            ),
            if (autosave != null)
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('保留草稿'),
              ),
          ],
        ),
      );
      if (keep == null) return;
      if (keep) {
        checkpoint();
      } else {
        autosave?.clear(widget.song.id);
      }
    }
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
    setState(() {
      anchor = null;
      loop = false;
      draft.history(back);
      message = back ? '已撤销上一步修改' : '已重做上一步修改';
    });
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
        label: const Text('多源搜索'),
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
                '${match.precision} · ${match.title}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${match.artist} · ${match.seconds == 0 ? "未知时长" : lyricClock(match.seconds * 1000).split(".").first}\n${match.provider} · 匹配${(match.score(widget.song, search.aliases).clamp(0, 117) * 100 / 117).round()}% ${match.seconds == 0 ? "" : "差${(match.seconds - length ~/ 1000).abs()}秒"}\n${match.album}',
                maxLines: 3,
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
    final active = lines.lastIndexWhere((l) => l.timed && l.start <= position);
    if (lines.isEmpty)
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Center(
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
        ),
      );
    return ListView.builder(
      controller: scroll,
      itemCount: lines.length,
      itemExtent: 46,
      itemBuilder: (context, i) {
        final line = lines[i];
        return Material(
          color: i >= range.$1 && i <= range.$2
              ? colors.secondaryContainer
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onDoubleTap: busy ? null : () => revise(i),
            onTap: busy
                ? null
                : () {
                    keys.requestFocus();
                    setState(() {
                      anchor = HardwareKeyboard.instance.isShiftPressed
                          ? (anchor ?? index)
                          : null;
                      loop = false;
                      draft.select(i);
                    });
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
                    line.timed && line.start < 0
                        ? '−${lyricClock(-line.start)}'
                        : lyricClock(line.start),
                    style: TextStyle(
                      fontSize: 13,
                      color: !line.timed ? colors.outline : colors.primary,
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
                if (line.estimated)
                  Tooltip(
                    message: '时间由估算得到，请试听确认',
                    child: Icon(
                      Icons.report_outlined,
                      color: colors.tertiary,
                      size: 18,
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
    return Column(
      children: [
        SizedBox(
          height: 86,
          child: WaveTimeline(
            wave,
            lines,
            length,
            position,
            index,
            (ms) => listen(seek: ms),
            busy ? null : (i, line) => commitLines([...lines]..[i] = line, i),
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
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Row(
                                  children: [
                                    FilledButton.tonalIcon(
                                      onPressed: canEdit
                                          ? synchronizeSong
                                          : null,
                                      icon: const Icon(Icons.sync_alt_rounded),
                                      label: const Text('整首同步'),
                                    ),
                                    PopupMenuButton<String>(
                                      enabled: !busy,
                                      onSelected: operation,
                                      itemBuilder: (_) => [
                                        for (final entry in {
                                          'insert': '插入新句',
                                          'merge': '合并选区或下一句',
                                          'delete': '删除选区',
                                          'offset': '选区偏移',
                                          'all': '整首偏移',
                                          'confirm': '标为已校正',
                                          'convert': '转换为简体中文',
                                        }.entries)
                                          PopupMenuItem(
                                            value: entry.key,
                                            child: Text(entry.value),
                                          ),
                                      ],
                                      child: const Padding(
                                        padding: EdgeInsets.all(7),
                                        child: Text('编辑选区 ▾'),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '单句循环',
                                      onPressed: canEdit ? repeat : null,
                                      isSelected: loop,
                                      icon: const Icon(Icons.repeat_one),
                                    ),
                                    Checkbox(
                                      value: vocals,
                                      onChanged: busy
                                          ? null
                                          : (v) => setState(() => vocals = v!),
                                    ),
                                    const Text('分离人声'),
                                    const SizedBox(width: 12),
                                    Text(
                                      anchor == null
                                          ? 'Shift点击多选 · 双击改词'
                                          : '已选${range.$1 + 1}至${range.$2 + 1}句 · 仅对齐选区',
                                    ),
                                    if (aligning)
                                      TextButton(
                                        onPressed: cancelJob,
                                        child: const Text('取消'),
                                      ),
                                  ],
                                ),
                              ),
                              if (busy)
                                LinearProgressIndicator(
                                  minHeight: 2,
                                  value: aligning && progress > 0
                                      ? progress
                                      : null,
                                )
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

// 用顶层函数隔离闭包，防止将窗口和播放器句柄发送到计算线程。
Future<List<LyricLine>> runLocalAlignment(
  AlignmentJob job,
  bool vocals,
  SendPort updates,
  String signal,
) => Isolate.run(
  () => alignSong(job, vocals: vocals, updates: updates, cancel: signal),
);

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
  final selected = <int>{};
  // 逐项核对当前绑定状态和时间轴，异常时保留其他已选项。
  Future<void> bindSelected() async {
    setState(() => started = true);
    for (final id in selected.toList()) {
      if (!mounted) break;
      final song = widget.model.find(id);
      if (song == null || song.lyric(widget.model.catalog!.lyrics).file != null)
        continue;
      final hit = results[id]!.first;
      try {
        final contents = exportLyrics((
          lines: draftLines(hit.source),
          cursor: 0,
          origin: hit.id,
        ), durationOfSong(song));
        await widget.model.bindLyrics(song, contents);
        recordTask('批量歌词已绑定 · ${song.title}');
        selected.remove(id);
      } catch (_) {
        failed.add(id);
      }
    }
    if (mounted) setState(() => started = false);
  }

  bool started = false;
  // 用户点击开始后串行检索并限速，服务拒绝请求时停止队列。
  Future<void> start() async {
    setState(() => started = true);
    for (final song in widget.songs) {
      if (!mounted) break;
      if (results.containsKey(song.id)) continue;
      try {
        results[song.id] = await search.find(song, song.title, song.artist);
        recordTask('批量查词 · ${song.title} · ${results[song.id]!.length}项');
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
          const Text(
            '向LRCLIB、lyrics.ovh和MusicBrainz发送歌名和歌手。勾选采用第一条同步候选，点击歌曲可预览。',
          ),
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
                  leading: Checkbox(
                    value: !saved && selected.contains(song.id),
                    onChanged:
                        started ||
                            saved ||
                            found == null ||
                            found.isEmpty ||
                            !found.first.synced
                        ? null
                        : (v) => setState(() {
                            if (v!)
                              selected.add(song.id);
                            else
                              selected.remove(song.id);
                          }),
                  ),
                  subtitle: Text(
                    found == null || found.isEmpty
                        ? song.artist
                        : '${found.first.artist} · ${found.first.title} · ${found.first.precision}',
                    overflow: TextOverflow.ellipsis,
                  ),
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
      if (selected.isNotEmpty)
        FilledButton(
          onPressed: started ? null : bindSelected,
          child: Text('确认绑定${selected.length}首'),
        ),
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
