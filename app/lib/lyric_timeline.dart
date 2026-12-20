// 文件名：lyric_timeline.dart。功能：实现可缩放波形、歌词块和多行编辑。用途：为歌词工坊提供统一的时间边界和撤销操作。
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart' show Database;
import 'lyric_workshop.dart';
import 'lyrics.dart';

// 普通LRC采用下一句的起点，编辑过的结束时间独立保留。
int lineEnd(List<LyricLine> lines, int index, int length) {
  final line = lines[index];
  if (line.end != null) return line.end!;
  for (int i = index + 1; i < lines.length; i++) {
    if (lines[i].start > line.start) return lines[i].start;
  }
  return length > line.start ? length : line.start + 5000;
}

// 边界改变时按比例缩放逐字标记，保留字词顺序。
LyricLine stretchLine(LyricLine line, int oldEnd, int start, int end) {
  if (end <= start || start < 0) throw const FormatException('区间过短');
  final parts = <TimedPart>[];
  for (final part in line.parts) {
    final at =
        start +
        ((part.start - line.start) *
            (end - start) ~/
            math.max(1, oldEnd - line.start));
    parts.add((start: at.clamp(start, end - 1), text: part.text));
  }
  return LyricLine(start, line.text, parts, end, false);
}

// 批量偏移使用一次历史记录。碰到边界时整体拒绝，避免部分移动。
List<LyricLine> moveRange(
  List<LyricLine> lines,
  int from,
  int to,
  int delta,
  int length,
) {
  final copy = [...lines];
  for (int i = from; i <= to; i++) {
    final line = lines[i];
    if (line.start < 0) throw const FormatException('请先为选区打轴');
    final moved = shiftLyric(line, line.start + delta);
    // 部分文件需等试听解码才有时长，未知时长沿用导出校验规则。
    if (moved.start < 0 ||
        (length > 0 &&
            (moved.start >= length ||
                (moved.end ?? 0) > length ||
                (moved.parts.lastOrNull?.start ?? 0) > length)))
      throw const FormatException('偏移超出音频范围');
    copy[i] = moved;
  }
  if (from > 0 &&
          math.max((lines[from - 1].end ?? 0) - 1, lines[from - 1].start) >=
              copy[from].start ||
      to + 1 < lines.length &&
          lines[to + 1].start >= 0 &&
          math.max(copy[to].start, (copy[to].end ?? 0) - 1) >=
              lines[to + 1].start)
    throw const FormatException('偏移与相邻句冲突');
  return copy;
}

// 整首偏移允许开头若干行早于零秒，另存时使用LRC偏移标签保留精确间距。
List<LyricLine> shiftSong(List<LyricLine> lines, int delta, int length) {
  if (lines.isEmpty || lines.any((line) => !line.timed)) {
    throw const FormatException('请先为整首歌词打轴');
  }
  final moved = [
    for (final line in lines) shiftLyric(line, line.start + delta),
  ];
  if (moved.last.start < 0 ||
      (length > 0 &&
          moved.any(
            (line) =>
                line.start >= length ||
                (line.end ?? 0) > length ||
                (line.parts.lastOrNull?.start ?? 0) > length,
          ))) {
    throw const FormatException('偏移超出音频范围，请减小时长或在播放页校准');
  }
  return moved;
}

// 用户手动确认或小范围修改只替换选中行。
List<LyricLine> splitLine(
  List<LyricLine> lines,
  int index,
  int caret,
  int length,
) {
  final line = lines[index], end = lineEnd(lines, index, length);
  if (caret <= 0 || caret >= line.text.length)
    throw const FormatException('请把光标放到歌词中间');
  final left = line.text.substring(0, caret).trim(),
      right = line.text.substring(caret).trim();
  if (left.isEmpty || right.isEmpty) throw const FormatException('两句都需要有文字');
  final mid = line.start < 0
      ? -1
      : line.start + (end - line.start) * caret ~/ line.text.length;
  return [...lines]..replaceRange(index, index + 1, [
    LyricLine(line.start, left),
    LyricLine(mid, right, [], line.end, line.estimated),
  ]);
}

