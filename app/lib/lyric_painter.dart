// 文件名：lyric_painter.dart。功能：按真实字宽绘制已唱和未唱部分。用途：主窗口、预览与桌面共享同一文字排版。
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'lyric_settings.dart';

class LyricPainter extends CustomPainter {
  final String text, font;
  final double progress, size, stroke;
  final Color sung, waiting;
  final TextAlign alignment;
  // 拷贝本帧样式值，避免外部修改设置后旧画笔与新画笔相同。
  LyricPainter(
    this.text,
    this.progress,
    LyricSettings style,
    this.size, {
    this.stroke = 0,
    this.alignment = TextAlign.center,
    Color? pending,
    Color? active,
  }) : font = style.font,
       sung = active ?? Color(style.sung),
       waiting = pending ?? Color(style.waiting);

  // 将字符进度转换为排版后的横坐标，混合中英文或代理对时不按整行宽度平均分割。
  double boundary(TextPainter painter) {
    if (progress >= 1) return painter.width;
    if (progress <= 0) return 0;
    final letters = text.runes.toList();
    final offset = progress * letters.length;
    final index = offset.floor();
    if (index >= letters.length) return painter.width;
    final prefix = String.fromCharCodes(letters.take(index)).length;
    // Flutter插入符索引基于UTF-16，非基本平面字符占两个码元。
    double caret(int position) =>
        painter.getOffsetForCaret(TextPosition(offset: position), Rect.zero).dx;
    final x = caret(prefix),
        next = caret(prefix + (letters[index] > 0xffff ? 2 : 1));
    return x + (next - x) * (offset - index);
  }

  // 先画外描边与底色，再用精确裁切覆盖已唱部分。超长行缩放到当前画布内。
  @override
  void paint(Canvas canvas, Size bounds) {
    if (text.isEmpty || bounds.isEmpty) return;
    final style = TextStyle(
      fontFamily: font,
      fontSize: size,
      fontWeight: FontWeight.bold,
      height: 1.25,
    );
    // 不同前景色使用相同字体和字距，防止进度推进时整行发生位移。
    TextPainter layout(Paint brush) => TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(foreground: brush),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final base = layout(Paint()..color = waiting);
    final scale = math.min(
      1.0,
      math.min(
        bounds.width / (base.width + stroke * 2 + 2),
        bounds.height / (base.height + stroke * 2 + 2),
      ),
    );
    canvas.save();
    // 左右对齐也为描边预留空间，超长行仍按同一规则缩小。
    final space = bounds.width - base.width * scale;
    final inset = (stroke + 1) * scale;
    canvas.translate(switch (alignment) {
      TextAlign.left => inset,
      TextAlign.right => space - inset,
      _ => space / 2,
    }, (bounds.height - base.height * scale) / 2);
    canvas.scale(scale);
    if (stroke > 0) {
      final outline = layout(
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeJoin = StrokeJoin.round
          ..color = const Color(0xd9000000),
      );
      outline.paint(canvas, Offset.zero);
      outline.dispose();
    }
    base.paint(canvas, Offset.zero);
    if (progress > 0) {
      final accent = layout(Paint()..color = sung);
      canvas.clipRect(
        Rect.fromLTRB(
          -8,
          -8,
          boundary(base) + (progress >= 1 ? 8 : 0),
          base.height + 8,
        ),
      );
      accent.paint(canvas, Offset.zero);
      accent.dispose();
    }
    base.dispose();
    canvas.restore();
  }

  // 同一句歌词只在进度或外观发生变化时重画。
  @override
  bool shouldRepaint(LyricPainter old) =>
      text != old.text ||
      progress != old.progress ||
      size != old.size ||
      stroke != old.stroke ||
      alignment != old.alignment ||
      sung != old.sung ||
      waiting != old.waiting ||
      font != old.font;
}

class DesktopTextPainter extends CustomPainter {
  final LyricPainter current;
  final LyricPainter? following;

  // 实机悬浮层和设置预览使用相同的行距、对齐和缩放，两行独立着色。
  DesktopTextPainter(
    LyricSettings style,
    String text,
    double progress,
    String next,
    double followingProgress,
  ) : current = LyricPainter(
        text,
        progress,
        style,
        style.size.toDouble(),
        stroke: style.stroke.toDouble(),
        alignment: style.layout == DesktopLayout.staggered
            ? TextAlign.left
            : TextAlign.center,
      ),
      following = style.layout == DesktopLayout.single
          ? null
          : LyricPainter(
              next,
              followingProgress,
              style,
              style.size.toDouble(),
              stroke: style.stroke.toDouble(),
              alignment: style.layout == DesktopLayout.staggered
                  ? TextAlign.right
                  : TextAlign.center,
            );

  // 末句没有预读内容时保留原来的行位，避免在最后一句突然上下跳动。
  @override
  void paint(Canvas canvas, Size bounds) {
    if (following == null) {
      current.paint(canvas, bounds);
      return;
    }
    const gap = 4.0;
    final row = Size(bounds.width, (bounds.height - gap) / 2);
    current.paint(canvas, row);
    canvas.save();
    canvas.translate(0, row.height + gap);
    following!.paint(canvas, row);
    canvas.restore();
  }

  // 比较两行独立的样式快照，移动时间轴或切换布局后立即重绘。
  @override
  bool shouldRepaint(DesktopTextPainter old) =>
      current.shouldRepaint(old.current) ||
      (following == null) != (old.following == null) ||
      (following != null && following!.shouldRepaint(old.following!));
}

// 输出预乘透明度的图层。解锁时显示拖动背景，锁定后只保留歌词文字。
Future<Uint8List> desktopPixels(
  LyricSettings style,
  String text,
  double progress,
  int width,
  int height,
  double scale, {
  String following = '',
  double followingProgress = 0,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(scale);
  final bounds = Size(width / scale, height / scale);
  if (!style.locked) {
    // 分层窗口中完全透明的像素会穿透鼠标，给圆角和外边距保留最低非零透明度。
    canvas.drawRect(
      Offset.zero & bounds,
      Paint()..color = const Color(0x01000000),
    );
    final panel = RRect.fromRectAndRadius(
      (Offset.zero & bounds).deflate(4),
      const Radius.circular(18),
    );
    canvas.drawRRect(panel, Paint()..color = const Color(0xb31a202a));
    canvas.drawRRect(
      panel,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x55ffffff),
    );
    // 右下角的短斜线提示可以拖动边框，锁定时随背景一起隐藏。
    final corner = Offset(bounds.width - 11, bounds.height - 11);
    final grip = Paint()
      ..color = const Color(0x99ffffff)
      ..strokeWidth = 1.5;
    for (final length in [7.0, 13.0]) {
      canvas.drawLine(
        corner - Offset(length, 0),
        corner - Offset(0, length),
        grip,
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(bounds.width / 2, 14),
          width: 42,
          height: 4,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0x88ffffff),
    );
  }
  canvas.saveLayer(
    Offset.zero & bounds,
    Paint()..color = Color.fromRGBO(255, 255, 255, style.opacity / 100),
  );
  final top = style.layout == DesktopLayout.single ? 6.0 : 20.0;
  canvas.translate(18, top);
  DesktopTextPainter(
    style,
    text,
    progress,
    following,
    followingProgress,
  ).paint(canvas, Size(bounds.width - 36, bounds.height - top - 6));
  canvas.restore();
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bytes == null) throw StateError('无法读取歌词图像');
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
