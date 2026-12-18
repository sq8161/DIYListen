// 文件名：appearance.dart。功能：保存曲库外观、缩放自选图片并绘制背景。用途：为主页、播放页和设置预览提供一致的配色与透明度。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/sqlite3.dart';

enum BackgroundMode { plain, gradient, artwork, picture }

class Appearance {
  BackgroundMode mode = BackgroundMode.plain;
  int blur = 20, transparency = 32, coverShare = 47, focusWidth = 880;
  bool coverRight = false, details = true;
  Color? customColor;

  // 保留旧版的纯色曲库与播放页柔光，升级时不改变原来的布局。
  Appearance();

  // 按字段验证配置，防止截断的备份、未知模式或越界百分比使布局失败。
  factory Appearance.restore(Object? saved) {
    final result = Appearance();
    if (saved is! Map) return result;
    // 数值范围与滑块保持一致，防止外部修改导致组件断言失败。
    int bounded(String key, int fallback, int low, int high) {
      final value = saved[key];
      return value is int ? value.clamp(low, high) : fallback;
    }

    for (final mode in BackgroundMode.values) {
      if (saved['mode'] == mode.name) result.mode = mode;
    }
    result.blur = bounded('blur', result.blur, 0, 48);
    result.transparency = bounded('transparency', result.transparency, 0, 55);
    result.coverShare = bounded('coverShare', result.coverShare, 32, 60);
    result.focusWidth = bounded('focusWidth', result.focusWidth, 480, 1200);
    result.coverRight = saved['coverRight'] == true;
    result.details = saved['details'] != false;
    final rgb = saved['rgb'];
    if (rgb is int && rgb >= 0 && rgb <= 0xffffff)
      result.customColor = Color(0xff000000 | rgb);
    return result;
  }

  // 与桌面偏好共同写入小型JSON，滑块拖动不重复保存大图片。
  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'blur': blur,
    'transparency': transparency,
    'coverShare': coverShare,
    'focusWidth': focusWidth,
    'coverRight': coverRight,
    'details': details,
    'rgb': customColor == null ? null : customColor!.toARGB32() & 0xffffff,
  };

  // 侧栏和底栏在壁纸上保留一层色板，避免背景纹理干扰小字号信息。
  Color panel(Color color) => mode == BackgroundMode.plain
      ? color
      : color.withValues(alpha: 1 - transparency / 100);
}

