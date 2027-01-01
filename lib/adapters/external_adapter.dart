// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async' show unawaited;
import 'dart:io';

import 'adapter.dart';
import 'descriptor.dart';
import 'probe.dart';
import 'process_adapter.dart';
import 'readiness.dart';

/// Function that starts a supervised child process.
typedef ProcessStarter =
    Future<SupervisedProcess> Function(String executable, List<String> args);

/// Default check for whether a candidate executable exists on disk without
/// reading its contents.
bool _defaultExecutableExists(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  return type == FileSystemEntityType.file || type == FileSystemEntityType.link;
}

/// A generic external emulator adapter. Concrete adapters are declarative
/// descriptors and command specs; this class owns discovery, probing,
/// readiness checks, and supervised launch.
class ExternalAdapter implements EmulatorAdapter {
  ExternalAdapter({
    required this.descriptor,
    required this.commandSpec,
    required this.probeArguments,
    required this.versionPattern,
    this.processStarter = RealProcess.start,
    this.probeRunner = defaultProbeRunner,
    this.executableExists = _defaultExecutableExists,
    this.watchdog = const Duration(seconds: 10),
  });

  /// Constructs an [ExternalAdapter] from a JSON manifest map.
  ///
  /// Throws [FormatException] when the descriptor or command spec is invalid.
  factory ExternalAdapter.fromManifestJson(
    Map<String, dynamic> json, {
    ProcessStarter processStarter = RealProcess.start,
    ProbeRunner probeRunner = defaultProbeRunner,
    bool Function(String path) executableExists = _defaultExecutableExists,
    Duration watchdog = const Duration(seconds: 10),
  }) {
    final descriptor = AdapterDescriptor.fromJson(json);
    final errors = descriptor.validate();
    if (errors.isNotEmpty) {
      throw FormatException(
        'Invalid adapter manifest "${descriptor.id}": ${errors.join('; ')}',
      );
    }

    final rawCommand = json['command'];
    final commandSpec = rawCommand is Map<String, dynamic>
        ? CommandSpec.fromJson(rawCommand)
        : const CommandSpec(tokens: ['{content}']);

    var probeArgs = const ['--version'];
    var versionPattern = RegExp(r'v?\d+(?:\.\d+){1,3}');
    final rawProbe = json['probe'];
    if (rawProbe is Map<String, dynamic>) {
      final rawArgs = rawProbe['arguments'];
      if (rawArgs is List) {
        probeArgs = [
          for (final arg in rawArgs)
            if (arg is String)
              arg
            else
              throw const FormatException(
                'probe.arguments entries must be strings',
              ),
        ];
      }
      final rawPattern = rawProbe['version_pattern'];
      if (rawPattern is String && rawPattern.isNotEmpty) {
        versionPattern = RegExp(rawPattern);
      }
    }

    return ExternalAdapter(
      descriptor: descriptor,
      commandSpec: commandSpec,
      probeArguments: probeArgs,
      versionPattern: versionPattern,
      processStarter: processStarter,
      probeRunner: probeRunner,
      executableExists: executableExists,
      watchdog: watchdog,
    );
  }

  @override
  final AdapterDescriptor descriptor;
  final CommandSpec commandSpec;
  final List<String> probeArguments;
  final RegExp versionPattern;
  final ProcessStarter processStarter;
  final ProbeRunner probeRunner;
  final bool Function(String path) executableExists;
  final Duration watchdog;

  /// Creates an [AdapterInstallation] handle for a known user-supplied path.
  AdapterInstallation createInstallation(
    String executablePath, {
    AdapterPlatform? platform,
  }) => _ExternalInstallation(
    executablePath: executablePath,
    platform: platform,
    probeArguments: probeArguments,
    minVersion: descriptor.minUpstreamVersion ?? '0.0.0',
    versionPattern: versionPattern,
    probeRunner: probeRunner,
  );

  @override
  Future<List<AdapterInstallation>> discover({
    required AdapterPlatform platform,
    required List<String> userPaths,
  }) async {
    final found = <AdapterInstallation>[];
    for (final path in userPaths) {
      if (path.isEmpty) continue;
      if (executableExists(path)) {
        found.add(createInstallation(path, platform: platform));
      }
    }
    return found;
  }

  @override
  Future<AdapterReadiness> readiness({
    required AdapterInstallation install,
    required AdapterPlatform platform,
    required Map<String, bool> userFilePresence,
  }) async {
    final base = checkReadiness(
      descriptor: descriptor,
      platform: platform,
      userFilePresence: userFilePresence,
    );
    final warnings = List<String>.from(base.warnings);
    var versionOk = true;
    final version = install.version;
    if (version == null) {
      versionOk = false;
      warnings.add('upstream version not verified by probe');
    } else if (descriptor.minUpstreamVersion != null &&
        !versionAtLeast(version, descriptor.minUpstreamVersion!)) {
      versionOk = false;
      warnings.add(
        'version $version is below minimum ${descriptor.minUpstreamVersion}',
      );
    }
    return AdapterReadiness(
      ok: base.ok && versionOk,
      missing: base.missing,
      warnings: warnings,
    );
  }

  @override
  Future<AdapterSession> launch({
    required AdapterInstallation install,
    required LaunchRequest request,
    void Function(AdapterExit)? onExit,
  }) async {
    final argv = buildCommand(
      spec: commandSpec,
      executable: install.executablePath,
      request: request,
    );
    final process = await processStarter(argv.first, argv.sublist(1));
    final session = SupervisedAdapterSession(
      process: process,
      watchdog: watchdog,
    );
    if (onExit != null) {
      unawaited(session.waitForExit().then(onExit, onError: (_) {}));
    }
    return session;
  }
}

class _ExternalInstallation implements AdapterInstallation {
  _ExternalInstallation({
    required this.executablePath,
    required this.platform,
    required this.probeArguments,
    required this.minVersion,
    required this.versionPattern,
    required this.probeRunner,
  });

  @override
  final String executablePath;

  final AdapterPlatform? platform;
  final List<String> probeArguments;
  final String minVersion;
  final RegExp versionPattern;
  final ProbeRunner probeRunner;

  String? _version;

  @override
  String? get version => _version;

  @override
  Future<AdapterProbe> probe() async {
    final result = await runVersionProbe(
      executablePath: executablePath,
      arguments: probeArguments,
      platform: platform,
      minVersion: minVersion,
      versionPattern: versionPattern,
      runner: probeRunner,
    );
    _version = result.version;
    return result;
  }
}
