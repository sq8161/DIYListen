// 文件名：main.dart。功能：按系统选择手机或桌面曲库。用途：在不同宿主初始化对应的界面和播放服务。
import 'dart:io';
import 'mobile.dart';
import 'package:flutter/foundation.dart' show compute, LicenseRegistry;
import 'library_table.dart';
import 'brand.dart';
import 'spectrum.dart';
import 'player_views.dart';
import 'transfer_panel.dart';
import 'artwork_color.dart';
import 'appearance.dart';
import 'dart:ui' show AppExitResponse;
import 'playback_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'desktop_settings.dart';
import 'settings_panel.dart';
import 'track_editor.dart' show technical;

import 'package:material_ui/material_ui.dart';
import 'playback_backend.dart';
import 'project_storage.dart';

import 'catalog.dart';
import 'collections.dart';
import 'collection_panel.dart';
import 'library_model.dart';
import 'lyric_controller.dart';
import 'lyric_panel.dart';
import 'smart_editor.dart';
import 'smart_library.dart';

// 在创建播放器之前初始化原生媒体后端，并定位独立音乐项目。
void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    LicenseRegistry.addLicense(MobileApp.legal);
    runApp(const MobileApp());
    return;
  }
  const PlaybackBackend().initialize();
  runApp(ListenApp(root: findRoot(args)));
}

class ListenApp extends StatefulWidget {
  final String root;
  // 用项目根目录启动，支持开发环境与解压后的便携目录。
  const ListenApp({super.key, required this.root});
  // 窗口持有唯一播放器，切换页面不打断音乐。
  @override
  State<ListenApp> createState() => _ListenAppState();
}

class _ListenAppState extends State<ListenApp> {
  final navigatorKey = GlobalKey<NavigatorState>();
  bool editingLyrics = false;
  late final DesktopController desktop;
  late final LibraryModel model;
  late final LyricController lyricController;
  late final AppLifecycleListener lifecycle;
  bool expanded = false;
  final spectrum = SpectrumCache();
  Color? artworkSeed;
  Object? artworkKey;
  int colorRequest = 0;
  Size normalSize = const Size(1280, 720);

  // 以封面文件版本或内嵌图摘要去重。旧请求晚于新歌返回时不能覆盖新主题。
  void updateArtwork() {
    final song = model.current;
    final catalog = model.catalog;
    final match =
        desktop.settings.followArtwork && song != null && catalog != null
        ? song.cover(catalog.covers)
        : null;
    final file = match?.file;
    final embedded = match?.reason == '内嵌封面';
    final key = file != null
        ? (file, model.coverVersions[file])
        : embedded
        ? song!.digest
        : null;
    if (key == artworkKey) return;
    artworkKey = key;
    artworkSeed = null;
    final ticket = ++colorRequest;
    if (key == null) return;
    extractColor(
      file == null
          ? artworkBytes(song!)
          : File(resourcePath(model.root, file)).readAsBytes(),
    ).then((color) {
      if (mounted && ticket == colorRequest)
        setState(() => artworkSeed = color);
    });
  }

  double dragOrigin = 0, initialWidth = 0;
  // 主题由项目配置决定，切换视图时沿用同一配色。
  bool get dark => model.dark;
  final artwork = <String, Future<Uint8List?>>{};
  final search = TextEditingController();
  // 注册状态通知并异步打开项目。
  @override
  void initState() {
    super.initState();
    model = LibraryModel(widget.root);
    lyricController = LyricController(model, openSettings: showLyricsSettings);
    desktop = DesktopController(model, lyricController)..addListener(redraw);
    lifecycle = AppLifecycleListener(onExitRequested: saveBeforeExit);
    model.addListener(redraw);
    model.initialize();
  }

  // 右键与应用内入口共用根导航器，迷你模式先恢复窗口，重复右键只唤回当前面板。
  Future<void> showLyricsSettings() async {
    if (editingLyrics || !mounted) return;
    editingLyrics = true;
    try {
      if (desktop.mode == WindowMode.mini)
        await desktop.setMode(WindowMode.normal);
      final overlay = navigatorKey.currentState?.overlay;
      if (!mounted || overlay == null) return;
      await showDialog<void>(
        context: overlay.context,
        builder: (_) => LyricPanel(lyricController),
      );
    } finally {
      editingLyrics = false;
    }
  }

