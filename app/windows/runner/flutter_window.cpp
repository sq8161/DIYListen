// 文件名：flutter_window.cpp。功能：封装Windows窗口或启动辅助接口。用途：接入DIYListen的Flutter桌面宿主。
#include "flutter_window.h"

#include <optional>
#include <algorithm>
#include <array>
#include <shobjidl.h>
#include <shellapi.h>
#include <wrl/client.h>
#include "utils.h"

namespace {
constexpr UINT_PTR kPlacementTimer = 0x4419;
constexpr int kFirstKey = 0x4410;
constexpr std::array<UINT, 7> kKeys = {
    VK_SPACE, VK_LEFT, VK_RIGHT, VK_UP, VK_DOWN, 'M', 'L'};
}  // namespace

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
  shell_ = std::make_unique<DesktopShell>(GetHandle());
  BindDesktop();
  desktop_lyrics_ = std::make_unique<DesktopLyrics>(
      flutter_controller_->engine()->messenger(), GetHandle());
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
  balance_.Reset();
  ConfigureKeys(0);
  shell_.reset();
  desktop_.reset();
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
  if (desktop_ && shell_) {
    const int command = shell_->Handle(message, wparam, lparam);
    if (command >= 0) {
      desktop_->InvokeMethod("mediaKey", std::make_unique<Value>(command));
      return 1;
    }
    if (command == DesktopShell::kHandled) return 0;
  }
  if (message == WM_GETMINMAXINFO && (!shell_ || shell_->mode() == 0)) {
    auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
    limits->ptMinTrackSize = {700, 540};
    return 0;
  }
  // 退出消息可能在引擎完成异步调用前销毁视图，窗口稳定后就保存普通矩形。
  if (desktop_ && shell_->mode() == 0 && (message == WM_MOVE || message == WM_SIZE) && !IsIconic(hwnd)) {
    SetTimer(hwnd, kPlacementTimer, 300, nullptr);
  }
  if (desktop_ && message == WM_TIMER && wparam == kPlacementTimer) {
    KillTimer(hwnd, kPlacementTimer);
    desktop_->InvokeMethod("moved", std::make_unique<Value>(Placement()));
    return 0;
  }
  if (message == WM_HOTKEY && desktop_ &&
      wparam >= kFirstKey && wparam < kFirstKey + kKeys.size()) {
    const int index = static_cast<int>(wparam) - kFirstKey;
    if (registered_ & (1u << index)) {
      desktop_->InvokeMethod("shortcut", std::make_unique<Value>(index));
    }
    return 0;
  }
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

// 同时返回冲突项的下标。某个组合键被占用时，其余组合仍然可用。
FlutterWindow::List FlutterWindow::ConfigureKeys(int group) {
  List conflicts;
  const UINT modifiers = MOD_NOREPEAT | MOD_CONTROL |
                         (group == 1 ? MOD_ALT : MOD_SHIFT);
  for (size_t index = 0; index < kKeys.size(); ++index) {
    const int id = kFirstKey + static_cast<int>(index);
    const unsigned int mask = 1u << index;
    if (registered_ & mask) {
      UnregisterHotKey(GetHandle(), id);
      registered_ &= ~mask;
    }
    if (group != 0) {
      if (RegisterHotKey(GetHandle(), id, modifiers, kKeys[index])) {
        registered_ |= mask;
      } else {
        conflicts.emplace_back(static_cast<int>(index));
      }
    }
  }
  return conflicts;
}

// WINDOWPLACEMENT的普通矩形使用工作区坐标，保留该坐标系供系统原样还原。
FlutterWindow::List FlutterWindow::Placement() {
  const auto placement = shell_->Placement();
  if (!placement.length) return {};
  const RECT& rect = placement.rcNormalPosition;
  const bool maximized = placement.showCmd == SW_SHOWMAXIMIZED ||
      (placement.showCmd == SW_SHOWMINIMIZED &&
       (placement.flags & WPF_RESTORETOMAXIMIZED) != 0);
  return {Value(static_cast<int>(rect.left)), Value(static_cast<int>(rect.top)),
          Value(static_cast<int>(rect.right - rect.left)),
          Value(static_cast<int>(rect.bottom - rect.top)), Value(maximized ? 1 : 0)};
}

// 负坐标可能来自主屏左侧的显示器，按最近屏幕的工作区计算可见边界。
void FlutterWindow::RestorePlacement(const List& bounds) {
  const LONG x = std::get<int>(bounds[0]);
  const LONG y = std::get<int>(bounds[1]);
  RECT rect{x, y, x + std::get<int>(bounds[2]), y + std::get<int>(bounds[3])};
  MONITORINFO screen{};
  screen.cbSize = sizeof(screen);
  if (!GetMonitorInfo(MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST), &screen)) return;
  const LONG left = screen.rcMonitor.left;
  const LONG top = screen.rcMonitor.top;
  const LONG width = screen.rcWork.right - screen.rcWork.left;
  const LONG height = screen.rcWork.bottom - screen.rcWork.top;
  const LONG w = (std::min)(width, (std::max)(700L, rect.right - x));
  const LONG h = (std::min)(height, (std::max)(540L, rect.bottom - y));
  const LONG originX = std::clamp(x, left, left + width - w);
  const LONG originY = std::clamp(y, top, top + height - h);
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  placement.rcNormalPosition = {originX, originY, originX + w, originY + h};
  placement.showCmd = std::get<int>(bounds[4]) ? SW_SHOWMAXIMIZED : SW_SHOWNOACTIVATE;
  SetWindowPlacement(GetHandle(), &placement);
}

