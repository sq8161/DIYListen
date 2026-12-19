// 文件名：flutter_window.h。功能：封装Windows窗口或启动辅助接口。用途：接入DIYListen的Flutter桌面宿主。
#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "win32_window.h"
#include "desktop_shell.h"
#include "desktop_lyrics.h"
#include "audio_session.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // 保存启动参数，在创建主窗口时初始化引擎。
  explicit FlutterWindow(const flutter::DartProject& project);
  // 由窗口生命周期负责释放宿主资源。
  virtual ~FlutterWindow();

 protected:
  // 创建视图，并接入播放器通道。
  bool OnCreate() override;
  // 退出时按依赖顺序注销系统资源。
  void OnDestroy() override;
  // 原生窗口事件先交给对应的桌面功能处理。
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  using Value = flutter::EncodableValue;
  using List = flutter::EncodableList;
  // 仅在用户开启时占用组合键，关闭或退出时释放窗口持有的注册。
  List ConfigureKeys(int group);
  // 读取普通窗口矩形和最大化状态，最小化时仍保存上一次工作位置。
  List Placement();
  // 将保存的矩形限制到可见工作区，兼容拔掉副屏后重新启动。
  void RestorePlacement(const List& bounds);
  // 引擎启动后建立主窗口专属通道，不与悬浮歌词共用生命周期。
  void BindDesktop();

  std::unique_ptr<flutter::MethodChannel<Value>> desktop_;
  std::unique_ptr<DesktopShell> shell_;
  unsigned int registered_ = 0;
  AudioBalance balance_;

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<DesktopLyrics> desktop_lyrics_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