  // Windows关闭窗口时先提交最后一次采样，避免依赖进程退出时的组件销毁顺序。
  Future<AppExitResponse> saveBeforeExit() async {
    if (model.writing) return AppExitResponse.cancel;
    await desktop.capture();
    lyricController.finish();
    model.flush();
    return AppExitResponse.exit;
  }

  // 模型完成一次操作时只提交一次界面更新。
  void redraw() {
    if (!mounted) return;
    updateArtwork();
    setState(noChange);
  }

  // 现有状态在回调前更新，通知Flutter重新构建。
  void noChange() {}
  // 释放窗口、文件监听和媒体设备。
  @override
  void dispose() {
    lifecycle.dispose();
    model.removeListener(redraw);
    spectrum.dispose();
    desktop.dispose();
    lyricController.dispose();
    model.dispose();
    search.dispose();

    super.dispose();
  }

  // 以统一配色组织三栏界面、播放页和底部传输控制。
  @override
  Widget build(BuildContext context) {
    final accent = accents[desktop.settings.accent];
    final palette = listenPalette(
      dark: dark,
      preset: accent,
      custom: desktop.settings.look.customColor,
      artwork: artworkSeed,
    );
    return MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      title: 'DIYListen',
      theme: ThemeData(
        colorScheme: palette,
        fontFamily: 'Microsoft YaHei UI',
        useMaterial3: true,
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: palette.surfaceContainerLow,
          enabledBorder: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      home: Builder(builder: workspace),
    );
  }

