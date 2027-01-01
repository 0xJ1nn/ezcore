// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:convert';

import 'package:ezcore/adapters/adapters.dart';

/// In-memory fake emulator process for adapter contract tests.
///
/// No external binary is launched and no game, firmware, or key files are read.
class FakeProcess implements SupervisedProcess {
  FakeProcess({
    this.failCommands = const {},
    this.hangCommands = const {},
    this.crashOnCommands = const {},
    this.crashExitCode = -11,
    this.stderrLines = const [],
  });

  final Set<String> failCommands;
  final Set<String> hangCommands;
  final Set<String> crashOnCommands;
  final int crashExitCode;
  final List<String> stderrLines;

  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _exit = Completer<int>();

  final List<List<String>> launches = [];
  final List<Map<String, dynamic>> requests = [];

  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  Future<int> get exitCode => _exit.future;

  void emitStderr(String line) {
    if (!_stderr.isClosed) {
      _stderr.add(utf8.encode('$line\n'));
    }
  }

  void simulateCrash([int? code]) {
    for (final line in stderrLines) {
      emitStderr(line);
    }
    if (!_exit.isCompleted) _exit.complete(code ?? crashExitCode);
    _stdout.close().catchError((_) {});
    _stderr.close().catchError((_) {});
  }

  @override
  void write(List<int> bytes) {
    final line = utf8.decode(bytes).trim();
    if (line.isEmpty) return;
    final request = jsonDecode(line) as Map<String, dynamic>;
    requests.add(request);
    final op = request['op'] as String;
    if (hangCommands.contains(op)) {
      return;
    }
    if (crashOnCommands.contains(op)) {
      simulateCrash();
      return;
    }
    late final Map<String, dynamic> response;
    if (failCommands.contains(op)) {
      response = {'ok': false, 'error': 'fake failure: $op'};
    } else if (op == 'saveState') {
      response = {'ok': true, 'data': base64.encode(utf8.encode('fake-state'))};
    } else if (op == 'close') {
      response = {'ok': true};
      if (!_exit.isCompleted) _exit.complete(0);
    } else {
      response = {'ok': true};
    }
    _stdout.add(utf8.encode('${jsonEncode(response)}\n'));
  }

  @override
  void kill() {
    if (!_exit.isCompleted) _exit.complete(-9);
    _stdout.close().catchError((_) {});
    _stderr.close().catchError((_) {});
  }

  @override
  Future<void> closeStdin() async {
    if (!_exit.isCompleted) _exit.complete(0);
    _stdout.close().catchError((_) {});
    _stderr.close().catchError((_) {});
  }

  Future<SupervisedProcess> starter(String executable, List<String> args) async {
    launches.add([executable, ...args]);
    for (final line in stderrLines) {
      emitStderr(line);
    }
    return this;
  }
}

/// In-memory fake version probe runner.
class FakeProbeRunner {
  FakeProbeRunner(this.responses);

  final Map<String, ProbeProcessResult> responses;
  final List<List<String>> calls = [];

  Future<ProbeProcessResult> call(String executable, List<String> args) async {
    calls.add([executable, ...args]);
    return responses[executable] ??
        const ProbeProcessResult(exitCode: 1, stdoutLines: [], stderrLines: []);
  }
}
