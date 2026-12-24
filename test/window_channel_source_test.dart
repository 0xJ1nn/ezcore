// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Only one of the five runners is compiled on any host. This holds the names
// they share with lib/services/player_window.dart; it does not prove a build.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const desktop = ['keepAwake', 'isFullScreen', 'setFullScreen'];
  const runners = {
    'android/app/src/main/kotlin/com/ezcore/app/MainActivity.kt': (
      ['keepAwake'],
      'FLAG_KEEP_SCREEN_ON',
    ),
    'ios/Runner/AppDelegate.swift': (['keepAwake'], 'isIdleTimerDisabled'),
    'macos/Runner/MainFlutterWindow.swift': (
      desktop,
      'idleDisplaySleepDisabled',
    ),
    'linux/runner/window_channel.cc': (desktop, 'gtk_application_inhibit'),
    'windows/runner/window_channel.cpp': (desktop, 'ES_DISPLAY_REQUIRED'),
  };
  for (final MapEntry(key: path, value: (methods, call)) in runners.entries) {
    test('$path answers the window channel', () {
      final source = File(path).readAsStringSync();
      expect(source, contains('"ezcore/window"'));
      expect(source, contains(call));
      for (final method in methods) {
        expect(source, contains('"$method"'));
      }
    });
  }
}
