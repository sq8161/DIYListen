// 文件名：lyrics.dart。功能：解析普通和增强LRC。用途：由统一播放时钟推算主窗口与悬浮歌词的着色位置。
typedef TimedPart = ({int start, String text});

class LyricLine {
  final int start;
  final String text;
  final List<TimedPart> parts;
  // 保留原始分段，便于区分重复副歌的行首时间和行内的逐字时间。
  LyricLine(this.start, this.text, [this.parts = const []]);
  // 返回当前已唱的字符比例。带行内标记的部分只在相邻标记间插值。
  double progress(int position, int next) {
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
  for (final raw in source.split(RegExp(r'\r?\n'))) {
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
      result.add(LyricLine(parts.first.start, text, parts));
    } else {
      for (final part in parts)
        result.add(LyricLine(part.start, parts.last.text.trim()));
    }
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
