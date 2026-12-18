// 文件名：appearance_panel.dart。功能：编辑主题、背景和播放页布局。用途：在设置中心即时预览当前曲库外观，保留独立的窗口行为设置。
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'brand.dart';
import 'desktop_settings.dart';

class AppearancePanel extends StatefulWidget {
  final DesktopController desktop;
  final Widget? Function() artwork;
  // 复用主窗口的封面解析入口，确保预览与实际播放的绑定一致。
  const AppearancePanel(this.desktop, this.artwork, {super.key});
  // 把页签和图片导入状态限定在本次打开的设置窗口。
  @override
  State<AppearancePanel> createState() => _AppearancePanelState();
}

class _AppearancePanelState extends State<AppearancePanel> {
  int tab = 0;
  bool importing = false;
  String warning = '';
  // 当前项目的外观修改交给桌面控制器统一通知主窗口。
  DesktopController get desktop => widget.desktop;
  // 每次读取最新设置，重置后不再引用旧对象。
  DesktopSettings get settings => desktop.settings;
  // 只管理背景和布局字段，快捷键及托盘配置由其他页负责。
  Appearance get look => settings.look;

  // 用户取消选图时保持旧壁纸，解码成功才原子替换本项目的副本。
  Future<void> choosePicture() async {
    if (importing) return;
    setState(() {
      importing = true;
      warning = '';
    });
    try {
      final selected = await DesktopController.channel.invokeMethod<String>(
        'wallpaper',
      );
      if (selected == null || !mounted) return;
      final picture = await importWallpaper(File(selected));
      if (mounted) desktop.replaceWallpaper(picture);
    } on FormatException catch (error) {
      if (mounted) setState(() => warning = error.message);
    } catch (_) {
      if (mounted) setState(() => warning = '图片读取或保存失败，原有背景未更改。');
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  // 清除只针对数据库副本，不会删除原始文件。切到纯色等模式时仍可保留副本供切回。
  void clearPicture() {
    try {
      desktop.replaceWallpaper(null);
      setState(() => warning = '');
    } catch (_) {
      setState(() => warning = '无法清除背景副本，请稍后重试。');
    }
  }

  // 只在用户应用颜色时停用封面取色，取消颜色选择不改变现有主题。
  Future<void> chooseColor() async {
    final initial = look.customColor ?? accents[settings.accent].$2;
    final color = await showDialog<Color>(
      context: context,
      builder: (_) => AccentPicker(initial),
    );
    if (!mounted || color == null) return;
    look.customColor = color;
    settings.followArtwork = false;
    desktop.save();
  }

  // 恢复视觉设置而不改变窗口位置、迷你置顶、已导入图片或用户深浅模式偏好。
  void reset() {
    settings
      ..look = Appearance()
      ..stage = 0
      ..meter = 1
      ..accent = 0
      ..followArtwork = false
      ..left = null
      ..right = null;
    setState(() => warning = '');
    desktop.save();
  }

  // 预览复用背景图层和当前专辑图。封面位置与播放页一致，切到歌词专注时突出歌曲标题。
  Widget preview(BuildContext context) {
    final song = desktop.model.current;
    final artwork = widget.artwork();
    final colors = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        height: 116,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ListenBackdrop(
              look,
              picture: desktop.wallpaper,
              artwork: artwork,
              stage: true,
              scale: .45,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                textDirection: look.coverRight && settings.stage != 2
                    ? TextDirection.rtl
                    : TextDirection.ltr,
                children: [
                  if (settings.stage != 2) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(
                        settings.stage == 1 ? 44 : 10,
                      ),
                      child: SizedBox.square(
                        dimension: 80,
                        child: artwork ?? const DefaultArtwork(),
                      ),
                    ),
                    const SizedBox(width: 18),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: settings.stage == 2
                          ? CrossAxisAlignment.center
                          : CrossAxisAlignment.start,
                      children: [
                        Text(
                          '外观预览  ·  ${stageNames[settings.stage]}',
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          song?.title ?? 'DIYListen',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          song?.artist ?? '本地音乐播放器',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 所有连续调节即时预览，鼠标释放或键盘调整完成才提交数据库。
  Widget slider(
    String title,
    int value,
    int low,
    int high,
    ValueChanged<int> change, {
    String suffix = '',
    int step = 1,
  }) {
    return Row(
      children: [
        SizedBox(width: 94, child: Text(title)),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            min: low.toDouble(),
            max: high.toDouble(),
            divisions: (high - low) ~/ step,
            label: '$value$suffix',
            onChanged: (next) {
              change(next.round());
              desktop.previewAppearance();
            },
            onChangeEnd: (_) => desktop.save(),
          ),
        ),
        SizedBox(
          width: 55,
          child: Text('$value$suffix', textAlign: TextAlign.end),
        ),
      ],
    );
  }

  // 配色板使用颜色名称提示和选中标志，与深浅模式共同切换。
  List<Widget> themes(BuildContext context) {
    final model = desktop.model;
    final custom = look.customColor;
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('深色模式'),
        value: model.dark,
        onChanged: (_) => model.toggleTheme(),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('跟随歌曲封面取色'),
        subtitle: const Text('缺少封面或颜色偏灰时，使用下方主题色。'),
        value: settings.followArtwork,
        onChanged: (enabled) {
          settings.followArtwork = enabled;
          desktop.save();
        },
      ),
      const Divider(),
      const SizedBox(height: 8),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final (index, accent) in accents.indexed)
            Tooltip(
              message: accent.$1,
              child: Semantics(
                label: accent.$1,
                selected: custom == null && index == settings.accent,
                child: IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: model.dark ? accent.$2 : accent.$3,
                    foregroundColor: model.dark ? Colors.black : Colors.white,
                  ),
                  onPressed: () {
                    settings.accent = index;
                    look.customColor = null;
                    settings.followArtwork = false;
                    desktop.save();
                  },
                  icon: Icon(
                    custom == null && index == settings.accent
                        ? Icons.check_rounded
                        : null,
                    size: 19,
                  ),
                ),
              ),
            ),
          OutlinedButton.icon(
            onPressed: chooseColor,
            icon: const Icon(Icons.colorize_rounded, size: 18),
            label: Text(custom == null ? '自定义' : accentHex(custom)),
          ),
        ],
      ),
      const SizedBox(height: 14),
      const Text('主题色用于选中项、播放按钮和频谱。对比度过低时自动调整明度。'),
    ];
  }

  // 图片和封面共用模糊控制。未导入图片时点击自选入口直接打开文件选择器。
  List<Widget> backgrounds(BuildContext context) {
    final photo =
        look.mode == BackgroundMode.picture ||
        look.mode == BackgroundMode.artwork;
    return [
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final (index, name) in ['默认', '柔光渐变', '歌曲封面', '自选图片'].indexed)
            ChoiceChip(
              label: Text(name),
              selected: look.mode.index == index,
              onSelected: importing
                  ? null
                  : (_) {
                      final next = BackgroundMode.values[index];
                      if (next == BackgroundMode.picture &&
                          desktop.wallpaper == null) {
                        choosePicture();
                        return;
                      }
                      look.mode = next;
                      warning = '';
                      desktop.save();
                    },
            ),
        ],
      ),
      const SizedBox(height: 8),
      if (look.mode != BackgroundMode.plain)
        slider(
          '界面透明度',
          look.transparency,
          0,
          55,
          (v) => look.transparency = v,
          suffix: '%',
        ),
      if (photo) slider('背景模糊', look.blur, 0, 48, (v) => look.blur = v),
      if (look.mode == BackgroundMode.artwork && widget.artwork() == null)
        const Text('当前歌曲没有封面，已使用主题渐变。'),
      if (desktop.wallpaper != null)
        Wrap(
          spacing: 10,
          children: [
            OutlinedButton.icon(
              onPressed: importing ? null : choosePicture,
              icon: const Icon(Icons.image_outlined),
              label: const Text('更换图片'),
            ),
            TextButton(
              onPressed: importing ? null : clearPicture,
              child: const Text('清除图片副本'),
            ),
          ],
        ),
      if (importing) const LinearProgressIndicator(),
      if (warning.isNotEmpty)
        Text(
          warning,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      const SizedBox(height: 8),
      Text(
        '透明度控制应用内背景的可见程度。自选图片会保存缩放副本，并随曲库导出。支持JPG、PNG、WebP和BMP。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ];
  }

  // 以布局类型决定可调参数，专注页使用最大行宽，双栏页使用图文比例。
  List<Widget> layouts() => [
    for (final stage in [true, false])
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(stage ? '播放页样式' : '音乐频谱'),
        trailing: DropdownButton<int>(
          value: stage ? settings.stage : settings.meter,
          items: [
            for (final (i, name) in (stage ? stageNames : meterNames).indexed)
              DropdownMenuItem(value: i, child: Text(name)),
          ],
          onChanged: (next) {
            if (next == null) return;
            if (stage) {
              settings.stage = next;
            } else {
              settings.meter = next;
            }
            desktop.save();
          },
        ),
      ),
    if (settings.stage == 2)
      slider(
        '歌词最大宽度',
        look.focusWidth,
        480,
        1200,
        (v) => look.focusWidth = v,
        step: 20,
      )
    else ...[
      slider(
        '封面区占比',
        look.coverShare,
        32,
        60,
        (v) => look.coverShare = v,
        suffix: '%',
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('封面在右侧'),
        value: look.coverRight,
        onChanged: (value) {
          look.coverRight = value;
          desktop.save();
        },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('显示音频规格'),
        value: look.details,
        onChanged: (value) {
          look.details = value;
          desktop.save();
        },
      ),
    ],
  ];

  // 保留原来的窗口记忆与三栏复位，独立复位不会修改播放页。
  List<Widget> windows() => [
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('记住窗口位置和大小'),
      subtitle: const Text('重新打开项目时恢复上次退出时的窗口状态。'),
      value: settings.remember,
      onChanged: (enabled) {
        settings.remember = enabled;
        if (!enabled) settings.bounds = null;
        desktop.save();
      },
    ),
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('三栏布局'),
      subtitle: const Text('拖动分隔线调整宽度，双击可重置单侧。'),
      trailing: OutlinedButton(
        onPressed: () {
          settings.left = null;
          settings.right = null;
          desktop.save();
        },
        child: const Text('恢复默认'),
      ),
    ),
  ];

  // 使用同一滚动区域兼容小窗口，切换分类时回到预览区域。
  @override
  Widget build(BuildContext context) => ListView(
    key: ValueKey(tab),
    children: [
      preview(context),
      const SizedBox(height: 12),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
            spacing: 4,
            children: [
              for (final (i, name) in ['主题', '背景', '播放布局', '窗口'].indexed)
                TextButton(
                  style: TextButton.styleFrom(
                    backgroundColor: i == tab
                        ? Theme.of(context).colorScheme.secondaryContainer
                        : null,
                    foregroundColor: i == tab
                        ? Theme.of(context).colorScheme.onSecondaryContainer
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  onPressed: () => setState(() => tab = i),
                  child: Text(name),
                ),
            ],
          ),
          TextButton.icon(
            onPressed: importing ? null : reset,
            icon: const Icon(Icons.restart_alt, size: 18),
            label: const Text('重置外观'),
          ),
        ],
      ),
      const SizedBox(height: 6),
      ...switch (tab) {
        0 => themes(context),
        1 => backgrounds(context),
        2 => layouts(),
        _ => windows(),
      },
    ],
  );
}

