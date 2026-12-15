// 文件名：audio_panel.dart。功能：显示均衡器和播放输出偏好。用途：为设置中心与播放栏提供同一个实时音效面板。
import 'package:material_ui/material_ui.dart';
import 'audio_engine.dart';

// 在现有播放会话中调音，不关闭媒体库或重建播放器。
Future<void> showAudioPanel(BuildContext context, AudioEngine engine) =>
    showDialog<void>(context: context, builder: (_) => AudioPanel(engine));

class AudioPanel extends StatefulWidget {
  final AudioEngine engine;
  // 多个入口共享正在播放的原生实例和项目设置。
  const AudioPanel(this.engine, {super.key});
  // 滑块拖动期间暂存预览数值，结束后只提交一次滤镜更新。
  @override
  State<AudioPanel> createState() => _AudioPanelState();
}

class _AudioPanelState extends State<AudioPanel> {
  // 所有操作均委托给当前项目的音频引擎。
  AudioEngine get engine => widget.engine;
  // 每次重新读取引用，便于恢复默认后立即更新两个标签页。
  AudioSettings get settings => engine.settings;
  int? dragging, preview;
  // 显示有符号增益，频段为零时保持视觉简洁。
  String gainLabel(int value) => value > 0 ? '+$value' : '$value';
  // 高于一千赫兹的频段使用常用的千赫兹短标记。
  String frequencyLabel(int hz) => hz >= 1000 ? '${hz ~/ 1000}k' : '$hz';

  // 恢复整套音频偏好不改变用户音量、队列、进度和静音状态。
  void reset() {
    engine.settings = AudioSettings();
    engine.update(transition: true);
  }

  // 在统一基线上绘制各频段。改变增益会开启均衡器，关闭开关保留曲线。
  Widget band(BuildContext context, int index) {
    final gain = dragging == index ? preview! : settings.bands[index];
    final colors = Theme.of(context).colorScheme;
    final hz = frequencies[index];
    return Expanded(
      child: Column(
        children: [
          Text(
            gainLabel(gain),
            style: TextStyle(
              color: gain == 0 ? colors.onSurfaceVariant : colors.primary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          Expanded(
            child: RotatedBox(
              quarterTurns: 3,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 7,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 15,
                  ),
                ),
                child: Slider(
                  value: gain.toDouble(),
                  min: -12,
                  max: 12,
                  divisions: 24,
                  activeColor: settings.equalizer
                      ? colors.primary
                      : colors.outline,
                  semanticFormatterCallback: (value) =>
                      '$hz赫兹，${value.round()}分贝',
                  onChanged: (value) => setState(() {
                    dragging = index;
                    preview = value.round();
                  }),
                  onChangeEnd: (value) {
                    dragging = null;
                    settings.bands[index] = value.round();
                    settings.equalizer = true;
                    engine.update();
                  },
                ),
              ),
            ),
          ),
          Text(
            frequencyLabel(hz),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
        ],
      ),
    );
  }

