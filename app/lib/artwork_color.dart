// 文件名：artwork_color.dart。功能：提取封面代表色。用途：以小尺寸像素统计生成动态主题，无可用颜色时保留手动配色。
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';

// 按色相聚类，压低灰色和极暗区域的权重，避免大片黑色背景淹没局部色彩。
Color? dominantColor(Uint8List rgba) {
  final weights = List.filled(24, 0.0);
  final samples = List<Color?>.filled(24, null);
  final strongest = List.filled(24, 0.0);
  int best = 0;
  for (int i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < 160) continue;
    final color = Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]);
    final hsv = HSVColor.fromColor(color);
    if (hsv.saturation < .14 || hsv.value < .13) continue;
    final bucket = (hsv.hue / 15).round() % 24;
    final weight = hsv.saturation * hsv.value;
    weights[bucket] += weight;
    if (weight > strongest[bucket]) {
      strongest[bucket] = weight;
      samples[bucket] = color;
    }
    if (weights[bucket] > weights[best]) best = bucket;
  }
  return samples[best];
}

// 只解码缩略帧并及时释放原生图像，文件损坏或热更新时允许退回默认主题。
Future<Color?> extractColor(Future<Uint8List?> bytes) async {
  try {
    final encoded = await bytes;
    if (encoded == null || encoded.isEmpty) return null;
    final codec = await ui.instantiateImageCodec(
      encoded,
      targetWidth: 40,
      targetHeight: 40,
    );
    try {
      final frame = await codec.getNextFrame();
      try {
        final pixels = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        return pixels == null
            ? null
            : dominantColor(pixels.buffer.asUint8List());
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  } catch (_) {
    return null;
  }
}
