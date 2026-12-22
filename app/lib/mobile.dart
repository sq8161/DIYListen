// 文件名：mobile.dart。功能：管理安卓曲库导入、触控浏览和全屏播放。用途：复用桌面索引、歌词和绑定逻辑，播放时钟由系统服务持有。
import 'dart:async';
import 'dart:convert';
import 'lyric_painter.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'brand.dart';
import 'sync_mobile.dart';
import 'sync_plan.dart';
import 'catalog.dart';
import 'collections.dart';
import 'library_store.dart';
import 'lyric_settings.dart';
import 'lyric_shift.dart';
import 'release_center.dart' show appVersion;
import 'lyrics.dart';
import 'playback_store.dart';
import 'project_storage.dart';
import 'smart_library.dart';

part 'mobile_playlists.dart';

const _bridge = MethodChannel('diylisten/mobile');
const _mint = Color(0xff6aebcf);
const _ink = Color(0xff10151e);

// 按实际歌曲元数据检索，保留歌单顺序，避免查询改变后台播放队列。
List<Track> mobileSearch(List<Track> songs, String query) {
  final term = keyOf(query);
  if (term.isEmpty) return songs;
  return songs
      .where(
        (song) =>
            keyOf('${song.title} ${song.artist} ${song.album}').contains(term),
      )
      .toList();
}

// 只向同进程播放服务传递已索引的相对路径，避免大型封面字节占用消息通道。
Map<String, Object?> mobileItem(Track song, Catalog library) => {
  'id': song.id,
  'file': projectKey(song.file, 'music'),
  'title': song.title,
  'artist': song.artist,
  'album': song.album,
  'lyric': song.lyric(library.lyrics).file,
  'cover': song.cover(library.covers).file,
};

// 媒体扫描在隔离区完成，失败时不切换到未完成的副本。
Future<Catalog> indexMobile(String root) async {
  projectPath(root);
  final result = await scanIndex((root: root, targets: <String>{}));
  if (result.catalog.tracks.isEmpty) throw StateError('music目录中没有支持的歌曲');
  return result.catalog;
}

// 标准LRC与增强歌词沿用相同时间轴，缺词和损坏文件都不阻止播放。
List<LyricLine> mobileLyrics(String root, Track song, Catalog library) {
  final name = song.lyric(library.lyrics).file;
  if (name == null) return [];
  try {
    return parseLrc(File(resourcePath(root, name)).readAsStringSync());
  } catch (_) {
    return [];
  }
}

// 用稳定编号关联桌面歌单和智能库，过滤不在导出副本中的歌曲。
class PhoneLibrary {
  final String root;
  final Catalog catalog;
  final LibraryStore store;
  late final PhoneLists local;
  late final Collections collections;
  late final Map<int, Track> songs;
  late final List<SmartLibrary> rules;
  late final RuleContext context;
  final embedded = <int, Future<Uint8List?>>{};
  // 初始化过程中只读取与手机浏览相关的数据，不恢复桌面设备和窗口设置。
  PhoneLibrary(this.root, this.catalog) : store = LibraryStore(root) {
    try {
      collections = Collections(store.db);
      local = PhoneLists(store);
      songs = {for (final song in catalog.tracks) song.id: song};
      rules = store.libraries();
      context = RuleContext(
        catalog: catalog,
        stats: PlaybackStore(store.db).history(),
        favorites: collections.favorites,
      );
    } catch (_) {
      store.close();
      rethrow;
    }
  }

  // 序号分组避免多个同名歌单覆盖，收藏及智能库按最新评分重新匹配。
  List<Track> group(int selected) {
    if (selected == 0) return catalog.tracks;
    if (selected == 1)
      return catalog.tracks
          .where((song) => collections.favorites.containsKey(song.id))
          .toList();
    if (selected < 2 + local.entries.length)
      return local.entries[selected - 2].resolve(songs, context);
    final index = selected - 2 - local.entries.length;
    if (index < collections.lists.length)
      return collections.lists.values
          .elementAt(index)
          .ids
          .map((id) => songs[id])
          .whereType<Track>()
          .toList();
    final rule = rules[index - collections.lists.length];
    return catalog.tracks.where((song) => rule.matches(song, context)).toList();
  }

