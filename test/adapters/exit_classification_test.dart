// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/adapters/adapters.dart' as adapters;
import 'package:ezcore/emu/supervisor_session.dart' as supervisor;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('exit classification', () {
    test('zero exit is clean', () {
      expect(adapters.classifyExit(exitCode: 0).outcome, adapters.SessionOutcome.clean);
    });

    test('crash sentinel and signals are crashes', () {
      expect(
        adapters.classifyExit(exitCode: adapters.kCrashExitCode).outcome,
        adapters.SessionOutcome.crashed,
      );
      expect(
        adapters.classifyExit(exitCode: -11).outcome,
        adapters.SessionOutcome.crashed,
      );
    });

    test('no exit code is a crash (fail-safe)', () {
      expect(adapters.classifyExit().outcome, adapters.SessionOutcome.crashed);
    });

    test('watchdog verdict wins over exit code', () {
      expect(
        adapters
            .classifyExit(
              exitCode: 9,
              watchdogAfter: const Duration(seconds: 10),
            )
            .outcome,
        adapters.SessionOutcome.hung,
      );
    });

    test('adapter exit classifier is identical to SupervisorSession classifier', () {
      expect(adapters.kCrashExitCode, supervisor.kCrashExitCode);
      expect(
        identical(adapters.SessionOutcome.clean, supervisor.SessionOutcome.clean),
        isTrue,
      );
      expect(
        identical(adapters.SessionOutcome.crashed, supervisor.SessionOutcome.crashed),
        isTrue,
      );
      expect(
        identical(adapters.SessionOutcome.hung, supervisor.SessionOutcome.hung),
        isTrue,
      );

      final sup = supervisor.SupervisorSession();
      for (final (code, watchdog) in <(int?, Duration?)>[
        (0, null),
        (1, null),
        (9, null),
        (-11, null),
        (null, null),
        (9, const Duration(seconds: 5)),
      ]) {
        final fromAdapters = adapters.classifyExit(
          exitCode: code,
          watchdogAfter: watchdog,
        );
        final fromSupervisor = sup.reap(
          exitCode: code,
          watchdogAfter: watchdog,
        );
        expect(fromAdapters.outcome, fromSupervisor.outcome);
        expect(fromAdapters.exitCode, fromSupervisor.exitCode);
        expect(fromAdapters.watchdogAfter, fromSupervisor.watchdogAfter);
      }
    });
  });
}
