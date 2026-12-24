// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#include "window_channel.h"

#include <variant>

WindowChannel::WindowChannel(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window),
      channel_(
          std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
              messenger, "ezcore/window",
              &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const bool* argument =
            call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
        const bool on = argument != nullptr && *argument;
        if (call.method_name() == "keepAwake") {
          KeepAwake(on);
          result->Success();
        } else if (call.method_name() == "isFullScreen") {
          result->Success(flutter::EncodableValue(full_screen_));
        } else if (call.method_name() == "setFullScreen") {
          SetFullScreen(on);
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

WindowChannel::~WindowChannel() { KeepAwake(false); }

void WindowChannel::KeepAwake(bool on) {
  SetThreadExecutionState(
      on ? ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED
         : ES_CONTINUOUS);
}

void WindowChannel::SetFullScreen(bool on) {
  if (on == full_screen_) return;
  if (on) {
    MONITORINFO monitor = {sizeof(MONITORINFO)};
    if (!GetWindowPlacement(window_, &placement_) ||
        !GetMonitorInfo(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST),
                        &monitor)) {
      return;
    }
    style_ = GetWindowLongPtr(window_, GWL_STYLE);
    SetWindowLongPtr(window_, GWL_STYLE, style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& area = monitor.rcMonitor;
    SetWindowPos(window_, HWND_TOP, area.left, area.top,
                 area.right - area.left, area.bottom - area.top,
                 SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLongPtr(window_, GWL_STYLE, style_);
    SetWindowPlacement(window_, &placement_);
    SetWindowPos(window_, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
  full_screen_ = on;
}
