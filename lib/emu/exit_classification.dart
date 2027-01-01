// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// What the host can prove about a session that has ended.
enum SessionOutcome {
  /// The session process ended without a signal. Non-zero codes that are not
  /// the crash sentinel still land here: the process chose to `exit()`, which
  /// is not a fault we can attribute to a memory-safety bug.
  clean,

  /// The session died on a signal (SIGSEGV/SIGABRT/SIGBUS/…), or the host
  /// could not prove the session ended normally. Fail-safe default.
  crashed,

  /// The session stopped making progress and was reaped by the watchdog.
  /// Deliberately NOT [crashed]: a hang has produced no exit code, and
  /// conflating the two would let a wedged process masquerade as a crash.
  hung,
}

/// Exit code the POSIX supervisor reports for a signal death.
///
/// 9 is not arbitrary — it is the sentinel `runtime/test/test_core_boot.c`
/// returns when `WIFSIGNALED(status)` is true, so the C harness and this Dart
/// classifier agree on one number.
const int kCrashExitCode = 9;

/// Outcome of a session, with the raw evidence that produced it.
class ExitClassification {
  const ExitClassification(this.outcome, this.exitCode, {this.watchdogAfter});

  final SessionOutcome outcome;

  /// Raw child exit code, or null when no code was ever observed.
  final int? exitCode;

  /// How long the watchdog waited before declaring a hang, when it did.
  final Duration? watchdogAfter;

  @override
  String toString() =>
      'ExitClassification(${outcome.name}, exitCode: $exitCode'
      '${watchdogAfter == null ? '' : ', watchdog: ${watchdogAfter!.inMilliseconds}ms'})';
}

/// Pure exit classifier shared by supervised libretro hosts and external
/// emulator adapters.
///
/// Order matters: the watchdog verdict is checked BEFORE the exit code,
/// because a reaped hang usually also carries a signal-derived code and must
/// not be reported as a crash.
ExitClassification classifyExit({int? exitCode, Duration? watchdogAfter}) {
  if (watchdogAfter != null) {
    return ExitClassification(
      SessionOutcome.hung,
      exitCode,
      watchdogAfter: watchdogAfter,
    );
  }
  if (exitCode == null) {
    // No code and no watchdog: the session vanished without evidence. We
    // cannot prove the host stayed healthy, so we do not call it clean.
    return const ExitClassification(SessionOutcome.crashed, null);
  }
  if (exitCode == kCrashExitCode) {
    return ExitClassification(SessionOutcome.crashed, exitCode);
  }
  if (exitCode < 0) {
    // dart:io reports a POSIX signal death as the negated signal number
    // (-11 for SIGSEGV, -6 for SIGABRT): the process faulted.
    return ExitClassification(SessionOutcome.crashed, exitCode);
  }
  return ExitClassification(SessionOutcome.clean, exitCode);
}
