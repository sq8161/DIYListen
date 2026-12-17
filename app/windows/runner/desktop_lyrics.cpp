// 文件名：desktop_lyrics.cpp。功能：管理Windows桌面歌词。用途：独立置顶、锁定穿透、拖动定位和显示器切换。
#include "desktop_lyrics.h"
#include <algorithm>
#include <cstdint>
#include <vector>

// 让Windows只负责窗口合成，文字排版、时间计算和颜色均使用Flutter的同一实现。
DesktopLyrics::DesktopLyrics(flutter::BinaryMessenger* messenger)
    : channel_(messenger, "diylisten/desktop_lyrics",
               &flutter::StandardMethodCodec::GetInstance()) {
  const auto instance = GetModuleHandle(nullptr);
  WNDCLASSW type{};
  type.hInstance = instance;
  type.lpfnWndProc = WindowProc;
  type.lpszClassName = L"DIYListenLyrics";
  type.hCursor = LoadCursor(nullptr, IDC_SIZEALL);
  RegisterClassW(&type);
  // 使用独立工具窗，主窗口最小化时歌词仍保留，歌词本身不抢键盘焦点。
  window_ = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW |
      WS_EX_NOACTIVATE, type.lpszClassName, L"DIYListen Lyrics", WS_POPUP,
      0, 0, 1, 1, nullptr, nullptr, instance, this);
  // 配置消息低频更新窗口属性，图像消息只负责合成当前帧。
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (!window_) {
      result->Error("window", "无法创建桌面歌词窗口");
      return;
    }
    if (call.method_name() == "hide") {
      ShowWindow(window_, SW_HIDE);
      result->Success();
      return;
    }
    const auto* args = call.arguments() ? std::get_if<List>(call.arguments()) : nullptr;
    if (!args) {
      result->Error("arguments", "桌面歌词参数无效");
      return;
    }
    if (call.method_name() == "configure" && args->size() == 5) {
      // 统一使用Flutter计算的逻辑高度，限制异常参数以保护图层缓冲区。
      const auto* height = std::get_if<int>(&args->at(4));
      if (!height || *height < 80 || *height > 240) {
        result->Error("height", "桌面歌词高度无效");
        return;
      }
      logical_height_ = *height;
      locked_ = std::get<bool>((*args)[0]);
      const auto style = GetWindowLongPtr(window_, GWL_EXSTYLE);
      SetWindowLongPtr(window_, GWL_EXSTYLE, locked_ ? style | WS_EX_TRANSPARENT
                                                    : style & ~WS_EX_TRANSPARENT);
      const bool reset = std::get<bool>((*args)[1]);
      if (!reset) {
        SetWindowPos(window_, nullptr, std::get<int>((*args)[2]),
            std::get<int>((*args)[3]), 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER);
      }
      Place(reset);
      result->Success(Value(Metrics()));
    } else if (call.method_name() == "frame") {
      if (Present(*args)) result->Success();
      else result->Error("frame", "无法更新桌面歌词");
    } else {
      result->NotImplemented();
    }
  });
}

// 原生窗口不能在通道或引擎销毁后继续发送回调。
DesktopLyrics::~DesktopLyrics() {
  channel_.SetMethodCallHandler(nullptr);
  if (window_) DestroyWindow(window_);
}

// 以物理像素记录桌面坐标，支持位于主屏左侧的负坐标显示器。
DesktopLyrics::List DesktopLyrics::Metrics() const {
  RECT bounds{};
  GetWindowRect(window_, &bounds);
  return {Value(static_cast<int>(bounds.left)), Value(static_cast<int>(bounds.top)),
          Value(static_cast<int>(GetDpiForWindow(window_))),
          Value(static_cast<int>(bounds.right - bounds.left)),
          Value(static_cast<int>(bounds.bottom - bounds.top))};
}

