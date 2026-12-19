// 文件名：audio_panel.dart。功能：显示均衡器和播放输出偏好。用途：为设置中心与播放栏提供同一个实时音效面板。
import 'package:material_ui/material_ui.dart';
import 'audio_engine.dart';

// 在现有播放会话中调音，不关闭媒体库或重建播放器。
Future<void> showAudioPanel(BuildContext context, AudioEngine engine) =>
    showDialog<void>(context: context, builder: (_) => AudioPanel(engine));

class _PreviewSlider extends StatefulWidget {
  final String name;
  final double value, minimum, maximum, initial;
  final int divisions;
  final String Function(double) label;
  final ValueChanged<double> save;
  // 持有当前数值与复位目标，允许不同量纲复用同一控件。
  const _PreviewSlider(
    this.name,
    this.value,
    this.minimum,
    this.maximum,
    this.divisions,
    this.label,
    this.save,
    this.initial,
  );
  // 独立暂存拖动数值，不将中间值写回项目。
  @override
  State<_PreviewSlider> createState() => _PreviewSliderState();
}

class _PreviewSliderState extends State<_PreviewSlider> {
  double? preview;
  // 点击数值回到默认，松手时才触发音频引擎更新。
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text(widget.name),
      Expanded(
        child: Slider(
          min: widget.minimum,
          max: widget.maximum,
          divisions: widget.divisions,
          value: preview ?? widget.value,
          onChanged: (value) => setState(() => preview = value),
          onChangeEnd: (value) {
            setState(() => preview = null);
            widget.save(value);
          },
        ),
      ),
      SizedBox(
        width: 96,
        child: Tooltip(
          message: '恢复默认值',
          child: TextButton(
            onPressed: () => widget.save(widget.initial),
            child: Text(widget.label(preview ?? widget.value)),
          ),
        ),
      ),
    ],
  );
}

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
  // 每次重新读取引用，便于恢复默认后立即更新全部标签页。
  AudioSettings get settings => engine.settings;
  int? dragging, preview;
  // 在面板出现后读取当前协商参数，兼容设备休眠后重新连接。
  @override
  void initState() {
    super.initState();
    engine.refreshOutput();
  }

  // 显示有符号增益，频段为零时保持视觉简洁。
  String gainLabel(int value) => value > 0 ? '+$value' : '$value';
  // 高于一千赫兹的频段使用常用的千赫兹短标记。
  String frequencyLabel(int hz) => hz >= 1000 ? '${hz ~/ 1000}k' : '$hz';

  // 恢复整套音频偏好不改变用户音量、队列、进度和静音状态。
  void reset() {
    final original = settings;
    engine.settings = AudioSettings()..curves.addAll(original.curves);
    engine.update(transition: true);
  }

  // 保存时复制频段值，重名先确认，恢复默认不清除已保存的个人曲线。
  Future<void> savePreset() async {
    var name = '';
    final key = GlobalKey<FormState>();
    final label = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('保存均衡器方案'),
        content: Form(
          key: key,
          child: TextFormField(
            autofocus: true,
            maxLength: 24,
            decoration: const InputDecoration(labelText: '方案名称'),
            onChanged: (value) => name = value.trim(),
            validator: (_) =>
                name.isEmpty || presets.containsKey(name) || name == '自定义'
                ? '请填写未被内置方案使用的名称'
                : null,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (key.currentState!.validate()) Navigator.pop(context, name);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted || label == null) return;
    if (settings.curves.containsKey(label) && !await confirmCurve('覆盖', label))
      return;
    if (!mounted) return;
    try {
      settings.saveCurve(label);
      await engine.update();
    } on FormatException catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  // 用户方案可以移除或覆盖，确认弹窗始终指明被修改的名称。
  Future<bool> confirmCurve(String action, String name) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('确认$action“$name”？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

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
            for (final preset in settings.allCurves.entries)
              ChoiceChip(
                label: Text(preset.key),
                selected: settings.equalizer && settings.preset == preset.key,
                onSelected: (_) {
                  settings.bands = List.of(preset.value);
                  settings.equalizer = true;
                  engine.update();
                },
              ),
            ActionChip(
              avatar: const Icon(Icons.add, size: 17),
              label: const Text('另存方案'),
              onPressed: savePreset,
            ),
            if (settings.curves.isNotEmpty)
              PopupMenuButton<String>(
                tooltip: '移除自定义方案',
                icon: const Icon(Icons.delete_outline),
                itemBuilder: (_) => [
                  for (final name in settings.curves.keys)
                    PopupMenuItem(value: name, child: Text(name)),
                ],
                onSelected: (name) async {
                  if (await confirmCurve('移除', name) && mounted) {
                    settings.curves.remove(name);
                    engine.update();
                  }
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

  // 滑块拖动时仅更新预览，释放时只提交一次滤镜重建，避免连续重置音频链。
  Widget slider(
    String name,
    double value,
    double minimum,
    double maximum,
    int divisions,
    String Function(double) label,
    ValueChanged<double> save,
    double initial,
  ) {
    return _PreviewSlider(name, value, minimum, maximum, divisions, label, (
      next,
    ) {
      save(next);
      engine.update();
    }, initial);
  }

  // 增益只选择一种来源，切换到ReplayGain后停用估算，不对已带标签的曲目重复放大。
  Widget tone(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 18),
      children: [
        slider(
          '播放速度',
          settings.rate,
          .5,
          2,
          30,
          (value) => '${value.toStringAsFixed(2)}×',
          (value) => settings.rate = (value * 20).round() / 20,
          1,
        ),
        slider(
          '独立音调',
          settings.semitones.toDouble(),
          -12,
          12,
          24,
          (value) => '${gainLabel(value.round())}半音',
          (value) => settings.semitones = value.round(),
          0,
        ),
        Text(
          '速度与音调独立调节，点击右侧数值复位。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const Divider(height: 30),
        Text('音量标准化', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final mode in ReplayMode.values)
              ChoiceChip(
                label: Text(
                  mode == ReplayMode.off ? '关闭' : 'ReplayGain · ${mode.label}',
                ),
                selected: settings.replay == mode && !settings.normalize,
                onSelected: (_) {
                  settings
                    ..normalize = false
                    ..replay = mode;
                  engine.update();
                },
              ),
            ChoiceChip(
              label: const Text('本地采样'),
              selected: settings.normalize,
              onSelected: (_) {
                settings
                  ..normalize = true
                  ..replay = ReplayMode.off;
                engine.update();
              },
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (engine.analyzing) const LinearProgressIndicator(),
        Text(
          settings.normalize
              ? '静音估算并缓存曲目响度，保留原文件。${engine.status}'
              : switch (settings.replay) {
                  ReplayMode.off => '保留录音的原始音量差异。',
                  ReplayMode.track => '按单曲标签调整响度，适合混合歌单。',
                  ReplayMode.album => '按专辑标签调整响度，保留专辑内各首歌的音量关系。',
                },
        ),
        if (settings.replay != ReplayMode.off)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              engine.replayInfo.isEmpty ? '正在读取增益标签…' : engine.replayInfo,
              style: TextStyle(color: Theme.of(context).colorScheme.primary),
            ),
          ),
      ],
    );
  }

  // 每种衔接方式单独说明使用场景。只有交叉淡化需要第二台播放器。
  Widget transitions(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 14),
      children: [
        for (final mode in TransitionMode.values)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 3,
            ),
            selected: settings.mode == mode,
            selectedTileColor: Theme.of(
              context,
            ).colorScheme.primaryContainer.withValues(alpha: .38),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            leading: Icon(
              settings.mode == mode
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off,
            ),
            title: Text(mode.label),
            subtitle: Text(switch (mode) {
              TransitionMode.normal => '播完后打开下一首。',
              TransitionMode.fade => '播放、暂停和切歌时平滑调整音量，两首歌不重叠。',
              TransitionMode.gapless => '提前加载下一首，随机播放换轮也能预载。音频格式变化时可能短暂停顿。',
              TransitionMode.crossfade => '自然切歌时两首歌重叠播放。短曲会缩短重叠，单曲循环和片段练习不重叠。',
            }),
            onTap: () {
              settings.mode = mode;
              engine.update(transition: true);
            },
          ),
        const SizedBox(height: 12),
        if (settings.mode == TransitionMode.fade)
          slider(
            '渐变时长',
            settings.fadeMs.toDouble(),
            200,
            2000,
            18,
            (value) => '${value.round()}ms',
            (value) => settings.fadeMs = value.round(),
            600,
          ),
        if (settings.mode == TransitionMode.crossfade)
          slider(
            '重叠时长',
            settings.crossfadeMs.toDouble(),
            500,
            10000,
            19,
            (value) => '${(value / 1000).toStringAsFixed(1)}秒',
            (value) => settings.crossfadeMs = value.round(),
            3000,
          ),
      ],
    );
  }

  // 从真实枚举结果选择设备，显示当前音频后端的输出格式。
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
        const SizedBox(height: 14),
        Row(
          children: [
            const Icon(Icons.speaker_outlined, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                engine.outputInfo.isEmpty ? '播放后显示实际输出参数' : engine.outputInfo,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
            IconButton(
              tooltip: '刷新实际输出',
              onPressed: engine.refreshOutput,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('指定设备断开时暂停'),
          subtitle: Text(
            settings.pauseOnDisconnect ? '先暂停，再切回系统默认设备' : '切回系统默认设备继续播放',
          ),
          value: settings.pauseOnDisconnect,
          onChanged: (enabled) {
            settings.pauseOnDisconnect = enabled;
            engine.update();
          },
        ),
        const Divider(height: 20),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('单声道'),
          subtitle: const Text('将左右声道混合，适合单耳收听'),
          value: settings.mono,
          onChanged: (enabled) {
            settings.mono = enabled;
            engine.update();
          },
        ),
        slider(
          '左右平衡',
          settings.balance.toDouble(),
          -100,
          100,
          100,
          (value) => value == 0
              ? '居中'
              : '${value < 0 ? '左' : '右'} ${value.abs().round()}%',
          (value) => settings.balance = value.round(),
          0,
        ),
        Text(
          engine.balanceInfo.isEmpty
              ? '仅调整DIYListen的Windows共享音频会话。点击数值恢复居中。'
              : engine.balanceInfo,
          style: Theme.of(context).textTheme.bodySmall,
        ),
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
          length: 4,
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
                    Tab(text: '音调与响度'),
                    Tab(text: '播放衔接'),
                    Tab(text: '输出设备'),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      equalizer(context),
                      tone(context),
                      transitions(context),
                      output(context),
                    ],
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
