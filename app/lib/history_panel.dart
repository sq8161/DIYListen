// 文件名：history_panel.dart。功能：查询、回放和清理逐次播放记录。用途：保留独立于累计统计的实听明细。
import 'package:material_ui/material_ui.dart';
import 'collection_panel.dart';
import 'library_model.dart';
import 'playback_bar.dart';
import 'playback_journal.dart';

// 先刷新最近一段实听增量，再打开历史快照。
void openHistory(BuildContext context, LibraryModel model) {
  model.flush();
  showDialog<void>(context: context, builder: (_) => HistoryPanel(model));
}

class HistoryPanel extends StatefulWidget {
  final LibraryModel model;
  // 使用当前曲库中的标题、歌手和专辑，断开连接的歌曲仍保留历史。
  const HistoryPanel(this.model, {super.key});
  // 日期和搜索框独立于主界面当前选择。
  @override
  State<HistoryPanel> createState() => _HistoryPanelState();
}

class _HistoryPanelState extends State<HistoryPanel> {
  DateTime? first, last;
  String query = '';
  List<PlaybackEvent> snapshot = [];
  // 快照在打开和主动刷新时更新，避免滚动期间刚播放的歌曲插到列表顶部。
  @override
  void initState() {
    super.initState();
    reload();
  }

  // 使用次日零时为排他边界，完整包含结束日期。
  void reload() {
    final end = last;
    widget.model.flush();
    snapshot = widget.model.journal.events(
      first?.millisecondsSinceEpoch ?? 0,
      end == null
          ? 8640000000000000
          : DateTime(end.year, end.month, end.day + 1).millisecondsSinceEpoch,
    );
  }

  // 单日与任意日期区间共用两个端点，避免出现倒置区间。
  Future<void> chooseDate(bool start) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final date = await showDatePicker(
      context: context,
      initialDate: start ? first ?? last ?? today : last ?? today,
      firstDate: start ? DateTime(1970) : first ?? DateTime(1970),
      lastDate: start ? last ?? today : today,
    );
    if (!mounted || date == null) return;
    setState(() {
      if (start) {
        first = date;
      } else {
        last = date;
      }
      reload();
    });
  }

  // 从数据库读回的时间戳转换为本地日历日期，不用UTC切分午夜记录。
  String day(DateTime date) => date.toIso8601String().substring(0, 10);

  // 锁定用户看到的记录编号，确认过程中新增的播放明细不受影响。
  Future<void> clear(List<PlaybackEvent> entries) async {
    final ids = entries.map((item) => item.id).toSet();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('清理${entries.length}条播放明细？'),
        content: Text(
          '${first == null ? '最早' : day(first!)} 至 ${last == null ? '现在' : day(last!)}${query.isEmpty ? '' : '，关键词“$query”'}。\n仅移除当前结果中的明细，保留歌曲、最近播放、累计统计和听歌报告。此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true || widget.model.closed || widget.model.restoring)
      return;
    try {
      widget.model.journal.clear(ids);
      setState(reload);
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('清理失败：$error')));
    }
  }

  // 重播时保留已有队列。若记录中的歌曲不在队列，则插到当前歌曲后面。
  void replay(int id) {
    final model = widget.model;
    final song = model.find(id);
    if (song == null) return;
    if (!model.queue.order.contains(id)) model.enqueue(id, next: true);
    model.play(song);
    Navigator.pop(context);
  }

  // 只按歌曲字段匹配，离线歌曲不能误操作其他同名文件。
  bool matches(PlaybackEvent event) {
    if (query.isEmpty) return true;
    final song = widget.model.find(event.trackId);
    return song != null &&
        [
          song.title,
          song.artist,
          song.album,
        ].any((field) => field.toLowerCase().contains(query));
  }

  // 以开始时间倒序呈现，可单条加入歌单，也可将筛选结果按首次出现顺序去重后批量加入。
  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final entries = snapshot.where(matches).toList();
    final tracks = entries
        .map((event) => event.trackId)
        .where(model.tracksById.containsKey)
        .toSet()
        .toList();
    return Dialog(
      child: SizedBox(
        width: 720,
        height: 610,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '播放历史 · ${entries.length}条',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新明细',
                    onPressed: () => setState(reload),
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: '搜索歌名、歌手或专辑',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) =>
                    setState(() => query = value.trim().toLowerCase()),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () => chooseDate(true),
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(first == null ? '开始日期' : day(first!)),
                  ),
                  const Text('至'),
                  TextButton(
                    onPressed: () => chooseDate(false),
                    child: Text(last == null ? '结束日期' : day(last!)),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      first = last = DateUtils.dateOnly(DateTime.now());
                      reload();
                    }),
                    child: const Text('今天'),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      first = last = null;
                      reload();
                    }),
                    child: const Text('全部日期'),
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: entries.isEmpty
                    ? const Center(
                        child: Text(
                          '暂无匹配的播放明细\n升级后开始记录，之前的统计可在听歌报告中查看。',
                          textAlign: TextAlign.center,
                        ),
                      )
                    : ListView.builder(
                        itemCount: entries.length,
                        itemBuilder: (context, index) {
                          final event = entries[index];
                          final song = model.find(event.trackId);
                          final when = DateTime.fromMillisecondsSinceEpoch(
                            event.started,
                          ).toString().substring(0, 19);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: IconButton(
                              tooltip: '重新播放',
                              onPressed: song == null
                                  ? null
                                  : () => replay(song.id),
                              icon: const Icon(Icons.play_circle_outline),
                            ),
                            title: Text(
                              song == null
                                  ? '离线歌曲 #${event.trackId}'
                                  : '${song.title} · ${song.artist} · ${song.album}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '$when    实听 ${event.elapsed < 1000 ? '不足1秒' : playbackTime(event.elapsed)}',
                            ),
                            trailing: IconButton(
                              tooltip: '添加到歌单',
                              onPressed: song == null
                                  ? null
                                  : () => addToPlaylist(context, model, [
                                      song.id,
                                    ]),
                              icon: const Icon(Icons.playlist_add),
                            ),
                            onTap: song == null ? null : () => replay(song.id),
                          );
                        },
                      ),
              ),
              const Divider(),
              Wrap(
                spacing: 12,
                children: [
                  TextButton(
                    onPressed: entries.isEmpty ? null : () => clear(entries),
                    child: const Text('清理当前结果'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: tracks.isEmpty
                        ? null
                        : () => addToPlaylist(context, model, tracks),
                    icon: const Icon(Icons.playlist_add),
                    label: Text('添加${tracks.length}首到歌单'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
