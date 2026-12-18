// 文件名：desktop_shell.cpp。功能：实现Windows窗口切换、托盘菜单和系统媒体会话。用途：为同一Flutter播放器提供桌面入口。
#include "desktop_shell.h"
#include <shellapi.h>
#include <unknwn.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <SystemMediaTransportControlsInterop.h>
#include "resource.h"

namespace {
using namespace winrt::Windows::Media;
constexpr UINT kTray = WM_APP + 101;
constexpr UINT kTransport = WM_APP + 102;

// 系统回调可能来自工作线程，只传递值，不捕获可能已销毁的播放器或通道。
void ForwardButton(HWND window, SystemMediaTransportControlsButton button) {
  using Button = SystemMediaTransportControlsButton;
  switch (button) {
    case Button::Previous: PostMessage(window, kTransport, 1, 0); break;
    case Button::Next: PostMessage(window, kTransport, 2, 0); break;
    case Button::Play: PostMessage(window, kTransport, 7, 0); break;
    case Button::Pause: PostMessage(window, kTransport, 8, 0); break;
    default: break;
  }
}
}  // namespace

struct DesktopShell::MediaSession {
  SystemMediaTransportControls controls{nullptr};
  winrt::event_token subscription{};

  // 桌面应用通过窗口句柄创建会话，无需应用商店身份。
  explicit MediaSession(HWND window) {
    auto interop = winrt::get_activation_factory<SystemMediaTransportControls,
                                                 ISystemMediaTransportControlsInterop>();
    winrt::check_hresult(interop->GetForWindow(
        window, winrt::guid_of<SystemMediaTransportControls>(),
        winrt::put_abi(controls)));
    controls.IsPlayEnabled(true);
    controls.IsPauseEnabled(true);
    controls.IsPreviousEnabled(true);
    controls.IsNextEnabled(true);
    subscription = controls.ButtonPressed([window](auto const&, auto const& args) {
      ForwardButton(window, args.Button());
    });
  }

  // 关闭时系统服务可能已退出，清理失败不应阻塞进程结束。
  ~MediaSession() {
    try {
      controls.ButtonPressed(subscription);
      controls.IsEnabled(false);
    } catch (const winrt::hresult_error&) {}
  }
};

// 记录资源管理器重启消息，以便任务栏重新创建后恢复入口。
DesktopShell::DesktopShell(HWND window)
    : window_(window), taskbar_created_(RegisterWindowMessage(L"TaskbarCreated")) {}

// 主窗口句柄可能已从宿主解绑，托盘注销仍使用创建时保存的标识。
DesktopShell::~DesktopShell() {
  SetTray(false);
}

// 系统媒体控制只接收显示用的曲目信息，不传文件路径。
bool DesktopShell::UpdateMedia(bool enabled, bool playing,
                               const std::string& title, const std::string& artist,
                               const std::string& album) {
  playing_ = playing;
  system_keys_ = enabled;
  if (!enabled || title.empty()) {
    media_.reset();
    return true;
  }
  try {
    if (!media_) media_ = std::make_unique<MediaSession>(window_);
    auto& controls = media_->controls;
    auto display = controls.DisplayUpdater();
    display.Type(MediaPlaybackType::Music);
    auto music = display.MusicProperties();
    music.Title(winrt::to_hstring(title));
    music.Artist(winrt::to_hstring(artist));
    music.AlbumTitle(winrt::to_hstring(album));
    display.Update();
    controls.IsEnabled(true);
    controls.PlaybackStatus(playing ? MediaPlaybackStatus::Playing
                                    : MediaPlaybackStatus::Paused);
    return true;
  } catch (const winrt::hresult_error&) {
    media_.reset();
    return false;
  }
}

// 用户未启用时不占用通知区域。添加失败时照常关闭，防止出现无入口的后台进程。
bool DesktopShell::SetTray(bool enabled) {
  if (enabled == tray_) return true;
  NOTIFYICONDATAW icon{};
  icon.cbSize = sizeof(icon);
  icon.hWnd = window_;
  icon.uID = 1;
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  icon.uCallbackMessage = kTray;
  icon.hIcon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(icon.szTip, L"DIYListen");
  tray_ = enabled && Shell_NotifyIconW(NIM_ADD, &icon);
  if (!enabled) Shell_NotifyIconW(NIM_DELETE, &icon);
  return enabled == tray_;
}

// 仅普通窗口可覆盖保存值，迷你和全屏窗口始终引用入场前的布局。
WINDOWPLACEMENT DesktopShell::Placement() const {
  if (mode_ != 0) return normal_;
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(placement);
  GetWindowPlacement(window_, &placement);
  return placement;
}