// 通过标准消息编码传递整数，拒绝形状错误的参数，防止宿主在解码时异常退出。
void FlutterWindow::BindDesktop() {
  desktop_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "diylisten/desktop",
      &flutter::StandardMethodCodec::GetInstance());
  // 各分支先验证参数类型，只接受预定义的桌面操作。
  desktop_->SetMethodCallHandler([this](const auto& call, auto result) {
    // 跳转地址固定在程序内，不直接执行网络响应里的地址或下载文件。
    if (call.method_name() == "releases") {
      const auto opened = ShellExecuteW(GetHandle(), L"open",
          L"https://github.com/sq8161/DIYListen/releases/latest",
          nullptr, nullptr, SW_SHOWNORMAL);
      result->Success(Value(reinterpret_cast<INT_PTR>(opened) > 32));
      return;
    }
    // 背景与歌词共用只读选择器，图片只导入副本，不增加监控目录。
    if (call.method_name() == "folder" || call.method_name() == "lyricFile" ||
        call.method_name() == "wallpaper" || call.method_name() == "playlistFile") {
      const bool playlist = call.method_name() == "playlistFile";
      const bool lyrics = call.method_name() == "lyricFile";
      const bool picture = call.method_name() == "wallpaper";
      Microsoft::WRL::ComPtr<IFileOpenDialog> picker;
      HRESULT status = CoCreateInstance(CLSID_FileOpenDialog, nullptr,
          CLSCTX_INPROC_SERVER, IID_PPV_ARGS(picker.GetAddressOf()));
      if (SUCCEEDED(status)) {
        status = picker->SetOptions(((lyrics || picture || playlist) ? FOS_FILEMUSTEXIST : FOS_PICKFOLDERS) |
                                    FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                                    FOS_DONTADDTORECENT);
      }
      if (SUCCEEDED(status) && playlist) {
        const COMDLG_FILTERSPEC filter = {L"本地歌单", L"*.m3u;*.m3u8"};
        status = picker->SetFileTypes(1, &filter);
      } else if (SUCCEEDED(status) && (lyrics || picture)) {
        const COMDLG_FILTERSPEC filter = picture
            ? COMDLG_FILTERSPEC{L"背景图片", L"*.jpg;*.jpeg;*.png;*.webp;*.bmp"}
            : COMDLG_FILTERSPEC{L"歌词或纯文本", L"*.lrc;*.txt"};
        status = picker->SetFileTypes(1, &filter);
      }
      if (SUCCEEDED(status)) status = picker->Show(GetHandle());
      if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
        result->Success();
        return;
      }
      Microsoft::WRL::ComPtr<IShellItem> selection;
      if (SUCCEEDED(status)) status = picker->GetResult(selection.GetAddressOf());
      PWSTR folder = nullptr;
      if (SUCCEEDED(status)) status = selection->GetDisplayName(SIGDN_FILESYSPATH, &folder);
      if (SUCCEEDED(status) && folder) {
        result->Success(Value(Utf8FromUtf16(folder)));
      } else {
        result->Error(call.method_name(), "系统无法读取所选路径");
      }
      CoTaskMemFree(folder);
      return;
    }
    if (call.method_name() == "placement") {
      result->Success(Value(Placement()));
      return;
    }
    const auto* args = call.arguments() ? std::get_if<List>(call.arguments()) : nullptr;
    if (!args) {
      result->Error("arguments", "缺少窗口参数");
      return;
    }
    if (call.method_name() == "media" && args->size() == 5) {
      const auto* enabled = std::get_if<bool>(&args->at(0));
      const auto* playing = std::get_if<bool>(&args->at(1));
      const auto* title = std::get_if<std::string>(&args->at(2));
      const auto* artist = std::get_if<std::string>(&args->at(3));
      const auto* album = std::get_if<std::string>(&args->at(4));
      if (!enabled || !playing || !title || !artist || !album) {
        result->Error("arguments", "无效媒体参数");
        return;
      }
      result->Success(Value(shell_->UpdateMedia(*enabled, *playing, *title,
                                                *artist, *album)));
      return;
    }
    for (const auto& item : *args) {
      const auto* number = std::get_if<int>(&item);
      if (!number || *number < -100000 || *number > 100000) {
        result->Error("arguments", "窗口参数越界");
        return;
      }
    }
    if (call.method_name() == "audioBalance" && args->size() == 1) {
      result->Success(Value(balance_.Apply(std::get<int>(args->front()))));
    } else if (call.method_name() == "mode" && args->size() == 2) {
      result->Success(Value(shell_->SetMode(std::get<int>(args->front()),
                                             std::get<int>(args->at(1)) == 1)));
    } else if (call.method_name() == "pin" && args->size() == 1) {
      // 保留小窗的位置和当前焦点，离开小窗后由模式切换恢复普通窗口。
      const bool pinned = std::get<int>(args->front()) == 1;
      result->Success(Value(shell_->mode() == 2 && SetWindowPos(
          GetHandle(), pinned ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
          SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE) != FALSE));
    } else if (call.method_name() == "tray" && args->size() == 1) {
      result->Success(Value(shell_->SetTray(std::get<int>(args->front()) == 1)));
    } else if (call.method_name() == "keys" && args->size() == 1) {
      result->Success(Value(ConfigureKeys(std::get<int>(args->front()))));
    } else if (call.method_name() == "restore" && args->size() == 5) {
      RestorePlacement(*args);
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
}
