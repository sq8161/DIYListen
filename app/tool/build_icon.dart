// 文件名：build_icon.dart。功能：将播放器标志编码为多分辨率ICO。用途：通过flutter test显式执行，更新Windows资源文件。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:diylisten/brand.dart';
import 'package:flutter_test/flutter_test.dart';

// 使用Flutter自己的绘制后端生成图标，使应用内外的标志保持一致。
void main() {
  testWidgets('生成Windows多尺寸原生图标', (tester) async {
    await tester.runAsync(writeIcon);
  });
}

// ICO目录项保存每个PNG帧的长度和偏移，256像素按格式规定记为零。
Future<void> writeIcon() async {
  const sizes = [16, 24, 32, 48, 64, 128, 256];
  final header = ByteData(6 + 16 * sizes.length)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, sizes.length, Endian.little);
  final frames = BytesBuilder();
  for (final (index, width) in sizes.indexed) {
    final recorder = PictureRecorder();
    const ListenMark().paint(Canvas(recorder), Size.square(width.toDouble()));
    final picture = recorder.endRecording();
    final frame = await picture.toImage(width, width);
    final png = (await frame.toByteData(format: ImageByteFormat.png))!;
    frame.dispose();
    picture.dispose();
    final offset = 6 + 16 * index;
    header
      ..setUint8(offset, width % 256)
      ..setUint8(offset + 1, width % 256)
      ..setUint16(offset + 4, 1, Endian.little)
      ..setUint16(offset + 6, 32, Endian.little)
      ..setUint32(offset + 8, png.lengthInBytes, Endian.little)
      ..setUint32(
        offset + 12,
        header.lengthInBytes + frames.length,
        Endian.little,
      );
    frames.add(png.buffer.asUint8List());
  }
  await File(
    'windows/runner/resources/app_icon.ico',
  ).writeAsBytes([...header.buffer.asUint8List(), ...frames.takeBytes()]);
}
