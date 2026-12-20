# DIYListen第三方软件声明

DIYListen的原创代码由sq8161于2026年按GPL-3.0-only发布。完整条款见[LICENSE](LICENSE)。以下组件由各自的权利人授权。原作者声明、许可及例外条款见[第三方许可文本](THIRD_PARTY_LICENSES.txt)。软件按原样提供，在适用法律允许的范围内不提供担保。

## 局域网配对

二维码由[qr 3.0.2](https://pub.dev/packages/qr/versions/3.0.2)生成，使用BSD三条款许可。安卓扫描使用[ZXing Android Embedded 4.3.0](https://github.com/journeyapps/zxing-android-embedded)和[ZXing Core 3.5.3](https://github.com/zxing/zxing)，均按Apache License 2.0授权。许可全文随包提供，源码附件包含对应的源码归档。

## 安卓客户端

安卓客户端使用Android系统的MediaPlayer和MediaSession播放本地音频。APK未打包Windows版的libmpv和FFmpeg。随包的SQLite由[SQLite 3.50.4单文件源码](https://www.sqlite.org/2025/sqlite-amalgamation-3500400.zip)编译，SQLite源码属于公有领域，构建脚本为`app/tool/build_android_sqlite.py`。安卓端点击“关于与许可”可以查看项目许可和Flutter依赖声明。APK的`assets/`目录还包含本声明、项目许可和第三方许可汇编。AndroidX及Kotlin随附许可见APK的`META-INF/`等目录。源码包内的原生依赖按平台使用。

## 查看许可与获取源码

在“设置中心”→“关于与更新”可以查看Flutter依赖许可。Windows程序目录中的`data/flutter_assets/NOTICES.Z`是Flutter生成的Gzip许可汇编，包含引擎及其第三方代码的声明。

- [DIYListen源码与构建步骤](https://github.com/sq8161/DIYListen)随版本标签保留。下载时请选择与“关于与更新”显示的版本相同的标签。
- [版本发布页](https://github.com/sq8161/DIYListen/releases)提供对应版本的源码归档。文件名以`Sources.zip`结尾，包含项目源码、依赖源码、构建脚本、补丁、版本依据和SHA-256清单。GitHub自动生成的仓库源码压缩包只含仓库文件。
- 音频后端使用独立的`libmpv-2.dll`。DIYListen不限制为调试修改而进行的逆向工程。退出播放器后，可在副本中替换接口兼容的库进行测试。若更换静态链接的组件，请按源码归档中的上游脚本重新构建该DLL。

## 歌词工坊的可选服务和组件

- 歌词检索使用[LRCLIB公开接口](https://lrclib.net/docs)和[lyrics.ovh](https://github.com/NTag/lyrics.ovh)。艺名及发行版本来自[MusicBrainz](https://musicbrainz.org/doc/MusicBrainz_API)，封面预览来自[Cover Art Archive](https://musicbrainz.org/doc/Cover_Art_Archive/API)。图片的使用和再分发需遵守各自的权利要求。未随安装包提供任何歌词。歌词内容的权利归其各自权利人。
- 本地中文对齐由用户按需从上游下载[sherpa-onnx v2.0.4](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.4)的Windows x64运行库及[zh-aishell3-pinyin模型](https://github.com/k2-fsa/sherpa-onnx/releases/tag/fa-models)。这些可选文件不包含在安装包和便携包中。运行库、模型及其依赖的条款见各上游项目，包括[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/tree/v2.0.4)、[ONNX Runtime](https://github.com/microsoft/onnxruntime)和[中文对齐模型说明](https://github.com/lars76/forced-alignment-chinese)。

- 可选人声分离使用[Spleeter](https://github.com/deezer/spleeter)，按需下载[sherpa-onnx双轨模型](https://github.com/k2-fsa/sherpa-onnx/releases/tag/source-separation-models)。模型文件、用户图像和歌词均不随程序分发。

## Windows运行文件

| 文件或资源 | 来源与许可 |
| --- | --- |
| `diylisten.exe`、`data/app.so` | DIYListen原创代码适用GPL-3.0-only。Flutter宿主模板、Dart运行时、编译进应用的依赖保留各自许可。 |
| `flutter_windows.dll`、着色器、引擎数据 | [Flutter](https://github.com/flutter/flutter)及[Dart](https://github.com/dart-lang/sdk)，主要采用BSD三条款许可。引擎内各组件见Flutter许可汇编。 |
| `data/icudtl.dat` | [ICU](https://github.com/unicode-org/icu)数据，使用Unicode及随附第三方许可。 |
| `MaterialIcons-Regular.otf` | [Google Material Icons](https://github.com/google/material-design-icons)。Flutter构建时按使用情况裁剪字形。附SDK的CC BY 4.0声明及上游Apache-2.0文本。 |
| `media_kit_libs_windows_audio_plugin.dll` | [media_kit](https://github.com/media-kit/media-kit)的Windows插件，MIT许可。与播放器加载的原生音频库分开授权。 |
| `hls1.4.10.js` | media_kit随附的[hls.js](https://github.com/video-dev/hls.js/tree/v1.4.10)，Apache-2.0许可。随附版本的导出方式调整为挂载到`globalThis.Hls`，保留在依赖包中。 |
| 清单及Dart依赖 | 资产、字体和原生资源清单由Flutter生成。具体包名和版本见`app/pubspec.lock`。许可汇编还收录了构建或测试时解析的包，收录不代表运行时加载。 |

## 原生音频后端

Windows音频插件使用[media-kit发布的x86_64音频库](https://github.com/media-kit/libmpv-win32-audio-build/releases/tag/2023-09-24)。DIYListen复用其中的DLL。此构建的SHA-256为`0a5a0b476866c91a639a4e511e8153968f8fa23564461b0aa09acdba816164a4`。

- [mpv](https://github.com/mpv-player/mpv/tree/652a1dd90711839acdccc08004056d25514ef2d8)启用了`-Dgpl=false`。mpv自身按上游说明适用LGPL-2.1-or-later。
- [FFmpeg](https://github.com/FFmpeg/FFmpeg/tree/ea3d24bbe3c58b171e55fe2151fc7ffaca3ab3d2)按上游脚本应用两份补丁，以`--disable-gpl --disable-nonfree --enable-version3`构建。库内声明为LGPL-3.0-or-later。
- 构建涉及libass、FriBidi、FreeType、HarfBuzz、libunibreak、uchardet、libiconv、MuJS、OpenAL Soft、Little CMS、libjpeg-turbo、libpng、JPEG XL、Highway、Brotli、Mbed TLS、libarchive、Expat、Nettle、LZO、XZ、bzip2及zlib。LZO按GPL-2.0-or-later授权。各项目许可分别列出，不能单凭mpv或FFmpeg的开关判断整个DLL的授权范围。
- [构建工作流](https://github.com/media-kit/libmpv-win32-audio-build/tree/cceaebfb4b947b6bdf241bccf6fc65d8811b6cd0)和[CMake配方](https://github.com/media-kit/libmpv-win32-audio-cmake/tree/1d96d0af091834144b98cc72a7897768d045350a)记录了交叉编译过程。部分依赖在构建时跟随分支，源码归档对按日期还原的快照单独标注，未独立验证每个静态依赖的精确提交或逐字节重建结果。

## 使用源码归档

1. 应用源码在`DIYListen/`。依照其中的README编译。Windows构建使用Flutter 3.50.3，框架提交为`493b58a7f990b9f69491a0116208c713946ece77`，引擎提交为`95122026668d749d712dbdb069255e7385e5029f`，Dart版本为3.14.3。编译仍需安装SDK、Windows构建工具和获取上游运行库。
2. `pub/`保存按锁文件校验的pub.dev源码包。可在`media_kit`包中查看随附的hls.js，在`media_kit_libs_windows_audio`包的`windows/CMakeLists.txt`中查看音频库的下载和校验方法。
3. `native/`收录音频相关源码和构建脚本。`recipe.tar.gz`包含工作流和`build.sh`，`cmake.tar.gz`包含交叉编译配方及补丁。在独立的Linux构建环境中参考工作流，将CMake配方放入`mpv-winbuild-cmake/`，以x86_64为目标，按`packages/mpv.cmake`和`packages/ffmpeg.cmake`设置编译参数。FFmpeg原始提交在`ffmpeg-pin.tar.gz`，须配套使用配方中的两份`ffmpeg-*.patch`。请勿用当前分支直接覆盖固定版本。
4. 文件名、下载地址与校验摘要见`app/tool/native_sources.json`。`binary-id`表示DLL中可识别的提交，`build-recipe`表示配方指定的版本，`workflow-history`表示按上游发布时的分支历史还原的脚本。`reference-snapshot`表示按构建日期选取的上游快照或参考发行版，不能据此认定与构建缓存完全一致。hls.js原始版本和依赖包中的调整版均有保留。

This software is based in part on the work of the Independent JPEG Group.

Portions of this software are copyright © 2023 The FreeType Project (www.freetype.org). All rights reserved.
