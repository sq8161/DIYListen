// 文件名：settings_panel.dart。功能：集中配置外观、播放、快捷键和数据库快照。用途：让曲库与播放页通过同一入口管理当前项目。
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'database_backup.dart';
import 'audio_panel.dart';
import 'desktop_settings.dart';
import 'playback.dart';
import 'release_center.dart';
import 'transfer_panel.dart';

class SettingsPanel extends StatefulWidget {
  final DesktopController desktop;
  final Future<void> Function([String?]) reload;
  // 恢复成功后由应用入口重建播放器，避免设置弹窗直接管理设备。
  const SettingsPanel(this.desktop, this.reload, {super.key});
  // 每次打开时重新读取可用备份列表，不沿用其他项目的文件。
  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  // 全部标签页共享当前项目和应用状态。
  DesktopController get desktop => widget.desktop;
  // 播放选项和快捷键共用播放器，避免重复配置。
  DesktopSettings get settings => desktop.settings;
  late final backups = DatabaseBackups(
    desktop.model.root,
    desktop.model.store!.db,
  );
  int section = 0;
  bool busy = false;
  String message = '';
  List<File> files = [];

  // 列表只读取快照文件名，切换主题不会触发重复磁盘访问。
  @override
  void initState() {
    super.initState();
    refreshFiles();
  }

  // 目录不可用时保留其他设置功能，并在备份页面解释原因。
  void refreshFiles() {
    try {
      files = backups.list();
    } catch (error) {
      message = '无法读取备份目录：$error';
    }
  }

  // 使用明确的文件名二次确认，说明修改范围和自动回退副本。
  Future<void> confirm(File file) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复此数据库备份？'),
        content: Text(
          '${path.basename(file.path)}\n\n播放将暂停。当前项目的评分、绑定、歌单、收藏、智能库、统计和设置将被替换。旧版快照不含歌单、收藏和分时记录。程序会先自动备份当前数据库，再重新载入曲库。音乐、歌词和封面文件保持原样。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('备份当前数据并恢复'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) await snapshot(file);
  }