  // 预设仅覆盖均衡曲线，其他音频设置不变。窄窗口可横向滚动频段。
  Widget equalizer(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('十段均衡器'),
          subtitle: Text(
            settings.equalizer
                ? '当前曲线 · ${settings.preset}'
                : '已关闭，拖动频段或选择预设即可开启',
          ),
          value: settings.equalizer,
          onChanged: (enabled) {
            settings.equalizer = enabled;
            engine.update();
          },
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final preset in presets.entries)
              ChoiceChip(
                label: Text(preset.key),
                selected: settings.equalizer && settings.preset == preset.key,
                onSelected: (_) {
                  settings.bands = List.of(preset.value);
                  settings.equalizer = true;
                  engine.update();
                },
              ),
          ],
        ),
        const SizedBox(height: 18),
        Container(
          height: 246,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 16),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withValues(alpha: .48),
            borderRadius: BorderRadius.circular(18),
          ),
          child: LayoutBuilder(
            builder: (context, bounds) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: bounds.maxWidth < 460 ? 460 : bounds.maxWidth,
                child: Row(
                  children: [
                    for (int index = 0; index < frequencies.length; index++)
                      band(context, index),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '频率（Hz） · 增益±12dB · 自动预留${settings.headroom.round()}dB余量',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  // 输出设备仅从系统枚举结果中选择，已失效的设备回退到默认项。
  Widget output(BuildContext context) {
    final devices = engine.devices;
    final selected =
        devices
            .where((item) => item.name == settings.device)
            .firstOrNull
            ?.name ??
        'auto';
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        InputDecorator(
          decoration: const InputDecoration(
            labelText: '音频输出设备',
            border: OutlineInputBorder(),
            prefixIcon: Icon(Icons.speaker_outlined),
            isDense: true,
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: selected,
              isDense: true,
              isExpanded: true,
              items: [
                for (final device in devices)
                  DropdownMenuItem(
                    value: device.name,
                    child: Text(
                      device.name == 'auto'
                          ? '跟随系统默认设备'
                          : device.description.isEmpty
                          ? device.name
                          : device.description,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  settings.device = value;
                  engine.update();
                }
              },
            ),
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            const Text('播放速度'),
            Expanded(
              child: Slider(
                min: .5,
                max: 2,
                divisions: 30,
                value: settings.rate,
                onChanged: (value) {
                  settings.rate = (value * 20).round() / 20;
                  engine.update();
                },
              ),
            ),
            TextButton(
              onPressed: () {
                settings.rate = 1;
                engine.update();
              },
              child: Text('${settings.rate.toStringAsFixed(2)}×'),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('音量标准化'),
          subtitle: Text(
            settings.normalize && engine.status.isNotEmpty
                ? engine.status
                : '本地静音采样，减小歌曲之间的音量差异',
          ),
          value: settings.normalize,
          onChanged: (enabled) {
            settings.normalize = enabled;
            engine.update();
          },
        ),
        if (engine.analyzing) const LinearProgressIndicator(),
        const Divider(height: 28),
        const Text('切歌方式'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          children: [
            for (final mode in TransitionMode.values)
              ChoiceChip(
                label: Text(mode.label),
                selected: mode == settings.mode,
                onSelected: (_) {
                  settings.mode = mode;
                  engine.update(transition: true);
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (settings.mode == TransitionMode.fade)
          Row(
            children: [
              const Text('渐变时长'),
              Expanded(
                child: Slider(
                  min: 200,
                  max: 2000,
                  divisions: 18,
                  value: settings.fadeMs.toDouble(),
                  onChanged: (value) {
                    settings.fadeMs = value.round();
                    engine.update();
                  },
                ),
              ),
              Text('${settings.fadeMs}ms'),
            ],
          ),
        Text(switch (settings.mode) {
          TransitionMode.normal => '按当前队列顺序切换歌曲。',
          TransitionMode.fade => '播放、暂停和切歌时平滑调整音量，前后两首不会重叠。',
          TransitionMode.gapless =>
            '提前加入下一首，交由解码器连续播放。随机换轮、手动切歌或音频格式变化时可能有短暂停顿。',
        }, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }

  // 限制弹窗最大尺寸，保持标题与退出按钮可见，内容单独滚动。
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: engine,
    builder: (context, child) => Dialog(
      insetPadding: const EdgeInsets.all(18),
      child: SizedBox(
        width: 740,
        height: 590,
        child: DefaultTabController(
          length: 2,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(26, 16, 26, 12),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        '音频增强',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(onPressed: reset, child: const Text('恢复默认')),
                    IconButton(
                      tooltip: '关闭音频增强',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const TabBar(
                  tabs: [
                    Tab(text: '均衡器'),
                    Tab(text: '播放与输出'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [equalizer(context), output(context)],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
