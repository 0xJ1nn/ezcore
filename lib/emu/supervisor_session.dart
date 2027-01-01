// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:typed_data';

import '../models/memory_region.dart';
import 'emulation_worker.dart';
import 'exit_classification.dart';

export 'exit_classification.dart';

/// Where a libretro core runs, from the host's point of view.
///
/// The crash-containment design requires containment to ship behind a setting that defaults to
/// today's path, so [inProcess] is the first value and the default for every
/// field and constructor in this file.
enum ContainmentMode {
  /// Today's behaviour: the core is dlopen'd into this process and driven from
  /// a Dart isolate. Fast, no IPC, and a native crash still kills the app.
  inProcess,

  /// The core is driven inside a supervised child process, so a segfault
  /// becomes a child exit code the host can observe. The working transport
  /// is `ProcessSessionBackend` (lib/emu/process_session_backend.dart), which
  /// the player uses directly; this class still only models the seam.
  supervisedProcess,
}

/// Thrown when a session is reaped by the watchdog.
class HungSessionException implements Exception {
  HungSessionException(this.classification);

  final ExitClassification classification;

  @override
  String toString() => 'Session hung: $classification';
}

/// Thrown when a command is issued against a mode that has no transport yet.
class UnsupportedContainmentError extends UnsupportedError {
  UnsupportedContainmentError(ContainmentMode mode, String command)
    : super(
        'Command "$command" is not implemented for ContainmentMode.${mode.name}. '
        'This build ships the seam only — no IPC transport exists yet.',
      );
}

/// One emulation session addressed by containment mode instead of by
/// transport. The command surface mirrors [EmulationWorker] exactly, so
/// callers (player controller, save-state UI, options sheet) do not change
/// when the default flips to a child process.
///
/// SPIKE SCOPE: [ContainmentMode.inProcess] is fully wired to
/// [EmulationWorker]. [ContainmentMode.supervisedProcess] is a declared seam
/// that throws [UnsupportedContainmentError] — deliberately loud rather than
/// silently falling back, so nobody believes containment is on when it is not.
class SupervisorSession {
  /// The in-process worker this session delegates to. Ignored when
  /// [containment] is [ContainmentMode.supervisedProcess], which is still
  /// unsupported.
  final EmulationWorker? worker;

  SupervisorSession({
    this.containment = ContainmentMode.inProcess,
    this.watchdogTimeout = const Duration(seconds: 30),
    this.worker,
  });

  /// Defaults to today's path. Changing it is the user's decision.
  final ContainmentMode containment;

  /// How long a single command may take before the session is declared hung.
  final Duration watchdogTimeout;

  bool _open = false;
  bool _closed = false;

  EmulationWorker? _ownedWorker;
  EmulationWorker get _backend =>
      worker ?? (_ownedWorker ??= EmulationWorker());

  bool get isOpen => _open;

  /// True only when a crash in the core provably cannot take down the host.
  /// False today: cores are dlopen'd into the app process
  /// (runtime/src/dynload_posix.c:7) and the isolate is not process
  /// isolation (lib/emu/emulation_worker.dart:9-12).
  bool get isCrashContained => containment == ContainmentMode.supervisedProcess;

  Future<Map<String, dynamic>> open({
    required Map<String, String?> runtimeRef,
    required String corePath,
    required String contentPath,
    required String systemDir,
    required String saveDir,
    Map<String, String> coreOptions = const {},
    int language = 0,
    String username = '',
  }) async {
    if (_open) throw StateError('Session already open');
    _check('open');
    final result = await _guard(
      () => _backend.open(
        runtimeRef: runtimeRef,
        corePath: corePath,
        contentPath: contentPath,
        systemDir: systemDir,
        saveDir: saveDir,
        coreOptions: coreOptions,
        language: language,
        username: username,
      ),
    );
    _open = true;
    return result;
  }

  /// One frame (1..8), or null when the core produced no frame (e.g. paused).
  Future<Map<String, dynamic>?> frame({int count = 1}) async {
    _requireOpen('frame');
    return _guard(() => _backend.frame(count: count));
  }

  Future<void> pause(bool value) async {
    _requireOpen('pause');
    await _guard(() => _backend.pause(value));
  }

  /// A RetroPad transition for controller [port] (0-3); port 0 is player one.
  Future<void> button(int id, bool pressed, {int port = 0}) async {
    _requireOpen('button');
    await _guard(() => _backend.button(id, pressed, port: port));
  }

  Future<Uint8List> save() async {
    _requireOpen('save');
    return _guard(_backend.save);
  }

  Future<void> restore(Uint8List bytes) async {
    _requireOpen('restore');
    await _guard(() => _backend.restore(bytes));
  }

  /// Returns the indices the runtime could not dispatch to a core hook.
  Future<List<int>> applyCheats(List<List<Object>> cheats) async {
    _requireOpen('cheats');
    return _guard(() => _backend.applyCheats(cheats));
  }

  /// A snapshot of the core's writable memory maps, or null when the backend
  /// cannot read them (crash containment).
  Future<List<MemoryRegion>?> memoryRegions() async {
    _requireOpen('memory');
    return _guard(_backend.memoryRegions);
  }

  Future<void> reset() async {
    _requireOpen('reset');
    await _guard(_backend.reset);
  }

  Future<List<Map<String, String>>> coreOptions() async {
    _requireOpen('options');
    return _guard(_backend.coreOptions);
  }

  Future<bool> setCoreOption(String key, String value) async {
    _requireOpen('setOption');
    return _guard(() => _backend.setCoreOption(key, value));
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final wasOpen = _open;
    _open = false;
    if (wasOpen) await _backend.close();
  }

  /// Reaps an ended session and reports what the host can prove about it.
  ExitClassification reap({int? exitCode, Duration? watchdogAfter}) =>
      classifyExit(exitCode: exitCode, watchdogAfter: watchdogAfter);

  void _requireOpen(String command) {
    if (_open) return;
    _check(command);
    throw StateError('No open session for "$command"');
  }

  void _check(String command) {
    if (containment != ContainmentMode.inProcess) {
      throw UnsupportedContainmentError(containment, command);
    }
  }

  /// Applies the watchdog. A timeout is reported as [HungSessionException]
  /// and the session is closed so a wedged core cannot keep the host pinned.
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action().timeout(watchdogTimeout);
    } on TimeoutException {
      final classification = classifyExit(watchdogAfter: watchdogTimeout);
      await close();
      throw HungSessionException(classification);
    }
  }
}