// 草稿按歌曲编号和摘要隔离，不会随歌词自动匹配或发送给网络服务。
class DraftStore {
  final Database db;
  // 不改变现有表结构，旧版仍可读取正式曲库。
  DraftStore(this.db) {
    db.execute(
      'CREATE TABLE IF NOT EXISTS lyric_drafts(song INTEGER PRIMARY KEY,digest TEXT NOT NULL,content TEXT NOT NULL)',
    );
  }
  // 保存游标、逐字标记和待校正状态，未打轴行也可恢复。
  void write(int song, String digest, DraftFrame frame) {
    final json = jsonEncode([
      frame.cursor,
      frame.origin,
      [
        for (final line in frame.lines)
          [
            line.start,
            line.text,
            line.end,
            line.estimated,
            [
              for (final part in line.parts) [part.start, part.text],
            ],
            line.timed,
          ],
      ],
    ]);
    db.execute('INSERT OR REPLACE INTO lyric_drafts VALUES(?,?,?)', [
      song,
      digest,
      json,
    ]);
  }

  // 若音频被替换或草稿损坏，保持当前绑定不变。
  DraftFrame? read(int song, String digest) {
    final record = db.select(
      'SELECT content FROM lyric_drafts WHERE song=? AND digest=?',
      [song, digest],
    ).firstOrNull;
    if (record == null) return null;
    final saved = jsonDecode(record['content']);
    final lines = <LyricLine>[
      for (final row in saved[2])
        LyricLine(
          row[0],
          row[1],
          [
            for (final part in row[4])
              (start: part[0] as int, text: part[1] as String),
          ],
          row[2],
          row[3],
          row.length > 5 ? row[5] as bool : null,
        ),
    ];
    return (lines: lines, cursor: saved[0] as int, origin: saved[1] as int?);
  }

  // 正式保存或用户选择丢弃时移除对应的临时编辑记录。
  void clear(int song) =>
      db.execute('DELETE FROM lyric_drafts WHERE song=?', [song]);
}

class WaveTimeline extends StatefulWidget {
  final List<double> peaks;
  final List<LyricLine> lines;
  final int length, position, selected;
  final ValueChanged<int> seek;
  final void Function(int, LyricLine)? change;
  // 仅在拖动结束时向草稿提交一次操作。
  const WaveTimeline(
    this.peaks,
    this.lines,
    this.length,
    this.position,
    this.selected,
    this.seek,
    this.change, {
    super.key,
  });
  // 每首歌独立维护视口。
  @override
  State<WaveTimeline> createState() => _WaveTimelineState();
}

class _WaveTimelineState extends State<WaveTimeline> {
  double zoom = 1, left = 0, delta = 0;
  int? moving;
  int side = 0;
  // 以实际可见时长计算鼠标位移和时间的换算关系。
  double get span => math.max(1, widget.length) / zoom;
  // 播放头离开视口时向前翻页，拖动期间不自动移动。
  @override
  void didUpdateWidget(WaveTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (moving == null &&
        oldWidget.position != widget.position &&
        (widget.position < left || widget.position > left + span)) {
      left = (widget.position - span * .2).clamp(
        0.0,
        math.max(0.0, widget.length - span),
      );
    }
  }

  // 夹住相邻行和音频边界，不能将字幕拖到负时间或越过下一句。
  (int, int) bounds(int i) {
    final lines = widget.lines;
    int a = lines[i].start, b = lineEnd(lines, i, widget.length);
    if (moving != i) return (a, b);
    final min = i == 0
        ? 0
        : math.max(lines[i - 1].start + 1, lines[i - 1].end ?? 0);
    final max = i + 1 < lines.length && lines[i + 1].start >= 0
        ? lines[i + 1].start
        : widget.length;
    if (a < min || b > max || b - a < 50) return (a, b);
    if (side < 0) a = (a + delta).round().clamp(min, b - 50);
    if (side > 0) b = (b + delta).round().clamp(a + 50, max);
    if (side == 0) {
      // 普通LRC没有显式结束时间，向右拖动时收缩尾部，避免整个区块被下一句锁住。
      final shift = delta.round().clamp(
        min - a,
        lines[i].end == null ? max - a - 50 : max - b,
      );
      a += shift;
      b = math.min(max, b + shift);
    }
    return (a, b);
  }