// 重置时回主屏底部，恢复和拖动结束时只做边界校正。
void DesktopLyrics::Place(bool reset) {
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  const auto screen = reset ? MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY)
                            : MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  if (!GetMonitorInfo(screen, &monitor)) return;
  const RECT& work = monitor.rcWork;
  RECT bounds{};
  GetWindowRect(window_, &bounds);
  const int dpi = static_cast<int>(GetDpiForWindow(window_));
  const LONG width = std::min(work.right - work.left, static_cast<LONG>(MulDiv(860, dpi, 96)));
  const LONG height = std::min(work.bottom - work.top, static_cast<LONG>(MulDiv(logical_height_, dpi, 96)));
  const LONG x = reset ? (work.left + work.right - width) / 2 : bounds.left;
  const LONG y = reset ? work.bottom - height - MulDiv(48, dpi, 96) : bounds.top;
  SetWindowPos(window_, HWND_TOPMOST, std::clamp(x, work.left, work.right - width),
      std::clamp(y, work.top, work.bottom - height), width, height, SWP_NOACTIVATE);
}

// 只使用当前帧的内存。透明图层允许文字描边与阴影边缘保留抗锯齿。
bool DesktopLyrics::Present(const List& frame) {
  if (frame.size() != 3) return false;
  const int width = std::get<int>(frame[0]);
  const int height = std::get<int>(frame[1]);
  const auto& rgba = std::get<std::vector<uint8_t>>(frame[2]);
  if (width < 1 || width > 8192 || height < 1 || height > 1080 ||
      rgba.size() != static_cast<size_t>(width * height * 4)) return false;
  BITMAPINFO bitmap{};
  bitmap.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap.bmiHeader.biWidth = width;
  bitmap.bmiHeader.biHeight = -height;
  bitmap.bmiHeader.biPlanes = 1;
  bitmap.bmiHeader.biBitCount = 32;
  void* pixels = nullptr;
  auto dc = CreateCompatibleDC(nullptr);
  if (!dc) return false;
  auto dib = CreateDIBSection(dc, &bitmap, DIB_RGB_COLORS, &pixels, nullptr, 0);
  if (!dib) {
    DeleteDC(dc);
    return false;
  }
  auto target = static_cast<uint8_t*>(pixels);
  for (size_t i = 0; i < rgba.size(); i += 4) {
    target[i] = rgba[i + 2];
    target[i + 1] = rgba[i + 1];
    target[i + 2] = rgba[i];
    target[i + 3] = rgba[i + 3];
  }
  auto previous = SelectObject(dc, dib);
  POINT origin{};
  SIZE size{width, height};
  BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  const BOOL shown = UpdateLayeredWindow(window_, nullptr, nullptr, &size, dc,
                                        &origin, 0, &blend, ULW_ALPHA);
  SelectObject(dc, previous);
  DeleteObject(dib);
  DeleteDC(dc);
  if (shown && !IsWindowVisible(window_)) ShowWindow(window_, SW_SHOWNOACTIVATE);
  return shown != FALSE;
}

// 由系统标题栏机制处理拖动，锁定后再配合透明扩展样式跨进程穿透。
LRESULT CALLBACK DesktopLyrics::WindowProc(HWND hwnd, UINT message, WPARAM key, LPARAM info) {
  if (message == WM_NCCREATE) {
    const auto create = reinterpret_cast<CREATESTRUCT*>(info);
    SetWindowLongPtr(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto self = reinterpret_cast<DesktopLyrics*>(GetWindowLongPtr(hwnd, GWLP_USERDATA));
  if (self && self->window_) {
    switch (message) {
      case WM_NCHITTEST:
        return self->locked_ ? HTTRANSPARENT : HTCAPTION;
      case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
      case WM_NCLBUTTONDBLCLK:
      case WM_CLOSE:
        return 0;
      case WM_ENTERSIZEMOVE:
        self->moving_ = true;
        break;
      case WM_EXITSIZEMOVE:
      case WM_DISPLAYCHANGE:
      case WM_DPICHANGED:
        if (message == WM_EXITSIZEMOVE) self->moving_ = false;
        if (!self->moving_) {
          self->Place(false);
          self->channel_.InvokeMethod("moved", std::make_unique<Value>(self->Metrics()));
        }
        return 0;
    }
  }
  return DefWindowProc(hwnd, message, key, info);
}
