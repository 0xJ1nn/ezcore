// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:typed_data';

import '../adapters/adapters.dart';

/// Lifecycle state of an external emulator session.
enum ExternalSessionState { idle, running, paused, ended }

/// Thrown when an external emulator process ends unexpectedly while handling a
/// command. Mirrors `CoreSessionEndedException` using the shared
/// [ExitClassification] vocabulary from `lib/emu/exit_classification.dart`.
class ExternalSessionEndedException implements Exception {
  ExternalSessionEndedException(this.classification, {this.stderrTail = ''});

  final ExitClassification classification;
  final String stderrTail;

  @override
  String toString() => switch (classification.outcome) {
    SessionOutcome.crashed =>
      'The external emulator crashed (exit ${classification.exitCode}). '
          'ezCORE is fine; only this game session ended.',
    SessionOutcome.hung =>
      'The external emulator stopped responding and was stopped. '
          'ezCORE is fine; only this game session ended.',
    SessionOutcome.clean => 'The external emulator session ended.',
  };
}

/// Session backend for user-supplied external emulators (Azahar, Eden,
/// Proton/Wine, and custom manifest-driven adapters).
///
/// Kept completely independent of libretro FFI internals: external applications
/// run as supervised child processes with their own window/surface while sharing
/// ezCORE's exit classification and save-directory boundaries.
class ExternalSessionBackend {
  ExternalSessionBackend({required this.manager});

  final ExternalAdapterManager manager;

  ExternalSessionState _state = ExternalSessionState.idle;
  AdapterSession? _session;
  ExitClassification? _lastExit;
  String _lastStderrTail = '';
  Future<AdapterExit>? _exitFuture;

  ExternalSessionState get state => _state;
  ExitClassification? get lastExit => _lastExit;
  String get lastStderrTail => _lastStderrTail;
  bool get isActive =>
      _state == ExternalSessionState.running ||
      _state == ExternalSessionState.paused;

  /// Verifies readiness and starts a supervised external emulator session.
  Future<void> open({
    required String adapterId,
    required AdapterPlatform platform,
    required LaunchRequest request,
    void Function(AdapterExit)? onExit,
  }) async {
    if (isActive) {
      throw StateError('External session is already open');
    }
    _lastExit = null;
    _lastStderrTail = '';
    final session = await manager.launch(
      adapterId: adapterId,
      platform: platform,
      request: request,
      onExit: (exit) {
        _recordExit(exit);
        onExit?.call(exit);
      },
    );
    _session = session;
    _state = ExternalSessionState.running;
    _exitFuture = session.waitForExit().then((exit) {
      _recordExit(exit);
      return exit;
    });
  }

  Future<void> pause(bool value) async {
    await _guard((s) => s.pause(value));
    if (isActive) {
      _state = value
          ? ExternalSessionState.paused
          : ExternalSessionState.running;
    }
  }

  Future<void> sendInput(InputEvent event) =>
      _guard((s) => s.sendInput(event));

  Future<void> applyConfig(PerGameConfig config) =>
      _guard((s) => s.applyConfig(config));

  Future<Uint8List> saveState() => _guard((s) => s.saveState());

  Future<void> loadState(Uint8List bytes) => _guard((s) => s.loadState(bytes));

  Future<void> reset() => _guard((s) => s.reset());

  Future<void> close() async {
    final session = _session;
    if (session == null) return;
    await session.close();
    final exit = await waitForExit();
    _recordExit(exit);
  }

  Future<AdapterExit> waitForExit() async {
    final future = _exitFuture;
    if (future == null) {
      throw StateError('No external session has been opened');
    }
    final exit = await future;
    _recordExit(exit);
    return exit;
  }

  Future<T> _guard<T>(Future<T> Function(AdapterSession session) action) async {
    final session = _session;
    if (session == null) {
      throw StateError('No external session is open');
    }
    if (_state == ExternalSessionState.ended) {
      throw ExternalSessionEndedException(
        _lastExit ?? classifyExit(),
        stderrTail: _lastStderrTail,
      );
    }
    try {
      return await action(session);
    } catch (_) {
      final exit = await _pollExit();
      if (exit != null) {
        _recordExit(exit);
        throw ExternalSessionEndedException(
          exit.classification,
          stderrTail: exit.stderrTail,
        );
      }
      rethrow;
    }
  }

  Future<AdapterExit?> _pollExit() async {
    final future = _exitFuture;
    if (future == null) return null;
    try {
      return await future.timeout(const Duration(milliseconds: 250));
    } on TimeoutException {
      return null;
    }
  }

  void _recordExit(AdapterExit exit) {
    _lastExit ??= exit.classification;
    if (_lastStderrTail.isEmpty && exit.stderrTail.isNotEmpty) {
      _lastStderrTail = exit.stderrTail;
    }
    _state = ExternalSessionState.ended;
  }
}
