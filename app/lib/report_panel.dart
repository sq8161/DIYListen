// 文件名：report_panel.dart。功能：展示个人听歌报告、趋势和排行榜。用途：按本地日历查阅各时段实听记录，累计视图保留升级前的统计。
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'library_model.dart';
import 'listening.dart';
import 'playback.dart';

// 先提交最后一次采样，让刚暂停的歌曲也包含在本次报告中。
void openReport(BuildContext context, LibraryModel model) {
  model.flush();
  showDialog<void>(context: context, builder: (_) => ReportPanel(model));
}

class ReportPanel extends StatefulWidget {
  final LibraryModel model;
  // 复用当前项目的数据库连接与曲目名称。
  const ReportPanel(this.model, {super.key});
  // 报告筛选独立于曲库筛选，关闭后不影响当前列表。
  @override
  State<ReportPanel> createState() => _ReportPanelState();
}

class _ReportPanelState extends State<ReportPanel> {
  Period period = Period.week;
  DateTime anchor = DateTime.now();
  bool byPlays = false;
  String dimension = '歌曲';
  late ListeningReport report;
  // 报告只在切换时段或手动刷新时读取数据库，悬停图表不会反复查询。
  @override
  void initState() {
    super.initState();
    load();
  }

  // 当前日期不能滑到未来，跨越月底或年度时仍按自然周期读取。
  void load() {
    report = ListeningReport(
      widget.model.store!.db,
      ReportRange(period, anchor),
    );
  }

  // 更新日历锚点、当前粒度与报告快照，避免切换粒度时误入未来。
  void refresh({Period? unit, DateTime? date}) {
    widget.model.flush();
    setState(() {
      period = unit ?? period;
      anchor = date ?? anchor;
      load();
    });
  }

  // 短时间保留秒数，累计多小时则按小时和分钟展示。
  String duration(int ms) {
    final value = Duration(milliseconds: ms);
    if (ms > 0 && ms < 1000) return '不足1秒';
    if (value.inHours > 0) return '${value.inHours}小时${value.inMinutes % 60}分';
    if (value.inMinutes > 0)
      return '${value.inMinutes}分${value.inSeconds % 60}秒';
    return '${value.inSeconds}秒';
  }

  // 统计卡片可随小窗口缩小数字字号，避免累计时长溢出。
  Widget summary(String title, String value) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 23),
            ),
          ),
        ],
      ),
    ),
  );

  // 柱形和排行共享同一度量选择，未听完的曲目时长可能非零而次数仍为零。
  int metric(TrackStats item) => byPlays ? item.plays : item.elapsedMs;
  // 书写单位与当前度量一致，悬停时同时展示次数与时长。
  String label(TrackStats item) =>
      byPlays ? '${item.plays}次' : duration(item.elapsedMs);

  // 每根柱对应一个本地时段，零值仅画基线，避免把缺失记录表现为收听。
  Widget chart(ColorScheme colors) {
    final range = report.range;
    final peak = report.buckets.map(metric).fold(1, math.max);
    final count = range.length;
    return SizedBox(
      height: 122,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (index, item) in report.buckets.indexed)
            Expanded(
              child: Tooltip(
                message:
                    '${range.tick(index)}　${duration(item.elapsedMs)} · ${item.plays}次',
                waitDuration: const Duration(milliseconds: 90),
                child: Container(
                  color: Colors.transparent,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Container(
                        width: count > 20 ? 12 : 26,
                        height: metric(item) == 0
                            ? 2
                            : math.max(4.0, 91 * metric(item) / peak),
                        decoration: BoxDecoration(
                          color: metric(item) == 0
                              ? colors.outlineVariant
                              : colors.primary,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                      const SizedBox(height: 7),
                      SizedBox(
                        height: 18,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            count > 12 && index % 3 != 0
                                ? ''
                                : range.tick(index),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // 汇总卡片、日期切换、趋势和排行共享滚动区域，便于小窗口查看长列表。
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final range = report.range;
    final all = period == Period.all;
    final entries = report.ranking(widget.model.tracksById, dimension, byPlays);
    final peak = entries.isEmpty ? 1 : math.max(1, metric(entries.first.stats));
    return Dialog(
      insetPadding: const EdgeInsets.all(18),
      child: SizedBox(
        width: 800,
        height: 680,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
          child: Column(
            children: [
              Row(
                children: [
                  Icon(Icons.insights_rounded, color: colors.primary),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      '听歌报告',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新统计',
                    onPressed: () => refresh(),
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: '关闭报告',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Wrap(
                          spacing: 5,
                          children: [
                            for (final unit in Period.values)
                              ChoiceChip(
                                showCheckmark: false,
                                label: Text(unit.label),
                                selected: period == unit,
                                onSelected: (_) =>
                                    refresh(unit: unit, date: DateTime.now()),
                              ),
                          ],
                        ),
                        if (!all)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '上一周期',
                                onPressed: () => refresh(date: range.shift(-1)),
                                icon: const Icon(Icons.chevron_left),
                              ),
                              TextButton(
                                onPressed: () async {
                                  final date = await showDatePicker(
                                    context: context,
                                    firstDate: DateTime(1970),
                                    lastDate: DateTime.now(),
                                    initialDate: anchor,
                                  );
                                  if (mounted && date != null)
                                    refresh(date: date);
                                },
                                child: Text(range.title),
                              ),
                              IconButton(
                                tooltip: '下一周期',
                                onPressed:
                                    range.shift(1).isAfter(DateTime.now())
                                    ? null
                                    : () => refresh(date: range.shift(1)),
                                icon: const Icon(Icons.chevron_right),
                              ),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 16,
                      ),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: .11),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Row(
                        children: [
                          summary('收听时长', duration(report.total.elapsedMs)),
                          summary('播放次数', '${report.total.plays}次'),
                          summary('听过的歌曲', '${report.songs.length}首'),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            all ? '历史排行' : '收听趋势',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        for (final choice in [false, true])
                          TextButton(
                            onPressed: () => setState(() {
                              byPlays = choice;
                            }),
                            child: Text(
                              choice ? '按次数' : '按时长',
                              style: TextStyle(
                                color: byPlays == choice
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                                fontWeight: byPlays == choice
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (!all) chart(colors),
                    const SizedBox(height: 8),
                    Text(
                      all
                          ? '包含升级前的历史总量。合唱歌曲为各位歌手分别计入，总量只统计一次。'
                          : '分时记录从v0.8.0开始。升级前的时长与次数请查看“累计”。',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const Divider(height: 26),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final name in ['歌曲', '歌手', '专辑'])
                          ChoiceChip(
                            label: Text('$name榜'),
                            selected: dimension == name,
                            onSelected: (_) => setState(() {
                              dimension = name;
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (entries.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: Text('这个时段还没有听歌记录')),
                      ),
                    for (final (index, entry) in entries.take(20).indexed)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 38,
                              child: Text(
                                '${index + 1}'.padLeft(2, '0'),
                                style: TextStyle(
                                  color: colors.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    entry.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 6),
                                  LinearProgressIndicator(
                                    value: metric(entry.stats) / peak,
                                    minHeight: 4,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(
                              width: 125,
                              child: Text(
                                label(entry.stats),
                                textAlign: TextAlign.right,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