// 保存规范化的RGB色值，不接受透明通道，以免用户意外隐藏交互控件。
Color? parseAccent(String input) {
  final digits = input.trim().replaceFirst(RegExp(r'^#'), '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(digits)) return null;
  return Color(0xff000000 | int.parse(digits, radix: 16));
}

// 显示可复制的十六进制配色，保留前导零。
String accentHex(Color color) =>
    '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

// 用户自定义颜色先作为种子生成配套色阶；在亮暗背景上对比度不足时使用同色系的可读色阶。
ColorScheme listenPalette({
  required bool dark,
  required (String, Color, Color) preset,
  Color? custom,
  Color? artwork,
}) {
  final generated = ColorScheme.fromSeed(
    seedColor: artwork ?? custom ?? preset.$2,
    brightness: dark ? Brightness.dark : Brightness.light,
  );
  final surface = dark ? const Color(0xff15181f) : Colors.white;
  Color primary = generated.primary;
  if (artwork == null) {
    if (custom == null) {
      primary = dark ? preset.$2 : preset.$3;
    } else {
      final foreground = custom.computeLuminance(),
          background = surface.computeLuminance();
      if ((math.max(foreground, background) + .05) /
              (math.min(foreground, background) + .05) >=
          4.5)
        primary = custom;
    }
  }
  return generated.copyWith(
    primary: primary,
    surface: surface,
    onPrimary: primary.computeLuminance() > .179 ? Colors.black : Colors.white,
  );
}

const maxWallpaperBytes = 16 * 1024 * 1024;

// 只读用户选择的本地图片，限制压缩文件、解码像素和存储大小。统一转成首帧PNG，避免记录原图路径或定位信息。
Future<Uint8List> importWallpaper(File file) async {
  if (await file.length() > 32 * 1024 * 1024)
    throw const FormatException('请选择不超过32MB的图片');
  final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final width = descriptor.width, height = descriptor.height;
      if (width <= 0 || height <= 0 || width * height > 64000000)
        throw const FormatException('图片像素过大或尺寸无效');
      final scale = math.min(1.0, 1920 / math.max(width, height));
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (width * scale).round()),
        targetHeight: math.max(1, (height * scale).round()),
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final png = await frame.image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (png == null || png.lengthInBytes > maxWallpaperBytes)
            throw const FormatException('无法生成背景副本，请选择较小的图片');
          return Uint8List.sublistView(png);
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

// 单独存储图片字节，便携导出和数据库快照均复制此表。读取时避免加载体积异常的记录。
Uint8List? readWallpaper(Database db) {
  final rows = db.select(
    "SELECT preferences FROM view_settings WHERE scope='wallpaper' AND typeof(preferences)='blob' AND length(preferences) BETWEEN 8 AND ?",
    [maxWallpaperBytes],
  );
  return rows.isEmpty ? null : rows.single['preferences'] as Uint8List;
}

// 图片与模式需要在同一事务里切换。失败时回滚两项，避免新图片与旧偏好不一致。
void writeWallpaper(
  Database db,
  Uint8List? picture,
  void Function() saveSettings,
) {
  db.execute('SAVEPOINT change_wallpaper');
  try {
    if (picture == null) {
      db.execute("DELETE FROM view_settings WHERE scope='wallpaper'");
    } else {
      db.execute("INSERT OR REPLACE INTO view_settings VALUES('wallpaper',?)", [
        picture,
      ]);
    }
    saveSettings();
  } catch (_) {
    db.execute('ROLLBACK TO change_wallpaper');
    rethrow;
  } finally {
    db.execute('RELEASE change_wallpaper');
  }
}

class ListenBackdrop extends StatelessWidget {
  final Appearance look;
  final Widget? artwork;
  final Uint8List? picture;
  final bool stage;
  final double scale;
  // 设置预览缩小模糊半径，按同样比例显示实际页面效果。
  const ListenBackdrop(
    this.look, {
    super.key,
    this.artwork,
    this.picture,
    this.stage = false,
    this.scale = 1,
  });

  // 背景独立合成，不给前景文字套透明度。图片缺失时显示主题渐变，始终保持可操作。
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final plain = look.mode == BackgroundMode.plain;
    final strength = plain
        ? (stage ? (colors.brightness == Brightness.dark ? .21 : .14) : 0.0)
        : look.transparency / 100;
    final blur = look.blur * scale;
    final image = switch (look.mode) {
      BackgroundMode.artwork => artwork,
      BackgroundMode.picture when picture != null => Image.memory(
        picture!,
        fit: BoxFit.cover,
        errorBuilder: (_, error, trace) => const SizedBox.shrink(),
      ),
      _ => null,
    };
    return IgnorePointer(
      child: RepaintBoundary(
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: colors.surface),
              if (strength > 0) ...[
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(
                        look.coverRight && stage ? .55 : -.55,
                        -.42,
                      ),
                      radius: 1.08,
                      colors: [
                        colors.primary.withValues(
                          alpha: strength * (plain ? 1 : .82),
                        ),
                        colors.surface.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
                if (!plain)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(.93, .94),
                        radius: .9,
                        colors: [
                          colors.tertiary.withValues(alpha: strength * .62),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                if (image != null) ...[
                  ImageFiltered(
                    enabled: blur > 0,
                    imageFilter: ui.ImageFilter.blur(
                      sigmaX: blur,
                      sigmaY: blur,
                      tileMode: ui.TileMode.clamp,
                    ),
                    child: image,
                  ),
                  ColoredBox(
                    color: colors.surface.withValues(alpha: 1 - strength),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
