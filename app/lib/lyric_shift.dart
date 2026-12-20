// 文件名：lyric_shift.dart。功能：选择整首歌词的移动方向与时间。用途：让播放校准和工坊编辑采用一致的操作。
import 'package:material_ui/material_ui.dart';
import 'lyric_settings.dart';

// 用整数毫秒避免多次微调累积浮点误差，拒绝负号以免和方向按钮产生歧义。
int? shiftMillis(String input) {
  final match = RegExp(r'^(\d{1,5})(?:\.(\d{1,3}))?$').firstMatch(input.trim());
  if (match == null) return null;
  final value =
      int.parse(match[1]!) * 1000 +
      int.parse((match[2] ?? '').padRight(3, '0'));
  return value == 0 ? null : value;
}

// 只在需要时显示小数尾数，确保设置页和弹窗显示相同精度。
String offsetLabel(int milliseconds) {
  if (milliseconds == 0) return '未偏移';
  final seconds = (milliseconds.abs() / 1000)
      .toStringAsFixed(3)
      .replaceFirst(RegExp(r'\.?0+$'), '');
  return '${milliseconds < 0 ? "前移" : "后移"}$seconds秒';
}

// 播放时返回新的绝对校准值，工坊中返回单次增量。取消不改变数据库或草稿。
Future<int?> showLyricShift(
  BuildContext context,
  String title, {
  int? current,
  String? Function(int)? validate,
}) => showDialog<int>(
  context: context,
  builder: (_) => _ShiftDialog(title, current, validate),
);

class _ShiftDialog extends StatefulWidget {
  final String title;
  final int? current;
  final String? Function(int)? validate;
  // 保留打开弹窗时的歌曲和偏移，防止播放时钟引起输入重置。
  const _ShiftDialog(this.title, this.current, this.validate);
  // 输入框仅在本次调整期间持有。
  @override
  State<_ShiftDialog> createState() => _ShiftDialogState();
}

class _ShiftDialogState extends State<_ShiftDialog> {
  final seconds = TextEditingController(text: '0.5');
  String? error;

  // 输入和快捷步长变更后清除上一次的范围提示。
  void change(String value) {
    setState(() {
      error = null;
      if (seconds.text != value) seconds.text = value;
    });
  }

  // 先验证整首的边界，再一次性提交，避免部分时间标签已被修改。
  void apply(int direction) {
    final amount = shiftMillis(seconds.text);
    if (amount == null) {
      setState(() => error = '请输入正数，最多保留三位小数');
      return;
    }
    final result = (widget.current ?? 0) + amount * direction;
    final problem = widget.current != null && result.abs() > lyricDelayLimit
        ? '累计偏移不能超过${lyricDelayLimit ~/ 1000}秒'
        : widget.validate?.call(result);
    if (problem != null) {
      setState(() => error = problem);
      return;
    }
    Navigator.pop(context, result);
  }

  // 弹窗关闭动画完成后释放文本控制器。
  @override
  void dispose() {
    seconds.dispose();
    super.dispose();
  }

  // 小屏弹出键盘时允许滚动，前移和后移始终明确指向歌词。
  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    return AlertDialog(
      title: const Text('整首歌词同步'),
      scrollable: true,
      content: SizedBox(
        width: 350,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              current == null
                  ? '调整全部歌词时间，另存并绑定后生效。'
                  : '当前${offsetLabel(current)}，仅对这首歌生效。\n不会改写歌词文件。',
            ),
            if (current != null && current != 0)
              TextButton(
                onPressed: () => Navigator.pop(context, 0),
                child: const Text('归零'),
              ),
            const SizedBox(height: 18),
            TextField(
              controller: seconds,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: change,
              decoration: InputDecoration(
                labelText: '移动时长（秒）',
                border: const OutlineInputBorder(),
                errorText: error,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (final value in ['0.1', '0.5', '1', '2'])
                  ChoiceChip(
                    label: Text('$value秒'),
                    selected: seconds.text == value,
                    showCheckmark: false,
                    onSelected: (_) => change(value),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text('歌词慢了选前移，快了选后移。'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton.tonal(onPressed: () => apply(-1), child: const Text('前移')),
        FilledButton.tonal(onPressed: () => apply(1), child: const Text('后移')),
      ],
    );
  }
}