class AccentPicker extends StatefulWidget {
  final Color initial;
  // 十六进制与RGB滑块共用同一个选色结果。
  const AccentPicker(this.initial, {super.key});
  // 取消时直接销毁临时选色，不向曲库写入。
  @override
  State<AccentPicker> createState() => _AccentPickerState();
}

class _AccentPickerState extends State<AccentPicker> {
  late Color color = widget.initial;
  late final input = TextEditingController(text: accentHex(color));
  bool valid = true;
  // 释放颜色输入框，不跨弹窗保留焦点和历史。
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  // 仅替换本次滑动的颜色通道，另外两个分量保持原值。
  void channel(int shift, int next) {
    setState(() {
      color = Color((color.toARGB32() & ~(255 << shift)) | (next << shift));
      valid = true;
      input.text = accentHex(color);
    });
  }

  // 输入非法色值时保留上个有效颜色，只有六位合法色值可以提交。
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('自定义主题色'),
    content: SizedBox(
      width: 350,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                CircleAvatar(backgroundColor: color, radius: 22),
                const SizedBox(width: 14),
                Expanded(
                  child: TextField(
                    controller: input,
                    decoration: InputDecoration(
                      labelText: '十六进制色值',
                      errorText: valid ? null : '请输入六位色值，如#64E4BF',
                    ),
                    onChanged: (value) => setState(() {
                      final parsed = parseAccent(value);
                      valid = parsed != null;
                      if (parsed != null) color = parsed;
                    }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            for (final (label, shift) in [('红', 16), ('绿', 8), ('蓝', 0)])
              Row(
                children: [
                  Text(label),
                  Expanded(
                    child: Slider(
                      value: ((color.toARGB32() >> shift) & 255).toDouble(),
                      min: 0,
                      max: 255,
                      divisions: 255,
                      onChanged: (v) => channel(shift, v.round()),
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    child: Text(
                      '${(color.toARGB32() >> shift) & 255}',
                      textAlign: TextAlign.end,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: valid ? () => Navigator.pop(context, color) : null,
        child: const Text('应用'),
      ),
    ],
  );
}
