// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'descriptor.dart';

/// Output captured from running a version probe command.
class ProbeProcessResult {
  const ProbeProcessResult({
    required this.exitCode,
    required this.stdoutLines,
    this.stderrLines = const [],
  });

  final int exitCode;
  final List<String> stdoutLines;
  final List<String> stderrLines;
}

/// Runs a probe command and returns its exit code and output lines.
typedef ProbeRunner =
    Future<ProbeProcessResult> Function(String executable, List<String> args);

/// Default [ProbeRunner] backed by `Process.run`.
Future<ProbeProcessResult> defaultProbeRunner(
  String executable,
  List<String> args,
) async {
  final result = await Process.run(executable, args);
  final stdoutText = result.stdout is String
      ? result.stdout as String
      : utf8.decode(result.stdout as List<int>, allowMalformed: true);
  final stderrText = result.stderr is String
      ? result.stderr as String
      : utf8.decode(result.stderr as List<int>, allowMalformed: true);
  return ProbeProcessResult(
    exitCode: result.exitCode,
    stdoutLines: const LineSplitter().convert(stdoutText),
    stderrLines: const LineSplitter().convert(stderrText),
  );
}

/// Executes a version probe via [runner] and parses the result. Failures to
/// spawn the process return [AdapterStatus.unknown] rather than throwing.
Future<AdapterProbe> runVersionProbe({
  required String executablePath,
  required List<String> arguments,
  AdapterPlatform? platform,
  String? artifactSha256,
  String minVersion = '0.0.0',
  RegExp? versionPattern,
  ProbeRunner runner = defaultProbeRunner,
}) async {
  try {
    final result = await runner(executablePath, arguments);
    return parseProbeOutput(
      stdoutLines: result.stdoutLines,
      exitCode: result.exitCode,
      platform: platform,
      artifactSha256: artifactSha256,
      minVersion: minVersion,
      versionPattern: versionPattern,
    );
  } on ProcessException catch (e) {
    return AdapterProbe(
      version: null,
      platform: platform,
      status: AdapterStatus.unknown,
      artifactSha256: artifactSha256,
      notes: ['probe failed: ${e.message}'],
    );
  } on FileSystemException catch (e) {
    return AdapterProbe(
      version: null,
      platform: platform,
      status: AdapterStatus.unknown,
      artifactSha256: artifactSha256,
      notes: ['probe failed: ${e.message}'],
    );
  }
}

/// Parses an upstream build's version probe. Real output is untrusted text: a
/// malformed or non-zero-exit probe yields `unknown`, never a ready status.
AdapterProbe parseProbeOutput({
  required List<String> stdoutLines,
  required int exitCode,
  AdapterPlatform? platform,
  String? artifactSha256,
  String minVersion = '0.0.0',
  RegExp? versionPattern,
}) {
  if (exitCode != 0) {
    return AdapterProbe(
      version: null,
      platform: platform,
      status: AdapterStatus.unknown,
      artifactSha256: artifactSha256,
      notes: const ['probe exited non-zero'],
    );
  }
  var version = _findVersion(stdoutLines, versionPattern: versionPattern);
  final notes = <String>[];
  if (version == null) {
    notes.add('no version found in probe output');
    return AdapterProbe(
      version: null,
      platform: platform,
      status: AdapterStatus.unknown,
      artifactSha256: artifactSha256,
      notes: notes,
    );
  }
  // Normalise leading "v" from tags such as "v1.2.3".
  if (version.startsWith('v') || version.startsWith('V')) {
    version = version.substring(1);
  }
  if (!versionAtLeast(version, minVersion)) {
    notes.add('version $version is below minimum $minVersion');
    return AdapterProbe(
      version: version,
      platform: platform,
      status: AdapterStatus.unsupportedVersion,
      artifactSha256: artifactSha256,
      notes: notes,
    );
  }
  return AdapterProbe(
    version: version,
    platform: platform,
    status: AdapterStatus.ready,
    artifactSha256: artifactSha256,
    notes: notes,
  );
}

String? _findVersion(List<String> lines, {RegExp? versionPattern}) {
  // Prefer an explicit "version: x" token, then the configured or default
  // dotted numeric pattern.
  final labelled = RegExp(
    r'version\s*[:=]?\s*(v?\d+(?:\.\d+){1,3})',
    caseSensitive: false,
  );
  for (final line in lines) {
    final m = labelled.firstMatch(line);
    if (m != null) return m.group(1);
  }
  final any = versionPattern ?? RegExp(r'\bv?\d+(?:\.\d+){1,3}\b');
  for (final line in lines) {
    final m = any.firstMatch(line);
    if (m != null) return m.group(0);
  }
  return null;
}
