// 文件名：brand.dart。功能：绘制唱片与声波标志。用途：让Windows图标、启动页和侧栏共用同一套矢量图形。
import 'package:material_ui/material_ui.dart';

class ListenMark extends CustomPainter {
  // 图形按逻辑边长缩放，避免在小图标上使用细文字。
  const ListenMark();

  // 先绘制深色圆角底板，再用渐变唱片环和三根音柱表示正在播放的声音。
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 100, size.height / 100);
    const bounds = Rect.fromLTWH(0, 0, 100, 100);
    canvas.drawRRect(
      RRect.fromRectAndRadius(bounds, const Radius.circular(24)),
      Paint()..color = const Color(0xff11202c),
    );
    final ink = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xffabffcf), Color(0xff42e4c4), Color(0xff69b9ff)],
      ).createShader(bounds)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 8;
    canvas.drawArc(
      const Rect.fromLTWH(15, 15, 70, 70),
      -2.36,
      5.36,
      false,
      ink,
    );
    for (final (x, height) in const [(35.0, 10.0), (50.0, 20.0), (65.0, 7.0)]) {
      canvas.drawLine(Offset(x, 50 - height), Offset(x, 50 + height), ink);
    }
    canvas.restore();
  }

  // 标志没有动态状态，仅在尺寸变化时重绘。
  @override
  bool shouldRepaint(ListenMark oldDelegate) => false;
}

// 在启动页和侧栏使用相同设计并为无障碍阅读器提供应用名称。
Widget listenMark(double size) => Semantics(
  label: 'DIYListen',
  child: CustomPaint(size: Size.square(size), painter: const ListenMark()),
);
