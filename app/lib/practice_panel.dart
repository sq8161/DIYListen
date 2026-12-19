// 文件名：practice_panel.dart。功能：编辑循环区间、歌曲书签和定时停止。用途：为首页和专注页提供统一的播放工具。
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'library_model.dart';
import 'playback_bar.dart';
import 'playback_journal.dart';
import 'playback_tools.dart';

// 标记随曲目与区间变化重绘，播放头由滑块本身处理，避免每帧重复遍历书签。
class ProgressMarks extends CustomPainter {
  final List<PlaybackMark> marks;
  final int? start, end;
  final int duration;
  final Color accent;
  // 使用滑块两侧相同的内边距，保证首尾位置准确。
  ProgressMarks(this.marks, this.start, this.end, this.duration, this.accent);

  // 上方标书签，下方标A/B范围。绘制区域不参与鼠标命中。
  @override
  void paint(Canvas canvas, Size size) {
    // 旧文件替换后时长可能缩短，超出范围的坐标限制在轨道内。
    double x(int ms) => ms.clamp(0, duration) / duration * size.width;
    final brush = Paint()
      ..color = accent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final y = size.height / 2;
    for (final mark in marks) {
      if (mark.end == null)
        canvas.drawCircle(Offset(x(mark.start), y - 9), 2.8, brush);
    }
    if (start == null) return;
    final left = Offset(x(start!), y + 9);
    canvas.drawCircle(left, 3, brush);
    if (end == null) return;
    final right = Offset(x(end!), y + 9);
    canvas.drawLine(left, right, brush);
    canvas.drawCircle(right, 3, brush);
  }

  // 颜色、标记或时间轴变化才需要重画。
  @override
  bool shouldRepaint(ProgressMarks old) =>
      marks != old.marks ||
      start != old.start ||
      end != old.end ||
      duration != old.duration ||
      accent != old.accent;
}

// 时间保留毫秒，书签编辑后不会因格式化丢掉原始位置。
String preciseTime(int ms) =>
    '${playbackTime(ms)}.${(ms % 1000).toString().padLeft(3, '0')}';

// 接受分秒或时分秒，拒绝越界秒数与不完整的小数，避免意外跳转。
int? parseMarkTime(String input) {
  final match = RegExp(
    r'^(?:(\d+):)?(\d{1,2}):([0-5]\d)(?:\.(\d{1,3}))?$',
  ).firstMatch(input.trim());
  if (match == null) return null;
  final hours = int.tryParse(match[1] ?? '0');
  final minutes = int.parse(match[2]!);
  if (hours == null || hours > 9999 || minutes >= 60) return null;
  return ((hours * 60 + minutes) * 60 + int.parse(match[3]!)) * 1000 +
      int.parse((match[4] ?? '').padRight(3, '0'));
}

// 打开工具时保留当前播放状态，关闭不撤销已生效的循环或定时器。
void openPractice(BuildContext context, LibraryModel model) {
  showDialog<void>(
    context: context,
    builder: (_) => DefaultTabController(
      length: 3,
      initialIndex: model.stopPlan != null && model.practice.anchor == null
          ? 2
          : 0,
      child: _ToolsPanel(model),
    ),
  );
}

class _ToolsPanel extends StatefulWidget {
  final LibraryModel model;
  // 播放器由主窗口持有，面板只保存编辑草稿。
  const _ToolsPanel(this.model);
  // 未提交的选段不能跟随下一首歌曲。
  @override
  State<_ToolsPanel> createState() => _ToolsPanelState();
}

class _ToolsPanelState extends State<_ToolsPanel> {
  // 进度与队列共用主播放模型。
  LibraryModel get model => widget.model;
  // 采用解码器的实际时长，避免标签时长误差。
  int get duration => model.player.state.duration.inMilliseconds;
  // 取按键瞬间的播放位置，命名对话框期间不再移动目标。
  int get position =>
      model.player.state.position.inMilliseconds.clamp(0, duration);
  Segment? draft;
  int? songId;
  late int count, interval;
  late bool fade;
  String? warning;
  final minutes = TextEditingController(text: '30');
  Timer? ticker;

