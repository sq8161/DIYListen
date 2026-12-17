// 文件名：desktop_lyrics.h。功能：声明独立的分层窗口。用途：接收Flutter绘制的歌词并管理桌面位置及鼠标穿透。
#pragma once
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

class DesktopLyrics {
 public:
  // 在主引擎建立后绑定消息通道，保持与播放窗口相同的生命周期。
  explicit DesktopLyrics(flutter::BinaryMessenger* messenger);
  // 在Flutter引擎退出前解绑回调并销毁悬浮窗。
  ~DesktopLyrics();

 private:
  using Value = flutter::EncodableValue;
  using List = flutter::EncodableList;
  // 处理拖动、屏幕变化和命中测试，不将鼠标消息转发给主窗口。
  static LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM key, LPARAM info);
  // 以当前显示器工作区为界，防止断开显示器后窗口留在不可见区域。
  void Place(bool reset);
  // 向Flutter返回位置、缩放比例和实际窗口尺寸。
  List Metrics() const;
  // 把Flutter预乘透明度的RGBA图像转成Windows分层窗口所需的BGRA。
  bool Present(const List& frame);
  HWND window_ = nullptr;
  bool locked_ = false;
  bool moving_ = false;
  int logical_height_ = 106;
  flutter::MethodChannel<Value> channel_;
};