  // 先让扫描线程完成当前提交，再刷新内存里的播放进度和歌词偏好，防止快照遗漏最近的编辑。
  Future<void> snapshot([File? restore]) async {
    final model = desktop.model;
    if (busy || model.writing) return;
    setState(() {
      busy = true;
      message = '正在准备数据库…';
    });
    model.writing = true;
    model.monitor.suspended = true;
    bool replaced = false;
    final playing = model.player.state.playing;
    try {
      while (model.monitor.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (restore != null) await model.player.pause();
      await desktop.capture();
      desktop.lyrics.finish();
      model.flush();
      if (model.dirty) throw StateError('播放记录尚未保存');
      if (restore == null) {
        final file = backups.create();
        message = '备份成功，已保存${path.basename(file.path)}';
      } else {
        backups.restore(restore);
        replaced = true;
        model.restoring = true;
        await widget.reload();
      }
    } catch (error) {
      message = '操作失败：$error';
      if (!replaced && playing && restore != null) await model.player.play();
    } finally {
      if (!replaced) {
        model.resumeAfterWrite();
        if (mounted)
          setState(() {
            busy = false;
            refreshFiles();
          });
      }
    }
  }

  // 同一套配色对分别适配亮暗背景，颜色名称和勾选图标同时标明选择。
  Widget appearance(BuildContext context) {
    final model = desktop.model;
    return ListView(
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('深色模式'),
          value: model.dark,
          onChanged: (_) => model.toggleTheme(),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('跟随歌曲封面取色'),
          subtitle: const Text('缺少封面或封面为灰度图时，使用下方主题色。'),
          value: settings.followArtwork,
          onChanged: (enabled) {
            settings.followArtwork = enabled;
            desktop.save();
          },
        ),
        for (final stage in [true, false])
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(stage ? '播放页样式' : '音乐频谱'),
            subtitle: stage ? null : const Text('按原曲频率分析，关闭后停止采样。'),
            trailing: DropdownButton<int>(
              value: stage ? settings.stage : settings.meter,
              items: [
                for (final (i, label)
                    in (stage ? stageNames : meterNames).indexed)
                  DropdownMenuItem(value: i, child: Text(label)),
              ],
              onChanged: (value) {
                if (value == null) return;
                if (stage) {
                  settings.stage = value;
                } else {
                  settings.meter = value;
                }
                desktop.save();
              },
            ),
          ),
        const Text('主题色'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            for (final (index, accent) in accents.indexed)
              ChoiceChip(
                label: Text(accent.$1),
                avatar: CircleAvatar(
                  backgroundColor: model.dark ? accent.$2 : accent.$3,
                ),
                selected: settings.accent == index,
                onSelected: (_) {
                  settings.accent = index;
                  settings.followArtwork = false;
                  desktop.save();
                },
              ),
          ],
        ),
        const SizedBox(height: 18),
        const Divider(),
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
      ],
    );
  }

  // 桌面集成可独立关闭，媒体会话不可用时提示用户保留前台按键。
  Widget integration() => ListView(
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('关闭到系统托盘'),
        subtitle: const Text('点击关闭按钮后继续播放。单击托盘图标恢复窗口，右键可控制播放或退出。'),
        value: settings.closeToTray,
        onChanged: desktop.setTray,
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Windows媒体控制'),
        subtitle: Text(
          desktop.mediaAvailable
              ? '在系统媒体面板显示歌名、歌手和专辑，允许使用多媒体键。'
              : '系统媒体会话不可用，可尝试窗口前台的多媒体键。',
        ),
        value: settings.mediaControls,
        onChanged: (enabled) {
          settings.mediaControls = enabled;
          desktop.save();
        },
      ),
      const Divider(),
      const ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.fullscreen),
        title: Text('全屏播放'),
        subtitle: Text('按F11切换全屏，按Esc退出。'),
      ),
      const ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.picture_in_picture_alt_rounded),
        title: Text('置顶迷你播放器'),
        subtitle: Text('点击播放页的迷你窗口图标，拖动标题栏移动，按Esc还原。'),
      ),
    ],
  );

  // 直接复用播放栏状态与歌词编辑器，关闭弹窗后无需再同步副本。
  Widget playback(BuildContext context) {
    final model = desktop.model;
    return ListView(
      children: [
        const SizedBox(height: 12),
        const Text('播放模式'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final mode in PlayMode.values)
              ChoiceChip(
                label: Text(mode.label),
                selected: mode == model.queue.mode,
                onSelected: (_) => model.changeMode(mode),
              ),
          ],
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            IconButton(
              onPressed: model.toggleMute,
              tooltip: '静音',
              icon: Icon(
                model.muted
                    ? Icons.volume_off_outlined
                    : Icons.volume_up_outlined,
              ),
            ),
            Expanded(
              child: Slider(
                value: model.volume,
                max: 100,
                onChanged: model.setVolume,
              ),
            ),
            Text(model.muted ? '已静音' : '${model.volume.round()}%'),
          ],
        ),
        const Divider(height: 24),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.graphic_eq_rounded),
          title: const Text('音频增强'),
          subtitle: const Text('均衡器、倍速、音量标准化、切歌方式与输出设备'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showAudioPanel(context, model.audio),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.lyrics_outlined),
          title: const Text('歌词与桌面歌词'),
          subtitle: const Text('字体、逐字高亮、时间校准与悬浮窗'),
          trailing: const Icon(Icons.chevron_right),
          onTap: desktop.lyrics.openSettings,
        ),
      ],
    );
  }

  // 两套组合键均需要主动开启，被占用的按键单独标记，用户可随时切换。
  Widget keys(BuildContext context) {
    final group = settings.group;
    return ListView(
      children: [
        const SizedBox(height: 12),
        const Text('全局快捷键'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          children: [
            for (final (index, label) in keyGroups.indexed)
              ChoiceChip(
                label: Text(label),
                selected: index == group,
                onSelected: (_) {
                  settings.group = index;
                  desktop.save(keysChanged: true);
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          group == 0
              ? '当前已关闭。选择一组修饰键后，窗口最小化时也能控制播放。'
              : '窗口最小化时也可使用。若按键冲突，可切换分组或重新选择以重试。',
        ),
        const Divider(height: 24),
        for (final (index, entry) in shortcuts.indexed)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(entry.$2),
            trailing: Text(
              '${desktop.conflicts.contains(index) ? '注册失败　' : ''}${group == 0 ? '' : keyGroups[group] + '+'}${entry.$1}',
              style: TextStyle(
                color: desktop.conflicts.contains(index)
                    ? Theme.of(context).colorScheme.error
                    : null,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }

  // 不提供批量清理功能，历史快照和恢复前自动保存的文件均由用户控制。
  Widget database(BuildContext context) => ListView(
    children: [
      const SizedBox(height: 12),
      const Text(
        '当前曲库',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
      ),
      SelectableText(desktop.model.root),
      const SizedBox(height: 10),
      Wrap(
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => chooseProject(desktop.model, widget.reload),
            icon: const Icon(Icons.folder_open),
            label: const Text('打开曲库'),
          ),
          FilledButton.tonalIcon(
            onPressed: desktop.model.tracksById.isEmpty
                ? null
                : () => showExport(
                    context,
                    desktop.model,
                    desktop.model.tracksById.values.toList(),
                  ),
            icon: const Icon(Icons.drive_file_move_outline),
            label: const Text('导出整个曲库'),
          ),
        ],
      ),
      const Divider(height: 28),
      Row(
        children: [
          const Expanded(
            child: Text(
              '项目数据库',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
          FilledButton.icon(
            onPressed: busy ? null : () => snapshot(),
            icon: const Icon(Icons.backup_outlined),
            label: const Text('立即备份'),
          ),
        ],
      ),
      const SizedBox(height: 12),
      const Text(
        '包含媒体索引、歌曲属性、绑定、评分、歌单、收藏、播放记录和设置。音乐、歌词、封面文件需单独保存。已有曲库每日首次启动时自动备份，累计7份后停止自动新增，手动备份仍可使用。',
      ),
      const SizedBox(height: 8),
      const SelectableText('项目目录下的.diylisten-backups/database'),
      if (message.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            message,
            style: TextStyle(color: Theme.of(context).colorScheme.primary),
          ),
        ),
      if (busy) const LinearProgressIndicator(),
      const Divider(height: 28),
      if (files.isEmpty) const Text('还没有数据库备份'),
      for (final file in files)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.storage_outlined),
          title: Text(
            path.basename(file.path),
            style: const TextStyle(fontSize: 13),
          ),
          trailing: OutlinedButton(
            onPressed: busy ? null : () => confirm(file),
            child: const Text('恢复'),
          ),
        ),
    ],
  );

  // 弹窗宽度受主窗口限制，每页可以独立滚动。恢复过程中禁止退出和切换操作。
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([desktop, desktop.model]),
    builder: (context, child) {
      final colors = Theme.of(context).colorScheme;
      final pages = [
        ('外观', Icons.palette_outlined, appearance(context)),
        ('播放与歌词', Icons.graphic_eq, playback(context)),
        ('桌面集成', Icons.desktop_windows_outlined, integration()),
        ('快捷键', Icons.keyboard_outlined, keys(context)),
        ('备份与恢复', Icons.storage_rounded, database(context)),
        ('关于与更新', Icons.info_outline, const ReleaseCenter()),
      ];
      return PopScope(
        canPop: !busy,
        child: Dialog(
          insetPadding: const EdgeInsets.all(18),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 820,
            height: 568,
            child: Row(
              children: [
                Container(
                  width: 166,
                  color: colors.surfaceContainerHigh,
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(12, 12, 0, 24),
                        child: Text(
                          '设置中心',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 21,
                          ),
                        ),
                      ),
                      for (final (index, page) in pages.indexed)
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          leading: Icon(page.$2, size: 19),
                          minLeadingWidth: 18,
                          horizontalTitleGap: 10,
                          title: Text(page.$1),
                          selected: section == index,
                          selectedTileColor: colors.primaryContainer,
                          onTap: busy
                              ? null
                              : () => setState(() => section = index),
                        ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(12, 26, 0, 0),
                        child: Text(
                          'DIYListen v$appVersion',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 20, 20),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                pages[section].$1,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 19,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: '关闭设置',
                              onPressed: busy
                                  ? null
                                  : () => Navigator.pop(context),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                        const Divider(),
                        Expanded(
                          child: AbsorbPointer(
                            absorbing: busy,
                            child: KeyedSubtree(
                              key: ValueKey(section),
                              child: pages[section].$3,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
