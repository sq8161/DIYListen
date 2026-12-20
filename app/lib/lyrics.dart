// 文件名：lyrics.dart。功能：解析普通和增强LRC。用途：由统一播放时钟推算主窗口与悬浮歌词的着色位置。
typedef TimedPart = ({int start, String text});

class LyricLine {
  final int start;
  final String text;
  final List<TimedPart> parts;
  final int? end;
  final bool estimated;
  // 经过LRC全局校准的行可能早于零秒，不能用负数同时表示尚未打轴。
  final bool timed;
  // 保留原始分段，便于区分重复副歌的行首时间和行内的逐字时间。
  LyricLine(
    this.start,
    this.text, [
    this.parts = const [],
    this.end,
    this.estimated = false,
    bool? hasTime,
  ]) : timed = hasTime ?? start >= 0;
  // 返回当前已唱的字符比例。带行内标记的部分只在相邻标记间插值。
  double progress(int position, int next) {
    if (end != null) next = next.clamp(start, end!);
    if (position < start || text.isEmpty) return 0;
    if (position >= next) return 1;
    if (parts.isEmpty) return (position - start) / (next - start);
    int sung = 0;
    for (int index = 0; index < parts.length; index++) {
      final part = parts[index];
      final end = index + 1 < parts.length ? parts[index + 1].start : next;
      if (position < part.start) break;
      if (position < end)
        return (sung +
                part.text.runes.length *
                    (position - part.start) /
                    (end - part.start)) /
            text.runes.length;
      sung += part.text.runes.length;
    }
    return sung / text.runes.length;
  }
}

final timeTag = RegExp(r'\[(\d+):(\d{1,2})(?:[.:](\d{1,3}))?\]');
// 将百分秒、毫秒等不同精度统一转成毫秒，并应用全局偏移。
int milliseconds(RegExpMatch match, int offset) {
  return (int.parse(match[1]!) * 60 + int.parse(match[2]!)) * 1000 +
      int.parse((match[3] ?? '').padRight(3, '0')) -
      offset;
}

// 逐行解析。连续时间标签后只有一段文本代表重复演唱；文本之间的标签代表分段同步。
List<LyricLine> parseLrc(String source) {
  final offset =
      int.tryParse(
        RegExp(
              r'\[offset:([+-]?\d+)\]',
              caseSensitive: false,
            ).firstMatch(source)?[1] ??
            '',
      ) ??
      0;
  final result = <LyricLine>[];
  for (final sourceLine in source.split(RegExp(r'\r?\n'))) {
    // 增强LRC也使用尖括号标记字词，只转换合法时间，保留歌词中的其他符号。
    final raw = sourceLine.replaceAllMapped(
      RegExp(r'<(\d+:\d{1,2}(?:[.:]\d{1,3})?)>'),
      (match) => '[${match[1]}]',
    );
    final tags = timeTag.allMatches(raw).toList();
    if (tags.isEmpty) continue;
    final parts = <TimedPart>[];
    for (int index = 0; index < tags.length; index++) {
      final tag = tags[index];
      final end = index + 1 < tags.length ? tags[index + 1].start : raw.length;
      parts.add((
        start: milliseconds(tag, offset),
        text: raw.substring(tag.end, end),
      ));
    }
    final inline = parts.take(parts.length - 1).any(containsWords);
    if (inline) {
      final text = parts.map(partText).join();
      result.add(LyricLine(parts.first.start, text, parts, null, false, true));
    } else {
      for (final part in parts)
        result.add(
          LyricLine(
            part.start,
            parts.last.text.trim(),
            const [],
            null,
            false,
            true,
          ),
        );
    }
  }
  // 额外属性用独立元数据保存。普通LRC播放器可跳过，延迟校准与逐字进度仍使用标准标签。
  final attributes = RegExp(r'^\[dl:(\d+),(\d+),([01])\]\r?$', multiLine: true);
  for (final tag in attributes.allMatches(source)) {
    final index = int.tryParse(tag[1]!);
    if (index == null || index >= result.length) continue;
    final line = result[index], end = int.tryParse(tag[2]!) ?? 0;
    result[index] = LyricLine(
      line.start,
      line.text,
      line.parts,
      end > 0 && end - offset > line.start ? end - offset : null,
      tag[3] == '1',
      true,
    );
  }
  result.sort(byStart);
  return result;
}

