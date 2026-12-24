// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// The app window as the platform's own runner controls it: keeping the
/// display on and filling the screen. A runner without the channel, and any
/// refusal by the system, leaves things as they are; neither may stop a game.
class PlayerWindow {
  const PlayerWindow();

  static const channel = MethodChannel('ezcore/window');

  /// Phones always fill the screen, so only computers offer the choice.
  static bool? debugHasFullScreen;
  static bool get hasFullScreen =>
      debugHasFullScreen ??
      (Platform.isLinux || Platform.isWindows || Platform.isMacOS);

  Future<void> keepAwake(bool on) => _call('keepAwake', on);

  Future<bool> isFullScreen() async =>
      hasFullScreen && (await _call('isFullScreen') ?? false);

  Future<void> setFullScreen(bool on) async {
    if (hasFullScreen) await _call('setFullScreen', on);
  }

  Future<void> toggleFullScreen() async => setFullScreen(!await isFullScreen());

  Future<bool?> _call(String method, [bool? argument]) async {
    try {
      return await channel.invokeMethod<bool>(method, argument);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

/// Keeps the display on while a game runs. A paused game may look away for a
/// minute before the display's own timer counts again.
class ScreenAwake {
  ScreenAwake([this.window = const PlayerWindow()]);

  static const grace = Duration(minutes: 1);

  final PlayerWindow window;
  Timer? _timer;
  bool _held = false;

  void playing() {
    _timer?.cancel();
    _timer = null;
    _set(true);
  }

  void paused() {
    if (_held) _timer ??= Timer(grace, release);
  }

  void release() {
    _timer?.cancel();
    _timer = null;
    _set(false);
  }

  void _set(bool on) {
    if (_held == on) return;
    _held = on;
    unawaited(window.keepAwake(on));
  }
}
