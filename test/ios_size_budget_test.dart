// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Runs scripts/tests/test_ios_size_budget.py as part of `flutter test`.
//
// scripts/ios_size_budget.py is the size gate for the iOS archive: the iOS
// bundling scripts call it against the staged core set, so a Mac build fails
// when the archive would be over budget. Its suite lives with the other
// script suites under scripts/tests/, which is not part of the Dart test
// tree; this wrapper invokes it for the same reason checksums_test.dart
// does: a suite that nothing runs is a suite that quietly stops running.
//
// Skipped, not failed, when python3 is unavailable.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ios_size_budget.py passes its own behavioural suite', () {
    final probe = Process.runSync('python3', ['--version']);
    if (probe.exitCode != 0) {
      markTestSkipped('python3 is not available');
      return;
    }

    final result = Process.runSync(
      'python3',
      ['-m', 'unittest', 'discover', '-s', 'scripts/tests', '-p',
       'test_ios_size_budget.py'],
      workingDirectory: Directory.current.path,
    );

    final output = '${result.stdout}${result.stderr}';
    expect(
      result.exitCode,
      0,
      reason: 'test_ios_size_budget.py reported failures:\n$output',
    );
    expect(
      output,
      contains('OK'),
      reason: 'unittest must report OK, not merely exit 0.\n$output',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
