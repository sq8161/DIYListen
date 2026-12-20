// 文件名：brand.dart。功能：绘制唱片与声波标志。用途：让Windows图标、启动页和侧栏共用同一套矢量图形。
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;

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
    // 部分安卓图形驱动无法绘制带渐变的描边，手机端使用相同色系的实色图形。
    if (defaultTargetPlatform == TargetPlatform.android) {
      ink
        ..shader = null
        ..color = const Color(0xff62edd3);
    }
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

// 缺少封面时按容器尺寸绘制青蓝唱片，避免分发额外的位图或向用户曲库写入占位文件。
class DefaultArtwork extends StatelessWidget {
  // 列表缩略图、播放页和加载失败共用一个可缩放的封面。
  const DefaultArtwork({super.key});
  // 深色唱片与浅色渐变背景保证缩小后也能识别中心标志。
  @override
  Widget build(BuildContext context) => Semantics(
    label: 'DIYListen默认封面',
    child: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff91f1d7), Color(0xff4683b2), Color(0xff17233f)],
        ),
      ),
      child: FractionallySizedBox(
        widthFactor: .78,
        heightFactor: .78,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: SweepGradient(
              colors: [
                Color(0xff101929),
                Color(0xff405269),
                Color(0xff091522),
                Color(0xff1c2c40),
                Color(0xff415664),
                Color(0xff0b1928),
                Color(0xff101929),
              ],
            ),
            boxShadow: [
              BoxShadow(
                blurRadius: 12,
                offset: Offset(2, 6),
                color: Color(0x55081628),
              ),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            fit: StackFit.expand,
            children: [
              for (final scale in [.95, .88, .79, .74, .63, .57])
                FractionallySizedBox(
                  widthFactor: scale,
                  heightFactor: scale,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0x28adcbe2),
                        width: .7,
                      ),
                    ),
                  ),
                ),
              const FractionallySizedBox(
                widthFactor: .42,
                heightFactor: .42,
                child: ClipOval(child: CustomPaint(painter: ListenMark())),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
