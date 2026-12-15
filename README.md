# DIYListen

DIYListen是一款使用Flutter开发的本地音乐播放器。当前版本为v0.2.0，支持Windows桌面端。

## 功能

- 通过三栏界面浏览曲库、查看封面和同步歌词。点击封面可打开放大播放页。
- 按歌手、专辑、歌名、格式和评分建立智能库，支持组合条件与合唱成员匹配。
- 使用SQLite保存媒体索引、手动绑定、属性修正和评分。监听目录变化并增量更新。
- 根据歌名和歌手自动匹配LRC。支持行内时间标记和普通LRC的估算逐字高亮。
- 封面依次按专辑名、歌名和歌手名匹配。右键歌曲可手动绑定歌词或封面。

## 从源码运行

本仓库仅提供源码。开发环境使用Flutter 3.50.3、Dart 3.14.3、Visual Studio Build Tools 2022、MSVC、CMake和Windows SDK。请先按[Flutter Windows开发环境说明](https://docs.flutter.dev/platform-integration/windows/setup)配置C++桌面开发工具。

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

生成的程序位于`app/build/windows/x64/runner/Release/`。运行时需保留该目录中的DLL和`data/`。若单独部署，可将整个Release目录放在与三个资源目录同级的位置。

## 源码结构

| 路径 | 职责 |
| --- | --- |
| `app/lib/main.dart` | 桌面界面和播放器入口 |
| `app/lib/catalog.dart`、`app/lib/lyrics.dart` | 标签读取、封面与歌词匹配、LRC解析 |
| `app/lib/library_model.dart` | 曲库状态和播放队列 |
| `app/lib/library_store.dart`、`app/lib/library_monitor.dart` | SQLite索引与文件监控 |
| `app/lib/smart_library.dart`、`app/lib/smart_editor.dart` | 智能库规则与编辑器 |
| `app/test/` | 单元测试、组件测试与文件系统测试 |
| `app/windows/` | Windows原生宿主和构建配置 |
