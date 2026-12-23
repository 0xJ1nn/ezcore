// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Runs test/release_macos_sign_test.sh as part of `flutter test`.
//
// The macOS signing stage of scripts/release.sh is the difference between a
// signed app that keeps its sandbox, network and file grants and one that
// launches without them, and it can only be exercised with stub tools on a
// non-Mac host. A shell suite nothing invokes is a suite that stops running
// the first time someone edits the script, hence this wrapper.
//
// Skipped, not failed, when bash is unavailable.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('release.sh signs macOS inside-out and passes its behavioural suite',
      () {
    if (Platform.isWindows) {
      markTestSkipped('bash is not available on Windows');
      return;
    }
    final probe = Process.runSync('bash', ['--version']);
    if (probe.exitCode != 0) {
      markTestSkipped('bash is not available');
      return;
    }

    final result = Process.runSync(
      'bash',
      ['test/release_macos_sign_test.sh', 'scripts/release.sh'],
      workingDirectory: Directory.current.path,
    );

    final output = '${result.stdout}${result.stderr}';
    expect(result.exitCode, 0,
        reason: 'release_macos_sign_test.sh reported failures:\n$output');
    expect(output, contains('failed=0'),
        reason: 'the suite must report zero failures, not merely exit 0.\n$output');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