  // 内嵌封面按需解码并限制原图缓存数量，列表滚动不反复解析同一首歌。
  Future<Uint8List?> picture(Track song) {
    if (embedded.length >= 12 && !embedded.containsKey(song.id))
      embedded.remove(embedded.keys.first);
    return embedded.putIfAbsent(
      song.id,
      () => compute(readArtwork, resourcePath(root, song.file)),
    );
  }
}

class MobileApp extends StatelessWidget {
  // 许可原文从安卓安装包按需读取，避免启动时加载整份文本。
  static Stream<LicenseEntry> legal() async* {
    final license = await _bridge.invokeMethod<String>('license');
    if (license != null)
      yield LicenseEntryWithLineBreaks(['DIYListen'], license);
  }

  // 安卓入口由系统管理Activity的生命周期。
  const MobileApp({super.key});
  // 深色背景配青绿色强调色，使用设备中文字体。
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'DIYListen',
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: _ink,
      colorScheme: ColorScheme.fromSeed(
        seedColor: _mint,
        brightness: Brightness.dark,
      ).copyWith(primary: _mint, surface: _ink),
    ),
    home: const _Home(),
  );
}

class _Home extends StatefulWidget {
  // 页面是导入和前台状态订阅的唯一持有者。
  const _Home();
  // 生命周期独立于原生服务，返回桌面不停止歌曲。
  @override
  State<_Home> createState() => _HomeState();
}

typedef _Clock = ({int position, int duration, bool playing});

// 前台只更新时钟，切歌才刷新列表和歌词，避免高频重建曲库。
class _HomeState extends State<_Home> with WidgetsBindingObserver {
  PhoneLibrary? library;
  Track? current;
  List<LyricLine> lines = [];
  int delay = 0, selected = 0;
  final search = TextEditingController();
  final clock = ValueNotifier<_Clock>((
    position: 0,
    duration: 0,
    playing: false,
  ));
  final changes = ValueNotifier(0);
  Timer? timer;
  bool reading = false, busy = true;
  String progress = '正在打开曲库';
  String? failure;

