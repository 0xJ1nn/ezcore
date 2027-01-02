// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Swift is not compiled on every host. This holds the two facts that bring the
// sound back; hearing it is part of the visit to a Mac and an iPhone.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final path in [
    'ios/Runner/AppDelegate.swift',
    'macos/Runner/PcmAudio.swift',
  ]) {
    test('$path starts a stopped sound engine again', () {
      final source = File(path).readAsStringSync();
      expect(source, contains('.AVAudioEngineConfigurationChange'));
      expect(source, contains('!engine.isRunning'));
      expect(source, contains('player?.isPlaying'));
    });
  }

  test('an iPhone game has sound after a call or headphone change', () {
    final source = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(source, contains('InterruptionType.ended'));
    expect(source, contains('AVAudioSession.routeChangeNotification'));
  });
}