// 忽略时间标签间的纯空白，避免误判多时间副歌。
bool containsWords(TimedPart part) => part.text.trim().isNotEmpty;
// 组合整行时保留英文歌词中必要的分隔空格。
String partText(TimedPart part) => part.text;
// 按演唱时间排序，确保展开的重复段落可按进度搜索。
int byStart(LyricLine left, LyricLine right) =>
    left.start.compareTo(right.start);
// 二分查找当前行，尚未开始时返回负一。
int currentLine(List<LyricLine> lines, int position) {
  int low = 0, high = lines.length;
  while (low < high) {
    final middle = (low + high) ~/ 2;
    if (lines[middle].start <= position) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  return low - 1;
}

// 将播放时间映射到歌词，显式偏移只影响显示，不改原始行时间或实际收听统计。
typedef LyricFrame = ({int index, String text, double progress});
LyricFrame lyricFrame(
  List<LyricLine> lines,
  int positionMs,
  int delayMs, {
  int durationMs = 0,
}) {
  final adjusted = positionMs - delayMs;
  final index = currentLine(lines, adjusted);
  if (index < 0)
    return (index: -1, text: lines.firstOrNull?.text ?? '', progress: 0.0);
  final line = lines[index];
  // 末行缺少后继时间，最多使用六秒估算，保留增强歌词的最后一个字标记。
  var end = index + 1 < lines.length
      ? lines[index + 1].start
      : line.start + 6000;
  if (index == lines.length - 1 &&
      line.parts.isNotEmpty &&
      line.parts.last.start > end) {
    end = line.parts.last.start + 500;
  }
  if (durationMs > 0 && durationMs - delayMs < end) end = durationMs - delayMs;
  return (
    index: index,
    text: line.text,
    progress: line.progress(adjusted, end).clamp(0.0, 1.0),
  );
}

// 每个固定行位独立保存文字与着色进度，便于判断间奏时是否需要重绘。
typedef DesktopRow = ({String text, double progress});
typedef DesktopRows = ({DesktopRow top, DesktopRow bottom});

class DesktopTimeline {
  final List<LyricLine> source;
  final List<LyricLine> sentences;

  // 只在更换歌词时过滤空标记。原始时间轴仍用于逐字进度，避免间奏被算进演唱时长。
  DesktopTimeline(this.source)
    : sentences = source.where((line) => line.text.trim().isNotEmpty).toList();

  // 直接按校准后的时间查找有效句序，跳转或重复副歌不依赖前一帧的显示状态。
  DesktopRows rows(int adjustedMs, LyricFrame frame, {String fallback = ''}) {
    const empty = (text: '', progress: 0.0);
    if (sentences.isEmpty) {
      return (top: (text: fallback, progress: 0.0), bottom: empty);
    }
    final index = currentLine(sentences, adjustedMs);
    if (index < 0) {
      return (
        top: (text: sentences.first.text, progress: 0.0),
        bottom: sentences.length > 1
            ? (text: sentences[1].text, progress: 0.0)
            : empty,
      );
    }
    final current = sentences[index];
    final active = (
      text: current.text,
      progress: frame.text.trim().isEmpty ? 1.0 : frame.progress,
    );
    // 首句直接配第二句。之后保留刚唱完的行，距下一句一秒才换字，
    // 短句最多提前半个句间距，保证每次只替换空闲行。末句保留上一行。
    DesktopRow other = index == 0
        ? empty
        : (text: sentences[index - 1].text, progress: 1.0);
    if (index + 1 < sentences.length) {
      final next = sentences[index + 1];
      final lead = ((next.start - current.start) ~/ 2).clamp(0, 1000);
      if (index == 0 || adjustedMs >= next.start - lead) {
        other = (text: next.text, progress: 0.0);
      }
    }
    return index.isEven
        ? (top: active, bottom: other)
        : (top: other, bottom: active);
  }
}

// 确认歌词时反向应用校准值，防止跳转后仍落在上一句。
Duration lyricPosition(LyricLine line, int delayMs) =>
    Duration(milliseconds: (line.start + delayMs).clamp(0, 0x7fffffff));