// 直接切换模式仍先还原标准样式，避免最大化标记或置顶属性传入下一模式。
bool DesktopShell::SetMode(int mode, bool pinned) {
  if (mode < 0 || mode > 2) return false;
  if (mode == mode_) return true;
  if (mode_ != 0) {
    mode_ = 0;
    SetWindowLongPtr(window_, GWL_STYLE, style_);
    SetWindowPos(window_, HWND_NOTOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
    SetWindowPlacement(window_, &normal_);
  }
  if (mode == 0) return true;
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfo(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST),
                      &monitor)) return false;
  normal_ = Placement();
  mode_ = mode;
  if (IsZoomed(window_)) ShowWindow(window_, SW_RESTORE);
  style_ = GetWindowLongPtr(window_, GWL_STYLE);
  RECT target = monitor.rcMonitor;
  LONG_PTR removed = WS_OVERLAPPEDWINDOW;
  if (mode == 2) {
    // 保留标题栏用于拖动和关闭，固定尺寸以防用户意外撑大或裁掉播放按钮。
    removed = WS_THICKFRAME | WS_MAXIMIZEBOX;
    const int dpi = static_cast<int>(GetDpiForWindow(window_));
    const int gap = MulDiv(24, dpi, 96);
    target.right = monitor.rcWork.right - gap;
    target.bottom = monitor.rcWork.bottom - gap;
    // 以客户区计算尺寸，避免不同标题栏高度和缩放比例裁掉歌词或进度条。
    RECT frame = {0, 0, MulDiv(492, dpi, 96), MulDiv(164, dpi, 96)};
    AdjustWindowRectExForDpi(&frame, static_cast<DWORD>(style_ & ~removed),
                             FALSE, 0, dpi);
    target.left = target.right - (frame.right - frame.left);
    target.top = target.bottom - (frame.bottom - frame.top);
  }
  SetWindowLongPtr(window_, GWL_STYLE, style_ & ~removed);
  if (SetWindowPos(window_, mode == 2 && pinned ? HWND_TOPMOST : HWND_TOP,
                   target.left, target.top, target.right - target.left,
                   target.bottom - target.top, SWP_FRAMECHANGED | SWP_SHOWWINDOW)) {
    return true;
  }
  SetMode(0);
  return false;
}

// 托盘和系统会话最终都通过同一个消息通道驱动Flutter，避免重复创建播放器。
int DesktopShell::Handle(UINT message, WPARAM key, LPARAM detail) {
  if (message == kTransport) return system_keys_ ? static_cast<int>(key) : kHandled;
  if (message == WM_APPCOMMAND && system_keys_) {
    switch (GET_APPCOMMAND_LPARAM(detail)) {
      case APPCOMMAND_MEDIA_PLAY_PAUSE: return 0;
      case APPCOMMAND_MEDIA_PREVIOUSTRACK: return 1;
      case APPCOMMAND_MEDIA_NEXTTRACK: return 2;
      case APPCOMMAND_MEDIA_PLAY: return 7;
      case APPCOMMAND_MEDIA_PAUSE: return 8;
    }
  }
  if (!tray_) return kPass;
  if (message == taskbar_created_ && taskbar_created_) {
    tray_ = false;
    if (!SetTray(true)) ShowWindow(window_, SW_SHOW);
    return kHandled;
  }
  if (message == WM_CLOSE) {
    ShowWindow(window_, SW_HIDE);
    return kHandled;
  }
  if (message != kTray) return kPass;
  UINT choice = 0;
  if (detail == WM_LBUTTONUP) choice = 1;
  if (detail == WM_RBUTTONUP) {
    HMENU menu = CreatePopupMenu();
    AppendMenu(menu, MF_STRING, 1, L"显示 DIYListen");
    AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenu(menu, MF_STRING, 2, playing_ ? L"暂停" : L"播放");
    AppendMenu(menu, MF_STRING, 3, L"上一首");
    AppendMenu(menu, MF_STRING, 4, L"下一首");
    AppendMenu(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenu(menu, MF_STRING, 5, L"退出");
    POINT point{};
    GetCursorPos(&point);
    SetForegroundWindow(window_);
    choice = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, point.x,
                            point.y, 0, window_, nullptr);
    DestroyMenu(menu);
    PostMessage(window_, WM_NULL, 0, 0);
  }
  if (choice == 1) {
    ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
    SetForegroundWindow(window_);
  } else if (choice == 5) {
    SetTray(false);
    ShowWindow(window_, SW_SHOW);
    PostMessage(window_, WM_CLOSE, 0, 0);
  } else if (choice >= 2 && choice <= 4) {
    return static_cast<int>(choice) - 2;
  }
  return kHandled;
}
