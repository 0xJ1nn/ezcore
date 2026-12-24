// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The App Store refuses an app that reads file times or the system clock
// without saying why. This holds the file and its place in the app bundle.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final manifest = File('ios/Runner/PrivacyInfo.xcprivacy').readAsStringSync();

  test('the iPhone app declares no tracking and no collected data', () {
    expect(
      manifest,
      matches(RegExp(r'NSPrivacyTracking</key>\s*<false/>')),
    );
    expect(
      manifest,
      matches(RegExp(r'NSPrivacyCollectedDataTypes</key>\s*<array/>')),
    );
  });

  test('it gives a reason for file times and for the system clock', () {
    expect(manifest, contains('NSPrivacyAccessedAPICategoryFileTimestamp'));
    expect(manifest, contains('NSPrivacyAccessedAPICategorySystemBootTime'));
  });

  test('Xcode copies it into the app', () {
    final project =
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(
      RegExp(r'PrivacyInfo\.xcprivacy in Resources \*/,').allMatches(project),
      hasLength(1),
    );
  });
}
