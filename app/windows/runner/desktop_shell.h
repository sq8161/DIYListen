// 文件名：desktop_shell.h。功能：声明Windows桌面模式、托盘与媒体会话。用途：让主窗口统一管理系统资源的生命周期。
#pragma once
#include <windows.h>
#include <memory>
#include <string>

class DesktopShell {
 public:
  // 关联主窗口，所有系统回调通过消息队列回到该窗口。
  explicit DesktopShell(HWND window);
  // 在引擎退出前注销托盘与媒体订阅。
  ~DesktopShell();
  // 切换普通、全屏、迷你模式，离开普通模式前保存原始尺寸。
  bool SetMode(int mode, bool pinned = true);
  // 设置关闭行为，只有托盘图标可用时才允许隐藏。
  bool SetTray(bool enabled);
  // 将播放信息发布给系统，失败时允许应用继续独立播放。
  bool UpdateMedia(bool enabled, bool playing, const std::string& title,
                   const std::string& artist, const std::string& album);
  // 消费桌面专用消息，非负返回值对应播放器命令。
  int Handle(UINT message, WPARAM key, LPARAM detail);
  // 返回普通窗口的布局，防止退出时写入临时模式的矩形。
  WINDOWPLACEMENT Placement() const;
  // 读取当前模式，用于设置最小跟踪尺寸与延迟保存。
  int mode() const { return mode_; }
  static constexpr int kPass = -2;
  static constexpr int kHandled = -1;

 private:
  struct MediaSession;
  std::unique_ptr<MediaSession> media_;
  HWND window_;
  WINDOWPLACEMENT normal_{};
  LONG_PTR style_ = 0;
  int mode_ = 0;
  bool tray_ = false;
  bool playing_ = false;
  bool system_keys_ = false;
  UINT taskbar_created_;
};
