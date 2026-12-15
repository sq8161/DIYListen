# DIYListen

DIYListen是一款使用Flutter开发的本地音乐播放器。当前版本为v0.5.0，支持Windows桌面端。

## 功能

- 通过三栏界面浏览曲库、查看封面和同步歌词。点击封面可打开放大播放页。
- 按歌手、专辑、歌名、格式和评分建立智能库，支持组合条件与合唱成员匹配。
- 使用SQLite保存媒体索引、手动绑定、属性修正和评分。监听目录变化并增量更新。
- 根据歌名和歌手自动匹配LRC。支持行内时间标记和普通LRC的估算逐字高亮。
- 封面依次按专辑名、歌名和歌手名匹配。右键歌曲可手动绑定歌词或封面。

### v0.5.0音乐管理

- 单击歌曲选中，按住Ctrl多选，按住Shift连续选择，列表获得焦点后按Ctrl+A全选。也可以勾选复选框。右键歌曲或点击行尾菜单，选择“编辑属性”。批量编辑时只会修改勾选的字段。
- 支持歌名、歌手、专辑、专辑歌手、作词、作曲、年份、流派、音轨和碟片。音轨和碟片可填写序号或“序号/总数”。属性窗口还显示时长、按文件大小和时长估算的平均码率、采样率、FLAC位深及文件大小。
- 默认只保存到当前项目。勾选“同时写回音频标签”后先逐首预览差异，点击“备份并写回”才会修改音频。支持标准MP3的ID3v2.3、ID3v2.4文本帧和FLAC的Vorbis注释。其他格式或不支持的标签结构可继续在项目内编辑。
- 写回会占用额外磁盘空间。在项目根目录的`.diylisten-backups/`内保留原件，先校验副本和音频区摘要，再逐首替换。若中途替换失败，程序尝试恢复本批已替换的文件。写回当前曲目时会短暂停止解码，随后恢复原进度和播放状态。其他应用占用文件时请先关闭占用程序。
- 单曲属性页可预览歌词和封面候选、手动指定、解除绑定或恢复自动识别。专辑、歌名和歌手均未匹配到外部图片时，可回退到MP3或FLAC内嵌封面。搜索栏右侧的文件夹图标可检查缺失绑定和未使用资源。
- 拖动列标题调整顺序，拖动分隔线调整宽度，双击分隔线恢复默认宽度。点击标题排序，列菜单可增减字段或恢复默认布局。点击唱片图标按专辑分组，点击定位图标返回正在播放的歌曲。列布局、排序和分组按库保存，深浅主题按项目保存。
- 本版使用数据库版本4。首次升级需重新读取音频标签，后续扫描复用缓存。旧版无法读取升级后的数据库，请在升级前备份。

### v0.4.0歌词系统

- 点击底部播放栏靠近队列的歌词图标，打开“歌词设置”。打开“桌面歌词”后，悬浮窗置顶显示。解锁时可拖动，锁定后只显示文字，鼠标可以穿透。
- 点击播放栏的锁图标解锁。找不到窗口时，在歌词设置中点击“重置位置并解锁”，歌词会回到主屏底部。开关、锁定状态和拖动位置会随项目保存。
- 可调整字体、字号、已唱色和未唱色，支持自定义六位RGB颜色。桌面歌词另可调节描边和不透明度。设置页显示样式预览。
- 普通LRC按行时长估算进度，增强LRC按字词时间标记高亮。点击主窗口歌词跳转。同步不准时按每次0.1秒提前或延后，调整范围为正负10秒。校准仅对当前歌曲生效，不改写LRC。
- v0.4.0数据库升级至版本3。旧程序不能直接读取新版数据库，回退时请使用升级前备份。

### v0.3.0播放系统

1. 双击歌曲或点击“播放全部”，按当前筛选和排序生成队列。切换媒体库、搜索或重新排序不会改变这次播放顺序。
2. 点击歌曲右侧的“…”可选“下一首播放”“加入队列末尾”或“编辑属性”。队列内同一首歌只保留一份，重复添加会移动位置。打开右下角的“队列”可拖动手柄排序、点播、移出歌曲或仅保留当前曲目。这些操作不改动音乐文件。
3. 点击上一首左边的模式按钮切换顺序播放、列表循环、单曲循环或随机播放。顺序模式在队尾自然停止，手动切歌可绕回。单曲循环只作用于自然结束。随机模式每轮打乱一次，切回顺序模式恢复原次序。
4. 在“显示列”中勾选“播放次数”“累计时长”“最近播放”，点击列名排序。每轮实听达到曲长的一半或4分钟中较短的一项时计1次，暂停和跳过的时间不累计，单曲循环每轮重新计算。
5. 进度条松手后跳转，也可点击歌词定位。静音保留原音量。重启后恢复队列、模式、歌曲、进度、音量和静音状态，保持暂停，继续同一轮计次。正常播放时每3秒保存一次，暂停、切歌和正常退出时立即保存。
6. 从v0.2.0升级时会依次完成媒体库和播放记录的迁移，请先关闭程序并备份`DIYListen.sqlite3`。