  // 低频更新倒计时和播放位置，避免在音频进度事件上重建整个页面。
  @override
  void initState() {
    super.initState();
    count = model.practice.limit;
    interval = model.practice.intervalSeconds;
    fade = model.stopPlan?.fade ?? true;
    ticker = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => setState(() {}),
    );
  }

  // 关闭工具只释放显示时钟和输入框。
  @override
  void dispose() {
    ticker?.cancel();
    minutes.dispose();
    super.dispose();
  }

  // 编辑名称和时间，确认时校验歌曲编号与边界，点击取消不写入数据库。
  Future<void> save(int start, {int? end, PlaybackMark? edit}) async {
    final id = songId;
    final isClip = end != null;
    final title = isClip ? '片段' : '书签';
    final saved = await showDialog<({String name, int start, int? end})>(
      context: context,
      builder: (_) => _MarkEditor(title, start, end, duration, edit?.label),
    );
    if (!mounted || saved == null || model.current?.id != id) return;
    model.editMarks(
      (journal, trackId) => journal.save(
        trackId,
        saved.name,
        saved.start,
        end: saved.end,
        id: edit?.id,
      ),
    );
    if (edit == null && mounted)
      DefaultTabController.maybeOf(context)?.animateTo(1);
  }

  // 移除前核对书签与归属，当前已经开始的播放不受影响。
  Future<void> remove(PlaybackMark mark) async {
    final id = songId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除标记'),
        content: Text('确认移除“${mark.label}”？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted && model.current?.id == id)
      model.editMarks((journal, track) => journal.remove(track, mark.id));
  }

  // 应用次数和间隔后从A点开始，拖动预览不影响正在播放的片段。
  void start(Segment range) {
    model.practice
      ..limit = count
      ..intervalSeconds = interval;
    setState(() {
      draft = null;
      warning = null;
    });
    model.startLoop(range);
  }

  // 两个下拉框共用一套布局，窄窗口允许换行。
  Widget choice(
    String label,
    List<int> options,
    int value,
    String unit,
    ValueChanged<int> change,
  ) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label),
      const SizedBox(width: 10),
      DropdownButton<int>(
        value: value,
        items: [
          for (final option in options)
            DropdownMenuItem(
              value: option,
              child: Text(
                option == 0 ? (unit == '遍' ? '不限' : '无间隔') : '$option$unit',
              ),
            ),
        ],
        onChanged: (selected) {
          if (selected != null) setState(() => change(selected));
        },
      ),
    ],
  );

  // 长曲的每像素跨度可能超过一秒，提供独立的100毫秒微调，按住滑块不用追求绝对准确。
  Widget endpoint(Segment value, bool first) {
    final current = first ? value.start : value.end;
    final label = first ? 'A' : 'B';
    // 只移动一个端点，另一端点保持原时间，交叉时由范围校验提示。
    void adjust(int step) {
      final target = (current + step).clamp(0, duration);
      setState(
        () => draft = first
            ? (start: target, end: value.end)
            : (start: value.start, end: target),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '${label}点提前0.1秒',
          onPressed: current <= 0 ? null : () => adjust(-100),
          icon: const Icon(Icons.remove, size: 16),
        ),
        Text(
          '$label  ${preciseTime(current)}',
          style: TextStyle(color: Theme.of(context).colorScheme.primary),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '${label}点推迟0.1秒',
          onPressed: current >= duration ? null : () => adjust(100),
          icon: const Icon(Icons.add, size: 16),
        ),
      ],
    );
  }

  // 片段编辑与播放进度分离，可先在播放过程中抓取A、B，再微调并保存。
  Widget practice(BuildContext context) {
    final active = model.practice;
    final anchor = active.anchor ?? 0;
    final value = draft ?? active.segment ?? (start: anchor, end: duration);
    final valid = PracticeLoop.valid(value, duration);
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Wrap(
          spacing: 10,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              preciseTime(position),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            IconButton.filledTonal(
              tooltip: model.player.state.playing ? '暂停' : '播放',
              onPressed: model.toggle,
              icon: Icon(
                model.player.state.playing ? Icons.pause : Icons.play_arrow,
              ),
            ),
            OutlinedButton(
              onPressed: () => setState(() {
                draft = (
                  start: position,
                  end: value.end > position ? value.end : duration,
                );
              }),
              child: const Text('当前设为A'),
            ),
            OutlinedButton(
              onPressed: () => setState(() {
                draft = (start: value.start, end: position);
              }),
              child: const Text('当前设为B'),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [endpoint(value, true), endpoint(value, false)],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(minThumbSeparation: 0),
          child: RangeSlider(
            min: 0,
            max: duration.toDouble(),
            values: RangeValues(
              value.start.clamp(0, duration).toDouble(),
              value.end
                  .clamp(value.start.clamp(0, duration), duration)
                  .toDouble(),
            ),
            onChanged: (values) => setState(
              () => draft = (
                start: values.start.round(),
                end: values.end.round(),
              ),
            ),
          ),
        ),
        Text(
          valid ? '拖动两端调整范围，最后一遍结束后继续播放。' : 'B点需比A点至少晚0.2秒。',
          style: TextStyle(
            color: valid ? colors.onSurfaceVariant : colors.error,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 32,
          children: [
            choice(
              '总遍数',
              [0, 1, 2, 3, 4, 5, 6, 8, 10, 20, 50],
              count,
              '遍',
              (value) => count = model.practice.limit = value,
            ),
            choice(
              '间隔',
              [0, 1, 2, 3, 5, 10, 15, 30],
              interval,
              '秒',
              (value) => interval = model.practice.intervalSeconds = value,
            ),
          ],
        ),
        const Divider(height: 28),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: valid ? () => start(value) : null,
              icon: const Icon(Icons.repeat),
              label: Text(active.segment == null ? '开始循环' : '重新开始'),
            ),
            OutlinedButton(
              onPressed: valid ? () => save(value.start, end: value.end) : null,
              child: const Text('保存片段'),
            ),
            if (active.anchor != null)
              TextButton(
                onPressed: () {
                  draft = null;
                  model.clearLoop();
                },
                child: const Text('取消循环'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          active.segment == null
              ? '也可右键歌词循环单句，或依次选择起点和结束句。'
              : '正在循环 · 第${active.pass}遍 · ${playbackTime(active.segment!.start)} – ${playbackTime(active.segment!.end)}',
          style: TextStyle(color: colors.primary),
        ),
        if (model.stopPlan != null && model.stopPlan!.deadline == null)
          const Text('开始循环会取消按歌曲或队列停止。'),
      ],
    );
  }

  // 点击书签跳转，点击片段直接复用循环选项。替换文件后越界的记录仍能编辑。
  Widget bookmarks() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(14),
          child: Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => save(position),
                icon: const Icon(Icons.bookmark_add_outlined),
                label: Text('添加书签 · ${playbackTime(position)}'),
              ),
              Text('共${model.marks.length}个标记'),
            ],
          ),
        ),
        Expanded(
          child: model.marks.isEmpty
              ? const Center(child: Text('保存喜欢的时刻，或在片段循环中保存一段音乐'))
              : ListView.builder(
                  itemCount: model.marks.length,
                  itemBuilder: (context, index) {
                    final mark = model.marks[index];
                    final end = mark.end;
                    final valid = end == null
                        ? mark.start < duration
                        : PracticeLoop.valid((
                            start: mark.start,
                            end: end,
                          ), duration);
                    return ListTile(
                      leading: Icon(
                        end == null ? Icons.bookmark_outline : Icons.repeat,
                      ),
                      title: Text(
                        mark.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        valid
                            ? end == null
                                  ? preciseTime(mark.start)
                                  : '${preciseTime(mark.start)} – ${preciseTime(end)}'
                            : '请编辑时间，当前标记超出范围',
                      ),
                      onTap: !valid
                          ? null
                          : () {
                              if (end == null) {
                                model.seek(Duration(milliseconds: mark.start));
                              } else {
                                start((start: mark.start, end: end));
                              }
                              Navigator.pop(context);
                            },
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '编辑',
                            onPressed: () =>
                                save(mark.start, end: end, edit: mark),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: '移除',
                            onPressed: () => remove(mark),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // 自定义分钟与快捷入口最终使用同一个绝对截止时间。
  void schedule(int? value) {
    if (value == null || value < 1 || value > 1440) {
      setState(() => warning = '请输入1至1440之间的整数');
      return;
    }
    setState(() => warning = null);
    model.setStop(
      StopPlan(
        StopMode.countdown,
        deadline: DateTime.now().add(Duration(minutes: value)),
        fade: fade,
      ),
    );
  }

  // 跨曲时先提示剩余曲数，末曲显示按实际播放速度折算的剩余时间。
  Widget sleep() {
    final plan = model.stopPlan;
    final remaining = model.remainingMs;
    final left = model.queue.order.length - model.queue.order.indexOf(songId!);
    final status = switch (plan?.mode) {
      null => '未设置定时停止',
      StopMode.song => '本曲结束后停止',
      StopMode.queue => '队列结束后停止',
      StopMode.countdown => '倒计时',
    };
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              plan == null
                  ? status
                  : '$status · ${remaining == null ? '剩余$left首' : playbackTime(remaining + 999)}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (plan != null)
              TextButton(
                onPressed: () => model.setStop(null),
                child: const Text('取消定时'),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          children: [
            for (final value in [10, 30, 60])
              OutlinedButton(
                onPressed: () => schedule(value),
                child: Text('$value分钟'),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: minutes,
                keyboardType: TextInputType.number,
                onSubmitted: (value) => schedule(int.tryParse(value)),
                decoration: InputDecoration(
                  labelText: '自定义分钟',
                  errorText: warning,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(
              onPressed: () => schedule(int.tryParse(minutes.text)),
              child: const Text('开始倒计时'),
            ),
          ],
        ),
        const Divider(height: 26),
        Wrap(
          spacing: 8,
          children: [
            for (final mode in [StopMode.song, StopMode.queue])
              FilledButton.tonal(
                onPressed: () => model.setStop(StopPlan(mode, fade: fade)),
                child: Text(mode == StopMode.song ? '本曲结束后停止' : '队列结束后停止'),
              ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('结束前5秒淡出'),
          value: fade,
          onChanged: (enabled) {
            setState(() => fade = enabled);
            if (plan != null)
              model.setStop(
                StopPlan(plan.mode, deadline: plan.deadline, fade: enabled),
              );
          },
        ),
        const Text('倒计时在暂停时继续。按本曲或队列停止会取消片段循环，队列按当前顺序播放到最后一首。'),
      ],
    );
  }

  // 切歌清空草稿，标签选择与定时任务在本次面板生命周期内保留。
  @override
  Widget build(BuildContext context) => Dialog(
    child: SizedBox(
      width: 560,
      height: 536,
      child: ListenableBuilder(
        listenable: model,
        builder: (context, child) {
          if (songId != model.current?.id) {
            draft = null;
            songId = model.current?.id;
          }
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 10, 4),
                child: Row(
                  children: [
                    Text('播放工具', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        model.current?.title ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              const TabBar(
                tabs: [
                  Tab(text: '片段循环'),
                  Tab(text: '歌曲书签'),
                  Tab(text: '定时停止'),
                ],
              ),
              Expanded(
                child: songId == null || duration <= 0 || model.opening
                    ? const Center(child: Text('等待可播放的歌曲'))
                    : TabBarView(
                        children: [practice(context), bookmarks(), sleep()],
                      ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _MarkEditor extends StatefulWidget {
  final String title;
  final int start, duration;
  final int? end;
  final String? label;
  // 捕获打开时的时间，输入名称期间播放头继续移动也不改变标记。
  const _MarkEditor(
    this.title,
    this.start,
    this.end,
    this.duration,
    this.label,
  );
  // 每次进入编辑器创建独立的表单。
  @override
  State<_MarkEditor> createState() => _MarkEditorState();
}

class _MarkEditorState extends State<_MarkEditor> {
  final form = GlobalKey<FormState>();
  late String name =
      widget.label ?? '${widget.title} ${playbackTime(widget.start)}';
  late String start = preciseTime(widget.start);
  late String end = preciseTime(widget.end ?? 0);
  // 所有时间均校验后再提交，防止范围错误写入数据库。
  void submit() {
    if (!form.currentState!.validate()) return;
    Navigator.pop(context, (
      name: name.trim(),
      start: parseMarkTime(start)!,
      end: widget.end == null ? null : parseMarkTime(end),
    ));
  }

  // 编辑时支持直接修改毫秒时间，片段另提供结束时间。
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${widget.label == null ? '保存' : '编辑'}${widget.title}'),
    content: SingleChildScrollView(
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: name,
              autofocus: true,
              maxLength: 80,
              decoration: const InputDecoration(labelText: '名称'),
              onChanged: (value) => name = value,
              validator: (value) => name.trim().isEmpty ? '请填写名称' : null,
            ),
            TextFormField(
              initialValue: start,
              decoration: const InputDecoration(labelText: '时间（分:秒.毫秒）'),
              onChanged: (value) => start = value,
              validator: (value) {
                final ms = parseMarkTime(start);
                return ms == null || ms >= widget.duration
                    ? '请输入歌曲范围内的时间'
                    : null;
              },
            ),
            if (widget.end != null)
              TextFormField(
                initialValue: end,
                decoration: const InputDecoration(labelText: '结束时间'),
                onChanged: (value) => end = value,
                validator: (value) =>
                    PracticeLoop.valid((
                      start: parseMarkTime(start) ?? -1,
                      end: parseMarkTime(end) ?? 0,
                    ), widget.duration)
                    ? null
                    : '需晚于起点至少0.2秒，且不超过曲长',
              ),
          ],
        ),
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
}