  // 首次扫描完成后立即显示曲库。启动失败保留错误和恢复入口，避免进度条无限等待。
  Widget startup(BuildContext context) {
    final failed = model.notice.isNotEmpty;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 450),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                listenMark(90),
                const SizedBox(height: 18),
                const Text(
                  'DIYListen',
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 28),
                if (!failed) ...[
                  const SizedBox(width: 190, child: LinearProgressIndicator()),
                  const SizedBox(height: 16),
                  const Text('正在核对本地曲库…'),
                ] else ...[
                  SelectableText(model.notice, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  const Text(
                    '请检查三个资源目录及数据库。可从项目下的.diylisten-backups/database取用备份。',
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    children: [
                      OutlinedButton(
                        onPressed: () => chooseProject(model, reloadProject),
                        child: const Text('打开其他曲库'),
                      ),
                      FilledButton(
                        onPressed: () {
                          model.refresh();
                          redraw();
                        },
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // 在窄窗口保留曲库与播放器，通过底部按钮访问放大歌词。
  Widget workspace(BuildContext context) {
    if (model.catalog == null) return startup(context);
    final size = MediaQuery.sizeOf(context);
    final mini = desktop.mode == WindowMode.mini || size.height < 190;
    if (!mini) normalSize = size;
    final full = desktop.mode == WindowMode.fullscreen;
    return CallbackShortcuts(
      bindings: {
        if (!mini && model.current != null)
          const SingleActivator(LogicalKeyboardKey.f11): toggleFullscreen,
        if (full || mini || expanded)
          const SingleActivator(LogicalKeyboardKey.escape): leaveMode,
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 迷你窗口不销毁曲库、搜索和滚动状态，隐藏的三栏仍按入场前尺寸布局。
            Offstage(
              offstage: mini,
              child: TickerMode(
                enabled: !mini,
                child: OverflowBox(
                  minWidth: normalSize.width,
                  maxWidth: normalSize.width,
                  minHeight: normalSize.height,
                  maxHeight: normalSize.height,
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(size: normalSize),
                    child: Builder(builder: browser),
                  ),
                ),
              ),
            ),
            if (mini) miniPlayer(context),
          ],
        ),
      ),
    );
  }

  // 复用主窗口的音频、歌词和频谱缓存，隐藏主界面时仍可独立调节进度。
  Widget miniPlayer(BuildContext context) {
    final song = model.current;
    return MiniPlayer(
      desktop,
      song == null ? listenMark(46) : cover(song, 46),
      spectrum,
      leaveMode,
      key: ValueKey(model.request),
    );
  }

  // 播放页可以直接切换布局和频谱，不需要离开当前歌曲。
  Widget viewOptions(bool stage) {
    final settings = desktop.settings;
    final names = stage ? stageNames : meterNames;
    final current = stage ? settings.stage : settings.meter;
    return PopupMenuButton<int>(
      tooltip: '${stage ? "播放页样式" : "音乐频谱"} · ${names[current]}',
      icon: Icon(
        stage ? Icons.dashboard_outlined : Icons.graphic_eq_rounded,
        size: 20,
      ),
      itemBuilder: (_) => [
        for (final (index, label) in names.indexed)
          CheckedPopupMenuItem(
            value: index,
            checked: index == current,
            child: Text(label),
          ),
      ],
      onSelected: (value) {
        if (stage) {
          settings.stage = value;
        } else {
          settings.meter = value;
        }
        desktop.save();
      },
    );
  }

  // 全屏只改变宿主样式，共用原播放页和歌词进度。
  void toggleFullscreen() {
    if (desktop.mode == WindowMode.fullscreen) {
      leaveMode();
      return;
    }
    if (!expanded) toggleStage();
    desktop.setMode(WindowMode.fullscreen);
  }

  // Esc优先退出临时窗口模式，再返回曲库。
  void leaveMode() {
    if (desktop.mode != WindowMode.normal) {
      desktop.setMode(WindowMode.normal);
    } else if (expanded) {
      toggleStage();
    }
  }

  // 复用三栏和播放页的迷你窗口入口，避免更换播放实例。
  Widget miniButton() => IconButton(
    tooltip: '迷你播放器',
    onPressed: () => desktop.setMode(WindowMode.mini),
    icon: const Icon(Icons.picture_in_picture_alt_rounded, size: 20),
  );

  // 常规窗口显示自适应三栏布局，全屏阶段仅绘制播放页。
  Widget browser(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final song = model.current;
    final panes = desktop.settings.widths(width, song != null);
    final showingStage = expanded && song != null;
    final canvas = Theme.of(context).colorScheme.surface;
    final panel = Color.alphaBlend(
      Theme.of(
        context,
      ).colorScheme.primary.withValues(alpha: dark ? 0.055 : 0.045),
      canvas,
    );
    final look = desktop.settings.look;
    final veil = look.panel(panel);
    return Stack(
      fit: StackFit.expand,
      children: [
        ListenBackdrop(
          look,
          stage: showingStage,
          picture: desktop.wallpaper,
          artwork: look.mode == BackgroundMode.artwork
              ? wallpaperCover()
              : null,
        ),
        Scaffold(
          backgroundColor: Colors.transparent,
          drawer: width < 740 ? Drawer(child: navigation(context)) : null,
          body: Column(
            children: [
              if (model.notice.isNotEmpty)
                Material(
                  color: panel,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          model.notice,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        onPressed: model.refresh,
                        icon: const Icon(Icons.refresh),
                      ),
                      IconButton(
                        onPressed: clearNotice,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Offstage(
                      offstage: showingStage,
                      child: TickerMode(
                        enabled: !showingStage,
                        child: Row(
                          children: [
                            if (panes.left > 0) ...[
                              Container(
                                width: panes.left,
                                color: veil,
                                child: navigation(context),
                              ),
                              divider(
                                context,
                                true,
                                panes.left,
                                width -
                                    panes.right -
                                    (panes.right > 0 ? 406 : 398),
                              ),
                            ],
                            Expanded(child: LibraryTable(model, search, cover)),
                            if (panes.right > 0 && song != null) ...[
                              divider(
                                context,
                                false,
                                panes.right,
                                width - panes.left - 406,
                              ),
                              Container(
                                width: panes.right,
                                color: veil,
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  children: [
                                    Row(
                                      children: [
                                        const Expanded(
                                          child: Text(
                                            '正在播放',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        viewOptions(false),
                                        miniButton(),
                                        IconButton(
                                          tooltip: '打开放大播放页',
                                          onPressed: toggleStage,
                                          icon: const Icon(
                                            Icons.open_in_full,
                                            size: 18,
                                          ),
                                        ),
                                      ],
                                    ),
                                    Flexible(
                                      flex: 5,
                                      child: Center(
                                        child: GestureDetector(
                                          onTap: toggleStage,
                                          child: cover(song, 310),
                                        ),
                                      ),
                                    ),
                                    titleBlock(song),
                                    MusicSpectrum(
                                      model,
                                      spectrum,
                                      desktop.settings.meter,
                                      height: 32,
                                    ),
                                    Expanded(
                                      flex: 4,
                                      child: SyncedLyrics(
                                        lyricController,
                                        key: ValueKey(showingStage),
                                        expanded: false,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (showingStage) stage(context, song),
                  ],
                ),
              ),
              if (song != null)
                ColoredBox(
                  color: veil,
                  child: PlaybackBar(
                    key: ValueKey(model.request),
                    model: model,
                    toggleStage: toggleStage,
                    lyricController: lyricController,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // 把当前外部或内嵌封面铺满背景，使用与封面组件相同的缩略图缓存和文件版本。
  Widget? wallpaperCover() {
    final song = model.current;
    if (song == null || model.catalog == null) return null;
    final match = song.cover(model.catalog!.covers);
    if (match.file == null && match.reason != '内嵌封面') return null;
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox.square(dimension: 800, child: cover(song, 800)),
    );
  }

  // 主窗口和播放页使用相同的设置弹窗，防止跨页维护两套快捷键注册。
  void showSettings(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => SettingsPanel(desktop, reloadProject, wallpaperCover),
    );
  }

  // 先卸载旧根组件并释放播放器和通道，再用恢复后的数据库启动，避免交错注销新回调。
  Future<void> reloadProject([String? selectedRoot]) async {
    final root = selectedRoot ?? widget.root;
    if (selectedRoot != null) {
      await desktop.capture();
      lyricController.finish();
      model.flush();
      if (model.dirty) throw StateError('原曲库播放记录尚未保存');
    }
    await desktop.setMode(WindowMode.normal);
    if (DesktopHost.available)
      await LyricController.channel
          .invokeMethod<void>('hide')
          .catchError((_) {});
    runApp(const SizedBox.shrink());
    await Future<void>.delayed(Duration.zero);
    await WidgetsBinding.instance.endOfFrame;
    runApp(ListenApp(root: root));
  }

  // 分隔线保留足够的鼠标命中宽度，两个方向采用相反增量，限制列表可用宽度。
  Widget divider(
    BuildContext context,
    bool left,
    double current,
    double available,
  ) {
    final settings = desktop.settings;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 以按下时的物理位置为基准。即使一帧到达多个事件也不会漏算增量。
        dragStartBehavior: DragStartBehavior.down,
        onHorizontalDragStart: (details) {
          dragOrigin = details.globalPosition.dx;
          initialWidth = current;
        },
        onHorizontalDragUpdate: (details) {
          final change = details.globalPosition.dx - dragOrigin;
          if (left) {
            settings.left = (initialWidth + change)
                .clamp(184.0, available.clamp(184.0, 350.0))
                .toDouble();
          } else {
            settings.right = (initialWidth - change)
                .clamp(260.0, available.clamp(260.0, 480.0))
                .toDouble();
          }
          redraw();
        },
        onHorizontalDragEnd: (_) => desktop.save(),
        onHorizontalDragCancel: () => desktop.save(),
        onDoubleTap: () {
          if (left) {
            settings.left = null;
          } else {
            settings.right = null;
          }
          desktop.save();
        },
        child: SizedBox(
          width: 8,
          child: Center(
            child: Container(
              width: 3,
              height: 38,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // 播放页沿用浏览页的图片缓存和歌词控制器，切换视图无需重新打开音频。
  Widget stage(BuildContext context, Track song) {
    final colors = Theme.of(context).colorScheme;
    final look = desktop.settings.look;
    final style = desktop.settings.stage;
    final meter = desktop.settings.meter;
    final compact = MediaQuery.sizeOf(context).width < 640;
    final details = [
      for (final label in ['格式', '位深', '采样率', '码率']) technical(song, label),
    ].where((item) => item != '—');
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): leaveMode},
      child: Focus(
        autofocus: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
          child: Column(
            children: [
              Row(
                children: [
                  if (compact)
                    IconButton(
                      onPressed: toggleStage,
                      tooltip: '返回媒体库',
                      icon: const Icon(Icons.arrow_back_rounded),
                    )
                  else
                    TextButton.icon(
                      onPressed: toggleStage,
                      icon: const Icon(Icons.arrow_back_rounded),
                      label: const Text('返回媒体库'),
                    ),
                  const Spacer(),
                  if (!compact)
                    Text(
                      stageNames[style],
                      style: TextStyle(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2,
                      ),
                    ),
                  const Spacer(),
                  viewOptions(true),
                  viewOptions(false),
                  miniButton(),
                  IconButton(
                    tooltip: desktop.mode == WindowMode.fullscreen
                        ? '退出全屏（Esc）'
                        : '全屏（F11）',
                    onPressed: toggleFullscreen,
                    icon: Icon(
                      desktop.mode == WindowMode.fullscreen
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen,
                    ),
                  ),
                  IconButton(
                    tooltip: '设置',
                    onPressed: () => showSettings(context),
                    icon: const Icon(Icons.settings_outlined),
                  ),
                ],
              ),
              if (style == 2 || compact)
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: look.focusWidth.toDouble(),
                      ),
                      child: Column(
                        children: [
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              GestureDetector(
                                onTap: toggleStage,
                                child: cover(song, 48),
                              ),
                              const SizedBox(width: 14),
                              Flexible(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      song.title,
                                      style: const TextStyle(
                                        fontSize: 21,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      song.artist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          Expanded(
                            child: SyncedLyrics(
                              lyricController,
                              expanded: true,
                            ),
                          ),
                          MusicSpectrum(model, spectrum, meter, height: 48),
                        ],
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: Row(
                    textDirection: look.coverRight
                        ? TextDirection.rtl
                        : TextDirection.ltr,
                    children: [
                      Expanded(
                        flex: look.coverShare,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Padding(
                                  padding: const EdgeInsets.all(18),
                                  child: AspectRatio(
                                    aspectRatio: 1,
                                    child: style == 1
                                        ? GestureDetector(
                                            onTap: toggleStage,
                                            child: RecordSleeve(
                                              key: ValueKey(model.request),
                                              artwork: cover(song, 660),
                                              playback:
                                                  model.player.stream.playing,
                                              playing:
                                                  model.player.state.playing,
                                            ),
                                          )
                                        : DecoratedBox(
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              color: colors
                                                  .surfaceContainerHighest,
                                              boxShadow: [
                                                BoxShadow(
                                                  blurRadius: 38,
                                                  offset: const Offset(0, 16),
                                                  color: Colors.black
                                                      .withValues(
                                                        alpha: dark
                                                            ? 0.36
                                                            : .15,
                                                      ),
                                                ),
                                              ],
                                            ),
                                            child: GestureDetector(
                                              onTap: toggleStage,
                                              child: cover(song, 960),
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                              MusicSpectrum(model, spectrum, meter, height: 46),
                              titleBlock(song),
                              if (look.details)
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Container(
                                    margin: const EdgeInsets.only(
                                      top: 6,
                                      bottom: 8,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.primary.withValues(
                                        alpha: .09,
                                      ),
                                      borderRadius: BorderRadius.circular(22),
                                    ),
                                    child: Text(
                                      details.join('   ·   '),
                                      style: TextStyle(
                                        color: colors.primary,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 100 - look.coverShare,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: SyncedLyrics(lyricController, expanded: true),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // 显示标签与星级，重复点击同一星级即可取消。
  Widget titleBlock(Track track) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(height: 14),
      Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
      ),
      Text(
        '${track.artist} · ${track.album}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: model.collections?.favorites.containsKey(track.id) == true
                ? '取消喜欢'
                : '我喜欢',
            onPressed: () => model.toggleFavorite(track.id),
            icon: model.collections?.favorites.containsKey(track.id) == true
                ? const Icon(Icons.favorite, color: Color(0xffec5875), size: 19)
                : const Icon(Icons.favorite_border, size: 19),
          ),
          for (int star = 1; star <= 5; star++)
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: () =>
                  model.save(track, rating: track.rating == star ? 0 : star),
              icon: Icon(
                star <= track.rating ? Icons.star : Icons.star_border,
                size: 19,
              ),
            ),
        ],
      ),
    ],
  );
  // 利用图片解码器识别实际格式，不能加载的资源使用占位图。
  Widget cover(Track track, double size) {
    final match = track.cover(model.catalog!.covers);
    final file = match.file;
    // 父容器高度不足时等比缩小整张专辑图，不裁掉封面上下部分。
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size > 80 ? 14 : 6),
        child: SizedBox.square(
          dimension: size,
          child: match.reason == '内嵌封面'
              ? embeddedImage(track, size)
              : file == null
              ? const DefaultArtwork()
              : Image.file(
                  File(resourcePath(model.root, file)),
                  key: ValueKey((file, model.coverVersions[file])),
                  fit: BoxFit.cover,
                  cacheWidth: size > 80 ? 800 : 100,
                  errorBuilder: coverError,
                ),
        ),
      ),
    );
  }

  // 只有外部封面缺失才读取内嵌图，限制缓存项目数，避免大曲库常驻所有原图。
  Future<Uint8List?> artworkBytes(Track song) {
    if (artwork.length >= 24 && !artwork.containsKey(song.digest))
      artwork.remove(artwork.keys.first);
    return artwork.putIfAbsent(
      song.digest,
      () => compute(readArtwork, resourcePath(model.root, song.file)),
    );
  }

  // 卡片和动态取色共用一次异步读取，损坏的图片保留图标占位。
  Widget embeddedImage(Track song, double size) {
    final future = artworkBytes(song);
    return FutureBuilder<Uint8List?>(
      key: ValueKey(song.digest),
      future: future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return bytes == null
            ? const DefaultArtwork()
            : Image.memory(
                bytes,
                fit: BoxFit.cover,
                cacheWidth: size > 80 ? 800 : 100,
                errorBuilder: coverError,
              );
      },
    );
  }

  // 文件损坏或在监控间隙消失时仍保留播放入口。
  Widget coverError(BuildContext context, Object error, StackTrace? trace) =>
      const DefaultArtwork();
  // 新建与编辑共用一份草稿，避免对话框取消时留下空库。
  Future<void> editLibrary(
    BuildContext context, [
    SmartLibrary? library,
  ]) async {
    final rule = await showDialog<SmartLibrary>(
      context: context,
      builder: (_) => SmartEditor(
        initial: library,
        tracks: model.libraryTracks,
        contextData: model.ruleContext,
        libraries: model.custom,
      ),
    );
    if (!mounted || rule == null) return;
    try {
      model.commitRule(rule);
      search.clear();
    } catch (error) {
      model.showError(error);
    }
  }

  // 只移除用户点选并确认的规则，文件和个人属性不受影响。
  Future<void> removeLibrary(BuildContext context, SmartLibrary rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('移除智能库'),
        content: Text('移除“${rule.name}”的筛选规则？所有歌曲、封面和歌词都会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移除规则'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      if (model.selectedRule == rule.id) search.clear();
      model.removeRule(rule.id!);
    } catch (error) {
      model.showError(error);
    }
  }

  // 显示自定义库的实时匹配数量与规则菜单，使用ID保持改名后的选择。
  Widget customItem(
    BuildContext context,
    SmartLibrary rule,
    List<Track> tracks,
  ) {
    final active = model.selectedRule == rule.id;
    final contextData = model.ruleContext;
    final count = tracks
        .where((song) => rule.matches(song, contextData))
        .length;
    return Material(
      color: active ? const Color(0x2051d5aa) : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () {
                search.clear();
                model.choose('', rule: rule.id);
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
                child: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 15,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Tooltip(
                        message: rule.name,
                        child: Text(
                          rule.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    Text('$count', style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: '管理智能库',
            iconSize: 17,
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.more_horiz),
            onSelected: (action) => action == 'edit'
                ? editLibrary(context, rule)
                : removeLibrary(context, rule),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('编辑规则')),
              PopupMenuItem(value: 'remove', child: Text('移除智能库')),
            ],
          ),
        ],
      ),
    );
  }

  List<Track>? navigationSource;
  final counts = <String, int>{};
  List<String> names = [];
  // 由用户规则和实时标签生成侧栏计数，按歌手成员拆分合唱。
  Widget navigation(BuildContext context) {
    final tracks = model.libraryTracks;
    if (!identical(navigationSource, tracks)) {
      navigationSource = tracks;
      counts.clear();
      for (final song in tracks) {
        for (final name in [
          ...artistsOf(song.artist),
          if (song.album.isNotEmpty) '专辑 · ${song.album}',
        ]) {
          counts[name] = (counts[name] ?? 0) + 1;
        }
      }
      names = counts.keys.toList()..sort();
    }
    final accent = Theme.of(context).colorScheme.primary;
    return ListView(
      padding: const EdgeInsets.all(10),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 19, 8, 24),
          child: Row(
            children: [
              listenMark(29),
              const SizedBox(width: 6),
              const Text(
                'DIYListen',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
              ),
            ],
          ),
        ),
        ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          leading: const Icon(Icons.settings_outlined, size: 20),
          title: const Text('设置'),
          onTap: model.store == null ? null : () => showSettings(context),
        ),
        navItem('', tracks.length),
        ...personalNavigation(context, model, search),
        Padding(
          padding: const EdgeInsets.only(left: 12, top: 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '我的智能库',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
              IconButton(
                tooltip: '新建智能库',
                color: accent,
                onPressed: model.catalog == null
                    ? null
                    : () => editLibrary(context),
                icon: const Icon(Icons.add, size: 20),
              ),
            ],
          ),
        ),
        if (model.custom.isEmpty)
          TextButton.icon(
            onPressed: model.catalog == null
                ? null
                : () => editLibrary(context),
            icon: const Icon(Icons.tune, size: 16),
            label: const Text('按条件建库'),
          ),
        for (final rule in model.custom) customItem(context, rule, tracks),
        for (final album in [false, true])
          ExpansionTile(
            key: PageStorageKey(album),
            initiallyExpanded: !album,
            dense: true,
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            title: Text(
              album ? '专辑' : '歌手',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
            children: [
              for (final name in names)
                if (name.startsWith('专辑 · ') == album)
                  navItem(name, counts[name]!),
            ],
          ),
      ],
    );
  }

  // 允许动态选择自动生成的库。
  Widget navItem(String name, int count) => ListTile(
    dense: true,
    selected:
        model.view == CollectionView.library &&
        model.selectedRule == null &&
        model.filter == name,
    selectedTileColor: (artworkSeed ?? accents[desktop.settings.accent].$2)
        .withValues(alpha: .17),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    title: Text(
      name.isEmpty ? '全部歌曲' : name.replaceFirst('专辑 · ', ''),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: Text('$count'),
    onTap: () => select(name),
  );
  // 清空旧筛选，避免新媒体库意外显示为空。
  void select(String filter) {
    search.clear();
    model.choose(filter);
  }

  // 共享同一个模型，以便放大播放后返回原来的库。
  void toggleStage() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (desktop.mode == WindowMode.fullscreen)
      desktop.setMode(WindowMode.normal);
    expanded = !expanded;
    redraw();
  }

  // 允许用户关闭非阻塞错误提示。
  void clearNotice() {
    model.notice = '';
    redraw();
  }
}