遇到无法打开的歌曲，播放器会提示并跳过。剩余候选全部失效时停止，避免在循环模式反复重试。

## 下载与运行

可从[版本发布页](https://github.com/sq8161/DIYListen/releases)下载Windows x64便携包。解压后将歌曲、歌词、封面分别放入`music/`、`lyric/`、`cover/`，运行`Windows/diylisten.exe`。升级时先退出程序并备份数据库，再更新整个`Windows/`目录。

## 从源码运行

开发环境使用Flutter 3.50.3、Dart 3.14.3、Visual Studio Build Tools 2022、MSVC、CMake和Windows SDK。请先按[Flutter Windows开发环境说明](https://docs.flutter.dev/platform-integration/windows/setup)配置C++桌面开发工具。

在仓库根目录打开PowerShell，执行以下命令。

```powershell
flutter doctor -v
Set-Location app
flutter pub get
flutter test
Set-Location ..
New-Item -ItemType Directory -Force -Path music,lyric,cover
Set-Location app
flutter run -d windows
```

首次构建需要联网获取依赖和音频运行库。初次打开时曲库为空，请使用自己的本地文件。测试中依赖完整媒体样本的用例默认在未创建资源目录时跳过。

| 目录 | 资源 | 命名示例 |
| --- | --- | --- |
| `music/` | MP3、FLAC等音频，可使用子目录 | `海风-林屿.flac` |
| `lyric/` | LRC歌词 | `林屿-海风.lrc`或`海风-林屿.lrc` |
| `cover/` | JPG、PNG、WebP等图片 | `日落航线.webp`、`海风.png`或`林屿.jpg` |

程序在三个资源目录旁生成`DIYListen.sqlite3`。迁移个人曲库时请先关闭程序，再将数据库和三个目录一起复制。仓库默认忽略个人媒体、数据库、开发缓存及编译产物。

## 编译Windows版本

在`app/`目录执行以下命令。

```powershell
dart analyze lib test
flutter build windows --release
```

构建后再次执行`flutter test`会在临时目录使用静音音频验证原生播放。若需要逐首检查本机曲库的MP3和FLAC，可执行`flutter test --concurrency=1 --dart-define=CHECK_LOCAL_MUSIC=true`。测试会静音解码每首歌的开头，并在独立临时项目中验证写回与回退。完整测试需要同时提供MP3和FLAC样本。原始样本仅供读取。

生成的程序位于`app/build/windows/x64/runner/Release/`。运行时需保留该目录中的DLL和`data/`。若单独部署，可将整个Release目录放在与三个资源目录同级的位置。

## 源码结构

| 路径 | 职责 |
| --- | --- |
| `app/lib/main.dart` | 桌面界面和播放器入口 |
| `app/lib/catalog.dart`、`app/lib/lyrics.dart` | 标签读取、封面与歌词匹配、LRC解析 |
| `app/lib/lyric_controller.dart`、`app/lib/lyric_settings.dart` | 歌词同步、单曲校准、样式与位置保存 |
| `app/lib/lyric_panel.dart`、`app/lib/lyric_painter.dart` | 歌词设置、逐字裁切及桌面绘制 |
| `app/windows/runner/desktop_lyrics.cpp` | Windows分层窗口、锁定与拖动 |
| `app/lib/library_table.dart`、`app/lib/table_settings.dart` | 多选、列定制、专辑分组和资源检查 |
| `app/lib/track_editor.dart`、`app/lib/tag_header.dart`、`app/lib/tag_write.dart` | 属性编辑、标签读写、备份与恢复 |
| `app/lib/library_model.dart` | 曲库状态与原生播放器事件 |
| `app/lib/playback.dart`、`app/lib/playback_store.dart`、`app/lib/playback_bar.dart` | 播放顺序、收听计次、SQLite断点、控制栏与队列 |
| `app/lib/library_store.dart`、`app/lib/library_monitor.dart` | SQLite索引与文件监控 |
| `app/lib/smart_library.dart`、`app/lib/smart_editor.dart` | 智能库规则与编辑器 |
| `app/test/` | 单元测试、组件测试与文件系统测试 |
| `app/windows/` | Windows原生宿主和构建配置 |
