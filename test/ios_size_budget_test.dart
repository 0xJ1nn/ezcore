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

import 'dart:convert';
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

  group('curated iOS core budget and catalog', () {
    const excludedIosCores = <String>{
      'dreamarc',
      'dualvu',
      'lrps2',
      'twinsh',
      'portcomp',
    };

    test('cores/ios-budget.json sets positive per-core caps within total_mib', () {
      final budget =
          json.decode(File('cores/ios-budget.json').readAsStringSync())
              as Map<String, dynamic>;
      expect(budget['schema'], 1);
      final totalMib = (budget['total_mib'] as num).toDouble();
      expect(totalMib, greaterThan(0));
      expect(totalMib, lessThanOrEqualTo(150));

      final cores = (budget['cores'] as Map<String, dynamic>?) ?? const {};
      expect(cores, isNotEmpty, reason: 'per-core iOS caps must be populated');

      var sumMib = 0.0;
      for (final entry in cores.entries) {
        expect(entry.value, isA<num>(), reason: '${entry.key} cap must be numeric');
        final cap = (entry.value as num).toDouble();
        expect(cap, greaterThan(0), reason: '${entry.key} cap must be positive');
        sumMib += cap;
      }
      expect(
        sumMib,
        lessThanOrEqualTo(totalMib),
        reason: 'sum of per-core caps ($sumMib MiB) exceeds total_mib ($totalMib MiB)',
      );
    });

    test('catalog iOS bundled set excludes non-viable cores and matches budget', () {
      final budget =
          json.decode(File('cores/ios-budget.json').readAsStringSync())
              as Map<String, dynamic>;
      final budgetCores =
          ((budget['cores'] as Map<String, dynamic>?) ?? const {}).keys.toSet();
      final catalog =
          json.decode(File('cores/catalog.json').readAsStringSync())
              as Map<String, dynamic>;

      final bundledOnIos = <String>{};
      for (final entry in catalog.entries) {
        final manifest = entry.value as Map<String, dynamic>;
        final delivery = manifest['delivery'] as Map<String, dynamic>?;
        if (delivery?['ios'] == 'bundled') {
          bundledOnIos.add(entry.key);
        }
      }

      for (final coreId in excludedIosCores) {
        expect(
          bundledOnIos.contains(coreId),
          isFalse,
          reason: '$coreId must not be marked ios: bundled',
        );
      }
      expect(
        bundledOnIos,
        equals(budgetCores),
        reason: 'ios: bundled cores in catalog must match cores/ios-budget.json',
      );
    });
  });
}