  // 缩放以指针所在时刻为中心，下方滚动条负责平移。
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = math.max(1.0, constraints.maxWidth),
          colors = Theme.of(context).colorScheme;
      return Column(
        children: [
          Expanded(
            child: Listener(
              onPointerSignal: (event) {
                if (event is! PointerScrollEvent || moving != null) return;
                setState(() {
                  final fraction = event.localPosition.dx / width;
                  final center = left + fraction * span;
                  zoom = (zoom * (event.scrollDelta.dy < 0 ? 1.35 : 1 / 1.35))
                      .clamp(1.0, 128.0);
                  left = (center - span * fraction).clamp(
                    0.0,
                    math.max(0.0, widget.length - span),
                  );
                });
              },
              child: Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: (d) => widget.seek(
                        (left + span * d.localPosition.dx / width).round(),
                      ),
                      child: CustomPaint(
                        painter: _Peaks(
                          widget.peaks,
                          widget.length,
                          left,
                          span,
                          widget.position,
                          colors,
                        ),
                      ),
                    ),
                  ),
                  for (final (i, line) in widget.lines.indexed)
                    if (line.start >= 0 &&
                        line.start < left + span &&
                        lineEnd(widget.lines, i, widget.length) > left)
                      block(i, width, colors),
                  Positioned(
                    left: (widget.position - left) * width / span,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: Container(width: 2, color: colors.primary),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            height: 18,
            child: Row(
              children: [
                Text(
                  '${lyricClock(left.round())}  ·  ${zoom.toStringAsFixed(1)}×',
                  style: const TextStyle(fontSize: 11),
                ),
                Expanded(
                  child: Slider(
                    value: left.clamp(0.0, math.max(0.0, widget.length - span)),
                    max: math.max(0.0, widget.length - span),
                    onChanged: zoom <= 1
                        ? null
                        : (v) => setState(() => left = v),
                  ),
                ),
                Text(
                  '滚轮缩放 · 拖动歌词或边缘',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
  // 主体平移整句，左右窄边分别修正起点和终点。
  Widget block(int i, double width, ColorScheme colors) {
    final line = widget.lines[i];
    final (a, b) = bounds(i);
    final size = math.max(2.0, (b - a) * width / span - 1);
    return Positioned(
      left: (a - left) * width / span,
      width: size,
      height: 28,
      bottom: 0,
      child: Tooltip(
        message: '${lyricClock(a)} – ${lyricClock(b)}  ${line.text}',
        child: MouseRegion(
          cursor: SystemMouseCursors.move,
          child: GestureDetector(
            dragStartBehavior: DragStartBehavior.down,
            onTap: () => widget.seek(a),
            onHorizontalDragStart: widget.change == null
                ? null
                : (d) {
                    final edge = math.min(size * .24, 10.0);
                    setState(() {
                      moving = i;
                      delta = 0;
                      side = d.localPosition.dx < edge
                          ? -1
                          : d.localPosition.dx > size - edge
                          ? 1
                          : 0;
                    });
                  },
            onHorizontalDragCancel: () => setState(() => moving = null),
            onHorizontalDragUpdate: (d) {
              if (moving == i)
                setState(() => delta += d.delta.dx * span / width);
            },
            onHorizontalDragEnd: (_) {
              if (moving != i) return;
              final result = bounds(i);
              setState(() => moving = null);
              if (result.$2 > result.$1 &&
                  result !=
                      (line.start, lineEnd(widget.lines, i, widget.length))) {
                widget.change?.call(
                  i,
                  stretchLine(
                    line,
                    lineEnd(widget.lines, i, widget.length),
                    result.$1,
                    result.$2,
                  ),
                );
              }
            },
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: i == widget.selected
                    ? colors.primary
                    : line.estimated
                    ? colors.tertiaryContainer
                    : colors.secondaryContainer,
                borderRadius: BorderRadius.circular(4),
              ),
              child: size < 14
                  ? null
                  : Text(
                      line.text,
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: TextStyle(
                        fontSize: 12,
                        color: i == widget.selected
                            ? colors.onPrimary
                            : line.estimated
                            ? colors.onTertiaryContainer
                            : colors.onSecondaryContainer,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Peaks extends CustomPainter {
  final List<double> peaks;
  final int duration, position;
  final double left, span;
  final ColorScheme colors;
  // 视口和波形可独立变化，避免再次解码。
  const _Peaks(
    this.peaks,
    this.duration,
    this.left,
    this.span,
    this.position,
    this.colors,
  );
  // 仅重绘可见区域的峰值。
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..strokeWidth = 2;
    for (double x = 0; x < size.width; x += 3) {
      final at = left + span * x / size.width;
      final level = peaks.isEmpty
          ? 0
          : peaks[(at * peaks.length / math.max(1, duration)).floor().clamp(
              0,
              peaks.length - 1,
            )];
      final h = 1.0 + level * 16;
      canvas.drawLine(
        Offset(x, 18 - h),
        Offset(x, 18 + h),
        pen..color = at <= position ? colors.primary : colors.outlineVariant,
      );
    }
  }

  // 静止时避免重复绘制全部峰值。
  @override
  bool shouldRepaint(_Peaks old) =>
      position != old.position ||
      peaks != old.peaks ||
      left != old.left ||
      span != old.span ||
      colors != old.colors ||
      duration != old.duration;
}