  // 检查上次提交的私有曲库，冷启动时不用重新向系统申请文件授权。
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(load(false));
  }

  // 前台恢复后立即同步锁屏操作；后台不持续通过通道轮询。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      watch();
    } else {
      timer?.cancel();
    }
  }

  // 只在前台读取播放位置，服务独立响应系统按钮。
  void watch() {
    timer?.cancel();
    if (!mounted || busy || library == null) return;
    unawaited(sync());
    timer = Timer.periodic(const Duration(milliseconds: 200), (_) => sync());
  }

  // 使用当前搜索词初始化手选列表，保存后清除全局搜索以显示完整歌单。
  Future<void> editList([PhoneList? item]) async {
    final project = library!;
    final result = await Navigator.push<int>(
      context,
      MaterialPageRoute(
        builder: (_) => _PlaylistEditor(project, item, search.text),
      ),
    );
    if (!mounted || result == null || project != library) return;
    search.clear();
    setState(() => selected = result);
  }

  // 系统单独管理悬浮权限，用户关闭顶部歌词条后仍可通过媒体通知查看当前行。
  Future<void> backgroundLyrics() async {
    try {
      final enabled =
          await _bridge.invokeMethod<bool>('overlayStatus') ?? false;
      if (!mounted) return;
      final change = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('后台顶部歌词'),
          content: Text(
            enabled
                ? '后台播放时，歌词显示在状态栏下方。关闭后仅保留媒体通知歌词。'
                : '开启后，后台播放时会在其他应用顶部显示当前歌词。请在系统设置中允许DIYListen显示在其他应用上层。无需授权也可以查看媒体通知歌词。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(enabled ? '关闭' : '开启'),
            ),
          ],
        ),
      );
      if (change == true) await _bridge.invokeMethod<void>('overlay', !enabled);
    } on PlatformException {
      if (mounted) message('请在系统设置中管理悬浮窗权限');
    }
  }

  // 正在播放的歌曲、文件绑定和校准必须来自同一份曲库。
  Future<void> sync() async {
    final project = library;
    if (reading || busy || project == null) return;
    reading = true;
    try {
      final state =
          await _bridge.invokeMapMethod<String, dynamic>('state') ?? {};
      if (!mounted || busy || project != library) return;
      if (state['error'] != null) message(state['error']);
      final song = project.songs[state['id']];
      if (current != song) {
        current = song;
        lines = song == null
            ? []
            : mobileLyrics(project.root, song, project.catalog);
        delay = song == null
            ? 0
            : LyricStore(project.store.db).delayFor(song.id);
        redraw();
      }
      clock.value = (
        position: (state['position'] ?? 0) as int,
        duration: (state['duration'] ?? 0) as int,
        playing: state['playing'] == true,
      );
    } on PlatformException catch (error) {
      if (mounted) message(error.message ?? '无法读取播放状态');
    } finally {
      reading = false;
    }
  }

  // 只有索引验证成功才切换，取消或导入失败时继续使用原曲库。
  Future<void> load(bool pick) async {
    timer?.cancel();
    setState(() {
      busy = true;
      failure = null;
      progress = pick ? '正在复制曲库，请保留此页面' : '正在打开曲库';
    });
    PhoneLibrary? next;
    try {
      final root = await _bridge.invokeMethod<String>(pick ? 'pick' : 'root');
      if (root == null || !mounted) return;
      setState(() => progress = '正在核对歌曲、歌词和封面');
      if (!pick) await compute(recoverSync, root);
      final catalog = await compute(indexMobile, root);
      if (!mounted) return;
      next = PhoneLibrary(root, catalog);
      if (pick) await _bridge.invokeMethod<void>('commit', root);
      if (!mounted) return;
      library?.store.close();
      library = next;
      next = null;
      current = null;
      selected = 0;
      search.clear();
    } catch (error) {
      next?.store.close();
      if (pick) await _bridge.invokeMethod<void>('discard');
      failure = error is PlatformException ? error.message : error.toString();
      if (mounted && library != null) message(failure ?? '导入失败');
    } finally {
      if (mounted) {
        setState(() => busy = false);
        watch();
      }
    }
  }

  // 同步时原生服务仍可播放旧库。新索引能实际构造曲库后才切换目录。
  Future<void> synchronize() async {
    final applied = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MobileSync(library?.root, (target) {
          final index = LibraryStore(target);
          try {
            final check = PhoneLibrary(target, index.snapshot());
            check.store.close();
          } finally {
            index.close();
          }
        }),
      ),
    );
    if (mounted && applied == true) {
      await load(false);
      if (mounted && failure == null) message('曲库同步完成');
    }
  }

  // 再次导入是完整替换，先明确说明手机副本的收藏和评分不会写回原目录。
  Future<void> choose() async {
    if (library != null &&
        await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: const Text('替换手机曲库？'),
                content: const Text(
                  '新曲库导入成功后，将停止播放并移除旧的应用内副本。手机自建歌单、收藏和评分会丢失。原始文件夹保持不变。',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('选择新曲库'),
                  ),
                ],
              ),
            ) !=
            true)
      return;
    if (mounted) await load(true);
  }

  // 错误通过当前页面的轻提示展示，避免用户误以为播放成功。
  void message(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  // 同时通知首页与全屏路由，按稳定歌曲编号重用播放上下文。
  void redraw() {
    if (!mounted) return;
    setState(() {});
    changes.value++;
  }

  // 仅调整手机副本。系统按键在弹窗打开期间切歌时，不把旧值套用到新曲目。
  Future<void> calibrate(Track song) async {
    final project = library!;
    final result = await showLyricShift(context, song.title, current: delay);
    if (!mounted || result == null || project != library || current != song)
      return;
    try {
      LyricStore(project.store.db).setDelay(song.id, result);
      delay = result;
      redraw();
      await _bridge.invokeMethod<void>('delay', {
        'id': song.id,
        'delay': result,
      });
    } catch (_) {
      message('歌词同步保存失败，请重试');
    }
  }

  // 用户点播后拍下浏览顺序，列表后续筛选和导航不会更换队列。
  Future<void> play(List<Track> songs, int index) async {
    try {
      final offsets = {
        for (final row in library!.store.db.select(
          'SELECT track_id,delay_ms FROM lyric_offsets',
        ))
          row['track_id']: row['delay_ms'],
      };
      await _bridge.invokeMethod<void>('play', {
        'index': index,
        'queue': [
          for (final song in songs)
            {
              ...mobileItem(song, library!.catalog),
              'delay': offsets[song.id] ?? 0,
            },
        ],
      });
    } catch (error) {
      if (mounted) message('启动播放失败：$error');
    }
  }

  // 将拖动结束的位置和媒体按键发送给服务，播放器回报实际进度。
  Future<void> command(String action, [int? value]) async {
    try {
      await _bridge.invokeMethod<void>('command', {
        'action': action,
        'value': value,
      });
      await sync();
    } on PlatformException catch (error) {
      if (mounted) message(error.message ?? '操作失败');
    }
  }

  // 修改收藏或星级只写入应用私有库，不改变音频标签。
  void mark(Track song, [int? stars]) {
    final project = library!;
    try {
      if (stars == null) {
        project.collections.like([
          song.id,
        ], !project.collections.favorites.containsKey(song.id));
      } else {
        project.store.rate(song.id, stars);
        song.rating = stars;
      }
      redraw();
    } catch (error) {
      message('保存失败：$error');
    }
  }

  // 按绑定、内嵌和默认图的顺序加载，限制缩略图解码尺寸。
  Widget artwork(Track song, double size) {
    final project = library!;
    final match = song.cover(project.catalog.covers);
    final width = size > 90 ? 960 : 160;
    Widget picture = const DefaultArtwork();
    if (match.file != null) {
      picture = Image.file(
        File(resourcePath(project.root, match.file!)),
        cacheWidth: width,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const DefaultArtwork(),
      );
    } else if (match.reason == '内嵌封面') {
      picture = FutureBuilder<Uint8List?>(
        future: project.picture(song),
        builder: (_, result) => result.data == null
            ? const DefaultArtwork()
            : Image.memory(
                result.data!,
                cacheWidth: width,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const DefaultArtwork(),
              ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(size > 90 ? 24 : 10),
      child: SizedBox.square(dimension: size, child: picture),
    );
  }

  // 让播放页仅订阅当前曲目和时钟，关闭时继续保留首页滚动位置。
  void expand() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (context) => ValueListenableBuilder<int>(
        valueListenable: changes,
        builder: (_, _, _) => current == null
            ? Scaffold(
                appBar: AppBar(),
                body: const Center(child: Text('播放已停止')),
              )
            : nowPlaying(context, current!),
      ),
    ),
  );

  // 仅释放页面资源，后台队列和媒体会话由系统服务负责。
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    library?.store.close();
    changes.dispose();
    clock.dispose();
    search.dispose();
    super.dispose();
  }

  // 空库明确说明目录约定，首次导入无须申请整机存储权限。
  Widget welcome() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 32),
      child: Column(
        children: [
          listenMark(92),
          const SizedBox(height: 20),
          const Text(
            'DIYListen',
            style: TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.w800,
              letterSpacing: -1,
            ),
          ),
          const SizedBox(height: 10),
          const Text(
            '把电脑里的音乐，带到手机上',
            style: TextStyle(fontSize: 16, color: Colors.white70),
          ),
          const SizedBox(height: 34),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xff1c2431),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '选择曲库根目录',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 10),
                Text(
                  '目录内需有music文件夹。可一并导入lyric歌词、cover封面和电脑版导出的DIYListen.sqlite3。',
                  style: TextStyle(height: 1.6, color: Colors.white70),
                ),
                SizedBox(height: 12),
                Text(
                  '文件会复制到应用内，请预留足够空间。原目录保持不变。',
                  style: TextStyle(color: _mint, height: 1.5),
                ),
              ],
            ),
          ),
          if (failure != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(
                failure!,
                style: const TextStyle(color: Colors.orangeAccent),
              ),
            ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: FilledButton.icon(
              onPressed: choose,
              icon: const Icon(Icons.folder_open_rounded),
              label: const Text('选择并导入曲库'),
            ),
          ),
          OutlinedButton.icon(
            onPressed: synchronize,
            icon: const Icon(Icons.sync),
            label: const Text('局域网同步'),
          ),
          TextButton(onPressed: licenses, child: const Text('关于与许可')),
        ],
      ),
    ),
  );

  // 在手机上离线查看Flutter与依赖许可信息。
  void licenses() => showLicensePage(
    context: context,
    applicationName: 'DIYListen',
    applicationVersion: appVersion,
    applicationLegalese: '© 2026 sq8161 · GPL-3.0-only\nSQLite · Public domain',
  );

  // 搜索、分组和播放控制在窄屏纵向排列，列表使用惰性构建。
  @override
  Widget build(BuildContext context) {
    final project = library;
    if (busy)
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text(progress),
            ],
          ),
        ),
      );
    if (project == null) return Scaffold(body: SafeArea(child: welcome()));
    final songs = mobileSearch(project.group(selected), search.text);
    final labels = [
      '全部歌曲',
      '我喜欢的',
      for (final item in project.local.entries) item.name,
      for (final list in project.collections.lists.values) list.name,
      for (final rule in project.rules) rule.name,
    ];
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 8, 10),
              child: Row(
                children: [
                  listenMark(32),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'DIYListen',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '局域网同步',
                    onPressed: synchronize,
                    icon: const Icon(Icons.sync),
                  ),
                  IconButton(
                    tooltip: '导入曲库',
                    onPressed: choose,
                    icon: const Icon(Icons.create_new_folder_outlined),
                  ),
                  IconButton(
                    tooltip: '关于与许可',
                    onPressed: licenses,
                    icon: const Icon(Icons.info_outline_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: const Color(0xff1c2431),
                  hintText: '搜索歌曲、歌手、专辑',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          onPressed: () => setState(search.clear),
                          icon: const Icon(Icons.close),
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            SizedBox(
              height: 66,
              child: Row(
                children: [
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      itemCount: labels.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, index) => Center(
                        child: GestureDetector(
                          onLongPress:
                              index >= 2 &&
                                  index < project.local.entries.length + 2
                              ? () => editList(project.local.entries[index - 2])
                              : null,
                          child: ChoiceChip(
                            label: Text(labels[index]),
                            selected: selected == index,
                            showCheckmark: false,
                            selectedColor: _mint,
                            labelStyle: TextStyle(
                              color: selected == index ? _ink : Colors.white70,
                              fontWeight: FontWeight.w600,
                            ),
                            onSelected: (_) => setState(() => selected = index),
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '新建歌单',
                    onPressed: () => editList(),
                    icon: const Icon(Icons.add_circle_outline, color: _mint),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
              child: Row(
                children: [
                  Text(
                    '${songs.length}首歌曲',
                    style: const TextStyle(color: Colors.white60),
                  ),
                  if (selected >= 2 &&
                      selected < project.local.entries.length + 2)
                    IconButton(
                      tooltip: '编辑歌单',
                      onPressed: () =>
                          editList(project.local.entries[selected - 2]),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                    ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: songs.isEmpty ? null : () => play(songs, 0),
                    icon: const Icon(Icons.play_circle_fill_rounded),
                    label: const Text('播放全部'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: songs.isEmpty
                  ? const Center(child: Text('没有匹配的歌曲'))
                  : ListView.builder(
                      key: ValueKey((selected, search.text)),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: songs.length,
                      itemBuilder: (_, i) {
                        final song = songs[i];
                        final liked = project.collections.favorites.containsKey(
                          song.id,
                        );
                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 3,
                          ),
                          leading: artwork(song, 50),
                          title: Text(
                            song.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: song == current ? _mint : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            [
                              song.artist,
                              song.album,
                            ].where((text) => text.isNotEmpty).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 13,
                            ),
                          ),
                          trailing: IconButton(
                            tooltip: liked ? '取消喜欢' : '喜欢',
                            onPressed: () => mark(song),
                            icon: Icon(
                              liked ? Icons.favorite : Icons.favorite_border,
                              color: liked ? _mint : Colors.white38,
                            ),
                          ),
                          onTap: () => play(songs, i),
                        );
                      },
                    ),
            ),
            if (current != null) mini(current!),
          ],
        ),
      ),
    );
  }

  // 迷你栏保留快捷切换，点击封面或标题展开完整播放器。
  Widget mini(Track song) => ValueListenableBuilder<_Clock>(
    valueListenable: clock,
    builder: (_, tick, _) => Material(
      color: const Color(0xff222e3d),
      child: Column(
        children: [
          LinearProgressIndicator(
            minHeight: 2,
            value: tick.duration <= 0
                ? 0
                : (tick.position / tick.duration).clamp(0, 1),
            color: _mint,
          ),
          ListTile(
            onTap: expand,
            leading: artwork(song, 46),
            title: Text(
              song.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              song.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton.filled(
                  tooltip: tick.playing ? '暂停' : '播放',
                  onPressed: () => command('toggle'),
                  icon: Icon(
                    tick.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                ),
                IconButton(
                  tooltip: '下一首',
                  onPressed: () => command('next'),
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  // 全屏页左右滑动切换唱片和歌词，屏幕高度不足时封面自动缩小。
  Widget nowPlaying(BuildContext context, Track song) {
    final liked = library!.collections.favorites.containsKey(song.id);
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xff263c46), Color(0xff151d2d), _ink],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '返回曲库',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 32,
                      ),
                    ),
                    const Expanded(
                      child: Center(
                        child: Text(
                          '正在播放',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '后台顶部歌词',
                      onPressed: backgroundLyrics,
                      icon: const Icon(Icons.subtitles_outlined),
                    ),
                    if (lines.isNotEmpty)
                      IconButton(
                        tooltip: '整首歌词同步',
                        onPressed: () => calibrate(song),
                        icon: const Icon(Icons.sync_alt_rounded),
                      ),
                    IconButton(
                      tooltip: '喜欢',
                      onPressed: () => mark(song),
                      icon: Icon(
                        liked ? Icons.favorite : Icons.favorite_border,
                        color: liked ? _mint : Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _NowPages(
                  key: ValueKey(song.id),
                  clock: clock,
                  lines: lines,
                  delay: delay,
                  cover: artwork(song, 380),
                  seek: (position) => command('seek', position),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 6, 24, 2),
                child: Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  [
                    song.artist,
                    song.album,
                  ].where((s) => s.isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60),
                ),
              ),
              if (MediaQuery.sizeOf(context).height > 520)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (int stars = 1; stars <= 5; stars++)
                      IconButton(
                        tooltip: '$stars星',
                        onPressed: () =>
                            mark(song, song.rating == stars ? 0 : stars),
                        icon: Icon(
                          song.rating >= stars
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: song.rating >= stars ? _mint : Colors.white38,
                          size: 21,
                        ),
                      ),
                  ],
                ),
              _Transport(clock: clock, command: command),
            ],
          ),
        ),
      ),
    );
  }
}

class _NowPages extends StatefulWidget {
  final ValueNotifier<_Clock> clock;
  final List<LyricLine> lines;
  final int delay;
  final Widget cover;
  final ValueChanged<int> seek;
  // 切歌时随曲目编号重建，避免沿用上一首歌的歌词位置。
  const _NowPages({
    super.key,
    required this.clock,
    required this.lines,
    required this.delay,
    required this.cover,
    required this.seek,
  });
  // 封面和歌词同属一页播放器。
  @override
  State<_NowPages> createState() => _NowPagesState();
}

class _NowPagesState extends State<_NowPages> {
  final pages = PageController();
  final scroll = ScrollController();
  int page = 0, last = -2;
  int? preview;
  Timer? resume;
  // 歌词居中跟随，手指滚动后进入预览，点击确认按钮才改变歌曲进度。
  void follow(int index) {
    if (preview != null || page != 1 || last == index) return;
    last = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients && preview == null) {
        scroll.animateTo(
          (index * 60.0).clamp(0, scroll.position.maxScrollExtent),
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOut,
        );
      }
    });
  }

  // 触摸其他句子只定位待选行，闲置六秒后恢复自动跟随。
  void selectLine(int index) {
    resume?.cancel();
    setState(() {
      preview = index;
      last = -2;
    });
    resume = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => preview = null);
    });
  }

  // 清除校准前的待跳转行，按新时间轴恢复当前歌词。
  @override
  void didUpdateWidget(_NowPages oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.delay != oldWidget.delay) {
      resume?.cancel();
      preview = null;
      last = -2;
    }
  }

  // 销毁曲目视图时取消尚未触发的跟随任务。
  @override
  void dispose() {
    pages.dispose();
    scroll.dispose();
    resume?.cancel();
    super.dispose();
  }

  // 使用桌面端时间轴，包含增强LRC、全局偏移与单曲偏移。
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_Clock>(
    valueListenable: widget.clock,
    builder: (_, tick, _) {
      final lines = widget.lines;
      final frame = lyricFrame(
        lines,
        tick.position,
        widget.delay,
        durationMs: tick.duration,
      );
      follow(frame.index);
      return Column(
        children: [
          Expanded(
            child: PageView(
              controller: pages,
              onPageChanged: (value) => setState(() {
                page = value;
                last = -2;
              }),
              children: [
                GestureDetector(
                  onTap: () => pages.animateToPage(
                    1,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(30, 10, 30, 14),
                    child: Column(
                      children: [
                        Expanded(
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: 1,
                              child: widget.cover,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          frame.text.isEmpty
                              ? (lines.isEmpty ? '暂无同步歌词' : '♪')
                              : frame.text,
                          style: const TextStyle(color: _mint, fontSize: 16),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
                if (lines.isEmpty)
                  const Center(child: Text('暂无同步歌词'))
                else
                  LayoutBuilder(
                    builder: (_, constraints) {
                      final pad = ((constraints.maxHeight - 60) / 2).clamp(
                        0.0,
                        double.infinity,
                      );
                      return NotificationListener<ScrollUpdateNotification>(
                        onNotification: (event) {
                          if (event.dragDetails != null || preview != null)
                            selectLine(
                              (event.metrics.pixels / 60).round().clamp(
                                0,
                                lines.length - 1,
                              ),
                            );
                          return false;
                        },
                        child: ListView.builder(
                          controller: scroll,
                          padding: EdgeInsets.symmetric(vertical: pad),
                          itemExtent: 60,
                          itemCount: lines.length,
                          itemBuilder: (_, i) {
                            final text = lines[i].text;
                            final active = i == frame.index;
                            return Row(
                              children: [
                                const SizedBox(width: 48),
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => selectLine(i),
                                    child: Center(
                                      child: active
                                          ? _FlowLine(
                                              lines,
                                              i,
                                              tick,
                                              widget.delay,
                                            )
                                          : Text(
                                              text,
                                              textAlign: TextAlign.center,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 17,
                                                color: i == preview
                                                    ? _mint
                                                    : Colors.white54,
                                              ),
                                            ),
                                    ),
                                  ),
                                ),
                                if (preview == i)
                                  IconButton(
                                    tooltip: '确认跳转',
                                    onPressed: () {
                                      widget.seek(
                                        lyricPosition(
                                          lines[i],
                                          widget.delay,
                                        ).inMilliseconds,
                                      );
                                      resume?.cancel();
                                      setState(() => preview = null);
                                    },
                                    icon: const Icon(
                                      Icons.play_circle_fill,
                                      color: _mint,
                                    ),
                                  )
                                else
                                  const SizedBox(width: 48),
                              ],
                            );
                          },
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          SizedBox(
            height: 40,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final (i, title) in ['封面', '歌词'].indexed)
                  TextButton(
                    onPressed: () => pages.animateToPage(
                      i,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOut,
                    ),
                    child: Text(
                      title,
                      style: TextStyle(
                        color: i == page ? _mint : Colors.white54,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

// 仅当前行逐帧刷新，播放进度仍由媒体服务提供。暂停及跳转时立即重置插值。
class _FlowLine extends StatefulWidget {
  final List<LyricLine> lines;
  final int index, delay;
  final _Clock tick;
  // 同一媒体时钟下的歌词、校准与行号必须同时更新。
  const _FlowLine(this.lines, this.index, this.tick, this.delay);
  // 让动画生命周期跟随当前可见歌词行。
  @override
  State<_FlowLine> createState() => _FlowLineState();
}

class _FlowLineState extends State<_FlowLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController elapsed = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  final style = LyricSettings()..font = '';
  // 首次进入时以真实播放位置开始，超过一次轮询加容差就停止外推。
  @override
  void initState() {
    super.initState();
    if (widget.tick.playing) elapsed.forward();
  }

  // 仅在收到新读数时校正，避免父页面重绘导致进度回退。
  @override
  void didUpdateWidget(_FlowLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tick != oldWidget.tick || widget.lines != oldWidget.lines) {
      elapsed.reset();
      if (widget.tick.playing) elapsed.forward();
    }
  }

  // 切行时停止不再可见的动画。
  @override
  void dispose() {
    elapsed.dispose();
    super.dispose();
  }

  // 以桌面画笔按字形实际宽度裁切，保留增强歌词的行内时间点。
  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.lines[widget.index].text,
    child: RepaintBoundary(
      child: AnimatedBuilder(
        animation: elapsed,
        builder: (_, child) {
          final tick = widget.tick;
          final frame = lyricFrame(
            widget.lines,
            tick.position + (elapsed.value * 300).round(),
            widget.delay,
            durationMs: tick.duration,
          );
          return CustomPaint(
            size: const Size(double.infinity, 56),
            painter: LyricPainter(
              widget.lines[widget.index].text,
              frame.index == widget.index ? frame.progress : 1,
              style,
              20,
              active: _mint,
            ),
          );
        },
      ),
    ),
  );
}

class _Transport extends StatefulWidget {
  final ValueNotifier<_Clock> clock;
  final Future<void> Function(String, [int?]) command;
  // 进度预览独立于原生时钟，避免拖动期间滑块回弹。
  const _Transport({required this.clock, required this.command});
  // 仅在手指松开时提交一次定位。
  @override
  State<_Transport> createState() => _TransportState();
}

class _TransportState extends State<_Transport> {
  double? dragging;
  // 统一用分钟和两位秒数显示进度。
  String stamp(int ms) =>
      '${ms ~/ 60000}:${(ms ~/ 1000 % 60).toString().padLeft(2, '0')}';
  // 上一首、暂停和下一首与耳机及系统通知共享同一控制路径。
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_Clock>(
    valueListenable: widget.clock,
    builder: (_, tick, _) {
      final length = tick.duration.clamp(1, 0x7fffffff).toDouble();
      final position = (dragging ?? tick.position.toDouble()).clamp(
        0.0,
        length,
      );
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
        child: Column(
          children: [
            Row(
              children: [
                Text(stamp(position.toInt())),
                Expanded(
                  child: Slider(
                    value: position,
                    max: length,
                    onChanged: (value) => setState(() => dragging = value),
                    onChangeEnd: (value) {
                      setState(() => dragging = null);
                      widget.command('seek', value.round());
                    },
                  ),
                ),
                Text(stamp(tick.duration)),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  tooltip: '上一首',
                  iconSize: 38,
                  onPressed: () => widget.command('previous'),
                  icon: const Icon(Icons.skip_previous_rounded),
                ),
                IconButton.filled(
                  tooltip: tick.playing ? '暂停' : '播放',
                  iconSize: 42,
                  onPressed: () => widget.command('toggle'),
                  icon: Icon(
                    tick.playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                ),
                IconButton(
                  tooltip: '下一首',
                  iconSize: 38,
                  onPressed: () => widget.command('next'),
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}
