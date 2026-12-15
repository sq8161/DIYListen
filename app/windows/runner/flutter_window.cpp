// 文件名：flutter_window.cpp。功能：封装Windows窗口或启动辅助接口。用途：接入DIYListen的Flutter桌面宿主。
#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

// 保留Flutter工程信息，供窗口创建引擎时读取。
FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

// 允许宿主销毁时按成员顺序释放工程对象。
FlutterWindow::~FlutterWindow() {}

// 窗口创建后初始化子视图，为首次绘制准备资源。
bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  desktop_lyrics_ = std::make_unique<DesktopLyrics>(
      flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

// 窗口关闭时释放子视图，避免继续向已释放的引擎传递消息。
void FlutterWindow::OnDestroy() {
  desktop_lyrics_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

// 将宿主事件转发给实际处理者，保留系统默认行为。
LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
