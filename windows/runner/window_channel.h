// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef RUNNER_WINDOW_CHANNEL_H_
#define RUNNER_WINDOW_CHANNEL_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>

// Answers ezcore/window: keepAwake, isFullScreen and setFullScreen act on the
// top-level window.
class WindowChannel {
 public:
  WindowChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~WindowChannel();

 private:
  void KeepAwake(bool on);
  void SetFullScreen(bool on);

  HWND window_;
  bool full_screen_ = false;
  LONG_PTR style_ = 0;
  WINDOWPLACEMENT placement_ = {sizeof(WINDOWPLACEMENT)};
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_WINDOW_CHANNEL_H_
