// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'adapter.dart';
import 'descriptor.dart';

/// The small slice of a child process the supervisor needs. Injecting it lets
/// contract tests drive a fake emulator in memory without launching a binary.
abstract interface class SupervisedProcess {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  void kill();
  void write(List<int> bytes);
  Future<void> closeStdin();
}

/// Real child process wrapper. The executable path is always user-supplied and
/// the argv comes from a declarative [CommandSpec]; this class never downloads
/// or bundles an emulator.
class RealProcess implements SupervisedProcess {
  RealProcess(this._process);
  final Process _process;

  @override
  Stream<List<int>> get stdout => _process.stdout;
  @override
  Stream<List<int>> get stderr => _process.stderr;
  @override
  Future<int> get exitCode => _process.exitCode;
  @override
  void kill() => _process.kill(ProcessSignal.sigkill);
  @override
  void write(List<int> bytes) => _process.stdin.add(bytes);
  @override
  Future<void> closeStdin() => _process.stdin.close();

  static Future<RealProcess> start(String executable, List<String> args) =>
      Process.start(executable, args).then(RealProcess.new);
}

/// Minimal newline-delimited JSON control plane for supervised external
/// adapter sessions. Each command is serialised and bounded by [watchdog].
class SupervisedAdapterSession implements AdapterSession {
  SupervisedAdapterSession({
    required this.process,
    this.watchdog = const Duration(seconds: 10),
  }) {
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onLine, onError: _failPending, onDone: _failPending);
    _stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) {
          _stderr.add(line);
          if (_stderr.length > 64) _stderr.removeAt(0);
        })
        .catchError((_) {});
  }

  final SupervisedProcess process;
  final Duration watchdog;

  Completer<Map<String, dynamic>>? _pending;
  Future<void> _queue = Future.value();
  final List<String> _stderr = [];
  late final Future<void> _stderrDone;
  Duration? _watchdogAfter;
  Future<AdapterExit>? _exitFuture;

  void _onLine(String line) {
    final pending = _pending;
    if (pending == null) return;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('not an object');
      }
      _pending = null;
      pending.complete(decoded);
    } catch (_) {
      _pending = null;
      pending.completeError(FormatException('bad response: $line'));
    }
  }

  void _failPending([Object? _]) {
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    pending.completeError(StateError('emulator process ended'));
  }

  Future<Map<String, dynamic>> _call(Map<String, dynamic> request) {
    final run = _queue.then((_) => _send(request));
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<Map<String, dynamic>> _send(Map<String, dynamic> request) async {
    final line = '${jsonEncode(request)}\n';
    final completer = Completer<Map<String, dynamic>>();
    _pending = completer;
    process.write(utf8.encode(line));
    try {
      final response = await completer.future.timeout(watchdog);
      if (response['ok'] != true) {
        throw StateError(response['error']?.toString() ?? 'command failed');
      }
      return response;
    } on TimeoutException {
      _watchdogAfter = watchdog;
      _pending = null;
      process.kill();
      throw StateError(
        'emulator stopped responding (watchdog ${watchdog.inMilliseconds}ms)',
      );
    }
  }

  @override
  Future<void> pause(bool value) => _call({'op': 'pause', 'value': value});

  @override
  Future<void> sendInput(InputEvent event) => _call({
    'op': 'input',
    'port': event.port,
    'button': event.button.name,
    'pressed': event.pressed,
    if (event.analogX != null) 'x': event.analogX,
    if (event.analogY != null) 'y': event.analogY,
  });

  @override
  Future<void> applyConfig(PerGameConfig config) => _call({
    'op': 'config',
    'fullscreen': config.fullscreen,
    'renderScale': config.renderScale,
    'shader': config.shaderPath,
    'options': config.options,
  });

  @override
  Future<Uint8List> saveState() async {
    final response = await _call({'op': 'saveState'});
    final encoded = response['data'] as String?;
    if (encoded == null) throw StateError('saveState returned no data');
    return base64.decode(encoded);
  }

  @override
  Future<void> loadState(Uint8List bytes) =>
      _call({'op': 'loadState', 'data': base64.encode(bytes)});

  @override
  Future<void> reset() => _call({'op': 'reset'});

  @override
  Future<void> close() async {
    try {
      await _call({'op': 'close'}).timeout(const Duration(seconds: 5));
    } catch (_) {
      // A build that cannot close cleanly is stopped when stdin closes below.
    }
    await process.closeStdin();
  }

  @override
  Future<AdapterExit> waitForExit() => _exitFuture ??= _awaitExit();

  Future<AdapterExit> _awaitExit() async {
    final code = await process.exitCode;
    await _stderrDone.timeout(
      const Duration(milliseconds: 20),
      onTimeout: () {},
    );
    final classification = classifyExit(
      exitCode: code,
      watchdogAfter: _watchdogAfter,
    );
    return AdapterExit.fromClassification(
      classification,
      stderrTail: _stderr.join('\n'),
    );
  }
}
