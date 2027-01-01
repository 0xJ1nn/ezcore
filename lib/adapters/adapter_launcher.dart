// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'adapter.dart';
import 'descriptor.dart';
import 'external_adapter.dart';
import 'probe.dart';
import 'process_adapter.dart';
import 'readiness.dart';
import 'registry.dart';

/// Machine-readable readiness finding categories for UI and diagnostics.
enum ReadinessIssueKind {
  missingExecutable,
  unsupportedPlatform,
  experimentalPlatform,
  unverifiedVersion,
  unsupportedVersion,
  missingUserFiles,
}

/// User-supplied paths for one external adapter.
///
/// Paths are checked for existence only; ezCORE never reads, copies, or logs
/// firmware or key bytes.
class ExternalAdapterConfig {
  const ExternalAdapterConfig({
    this.executablePath,
    this.userFilePaths = const {},
    this.systemDir,
    this.saveDir,
    this.configDir,
  });

  /// Absolute path to the user-installed upstream emulator executable.
  final String? executablePath;

  /// User-supplied file or directory paths keyed by requirement category
  /// (for example, `firmware` or `keys`).
  final Map<String, String> userFilePaths;

  final String? systemDir;
  final String? saveDir;
  final String? configDir;
}

/// Structured readiness report for an external adapter on a given platform.
class AdapterReadinessReport {
  const AdapterReadinessReport({
    required this.descriptor,
    required this.platform,
    required this.readiness,
    this.executablePath,
    this.probe,
    this.issues = const {},
  });

  final AdapterDescriptor descriptor;
  final AdapterPlatform platform;
  final AdapterReadiness readiness;
  final String? executablePath;
  final AdapterProbe? probe;
  final Set<ReadinessIssueKind> issues;

  bool get ok => readiness.ok && !hasBlockingIssue;

  bool get hasBlockingIssue =>
      issues.any((i) => i != ReadinessIssueKind.experimentalPlatform);

  bool get isExperimental =>
      issues.contains(ReadinessIssueKind.experimentalPlatform);

  List<String> get missingUserFiles => readiness.missing;
  List<String> get warnings => readiness.warnings;
}

/// Thrown when launching an external adapter whose readiness check failed.
class ExternalAdapterNotReadyException implements Exception {
  ExternalAdapterNotReadyException(this.report);

  final AdapterReadinessReport report;

  @override
  String toString() {
    final details = <String>[
      if (report.issues.contains(ReadinessIssueKind.missingExecutable))
        'no executable installed',
      if (report.issues.contains(ReadinessIssueKind.unsupportedPlatform))
        'unsupported platform (${report.platform.name})',
      if (report.issues.contains(ReadinessIssueKind.unsupportedVersion))
        'unsupported version (${report.probe?.version ?? 'unknown'})',
      if (report.issues.contains(ReadinessIssueKind.unverifiedVersion))
        'could not verify executable version',
      if (report.missingUserFiles.isNotEmpty)
        'missing user files: ${report.missingUserFiles.join(', ')}',
    ];
    final suffix = details.isEmpty ? 'readiness check failed' : details.join('; ');
    return '${report.descriptor.name} is not ready: $suffix';
  }
}

bool _defaultPathExists(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

/// Coordinates [AdapterRegistry], user-supplied executable and firmware/key
/// configurations, version probing, readiness reporting, and supervised launch.
class ExternalAdapterManager {
  ExternalAdapterManager({
    required this.registry,
    bool Function(String path)? pathExists,
  }) : _pathExists = pathExists ?? _defaultPathExists;

  final AdapterRegistry registry;
  final bool Function(String path) _pathExists;
  final Map<String, ExternalAdapterConfig> _configs = {};

  /// Registers a custom adapter instance.
  void registerAdapter(EmulatorAdapter adapter) => registry.register(adapter);

  /// Parses and registers a custom external adapter declaratively from a JSON
  /// manifest string so new external emulators can be added without modifying
  /// core application code.
  ExternalAdapter registerAdapterJson(
    String jsonSource, {
    ProcessStarter processStarter = RealProcess.start,
    ProbeRunner probeRunner = defaultProbeRunner,
    Duration watchdog = const Duration(seconds: 10),
  }) {
    final decoded = jsonDecode(jsonSource);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Adapter manifest JSON must be an object');
    }
    return registerAdapterMap(
      decoded,
      processStarter: processStarter,
      probeRunner: probeRunner,
      watchdog: watchdog,
    );
  }

  /// Parses and registers a custom external adapter from a decoded JSON map.
  ExternalAdapter registerAdapterMap(
    Map<String, dynamic> manifest, {
    ProcessStarter processStarter = RealProcess.start,
    ProbeRunner probeRunner = defaultProbeRunner,
    Duration watchdog = const Duration(seconds: 10),
  }) {
    final adapter = ExternalAdapter.fromManifestJson(
      manifest,
      processStarter: processStarter,
      probeRunner: probeRunner,
      executableExists: _pathExists,
      watchdog: watchdog,
    );
    registry.register(adapter);
    return adapter;
  }

  /// Records user-supplied paths for [adapterId].
  void configure(String adapterId, ExternalAdapterConfig config) {
    _configs[adapterId] = config;
  }

  ExternalAdapterConfig? configFor(String adapterId) => _configs[adapterId];

  void removeConfig(String adapterId) => _configs.remove(adapterId);

  /// Inspects readiness for [adapterId] on [platform]: checks platform
  /// support, user-file existence (by category only), executable presence, and
  /// upstream version probe.
  Future<AdapterReadinessReport> inspect(
    String adapterId, {
    required AdapterPlatform platform,
  }) async {
    final adapter = registry.byId(adapterId);
    if (adapter == null) {
      throw ArgumentError.value(adapterId, 'adapterId', 'Unknown adapter');
    }
    final (report, _) = await _evaluate(adapter, platform: platform);
    return report;
  }

  /// Returns readiness reports for every candidate adapter matching [fileName].
  Future<List<AdapterReadinessReport>> inspectForContent(
    String fileName, {
    required AdapterPlatform platform,
  }) async {
    final reports = <AdapterReadinessReport>[];
    for (final adapter in registry.candidatesFor(fileName)) {
      final (report, _) = await _evaluate(adapter, platform: platform);
      reports.add(report);
    }
    return reports;
  }

  /// Resolves the first candidate adapter for [fileName] that passes all
  /// readiness and version checks on [platform].
  Future<EmulatorAdapter?> resolveReady({
    required String fileName,
    required AdapterPlatform platform,
  }) async {
    for (final adapter in registry.candidatesFor(fileName)) {
      final (report, _) = await _evaluate(adapter, platform: platform);
      if (report.ok) return adapter;
    }
    return null;
  }

  /// Verifies readiness and launches a supervised session for [adapterId].
  ///
  /// Throws [ExternalAdapterNotReadyException] if any blocking issue is found.
  Future<AdapterSession> launch({
    required String adapterId,
    required AdapterPlatform platform,
    required LaunchRequest request,
    void Function(AdapterExit)? onExit,
  }) async {
    final adapter = registry.byId(adapterId);
    if (adapter == null) {
      throw ArgumentError.value(adapterId, 'adapterId', 'Unknown adapter');
    }
    final (report, install) = await _evaluate(adapter, platform: platform);
    if (!report.ok || install == null) {
      throw ExternalAdapterNotReadyException(report);
    }
    return adapter.launch(install: install, request: request, onExit: onExit);
  }

  Map<String, bool> _presenceFor(ExternalAdapterConfig? config) {
    if (config == null) return const {};
    final presence = <String, bool>{};
    for (final entry in config.userFilePaths.entries) {
      final path = entry.value.trim();
      presence[entry.key] = path.isNotEmpty && _pathExists(path);
    }
    return presence;
  }

  Future<(AdapterReadinessReport, AdapterInstallation?)> _evaluate(
    EmulatorAdapter adapter, {
    required AdapterPlatform platform,
  }) async {
    final descriptor = adapter.descriptor;
    final config = _configs[descriptor.id];
    final presence = _presenceFor(config);
    final issues = <ReadinessIssueKind>{};

    final support = descriptor.platforms[platform] ?? AdapterSupport.unsupported;
    if (support == AdapterSupport.unsupported) {
      issues.add(ReadinessIssueKind.unsupportedPlatform);
    } else if (support == AdapterSupport.experimental) {
      issues.add(ReadinessIssueKind.experimentalPlatform);
    }

    final exePath = config?.executablePath?.trim();
    final hasExe = exePath != null && exePath.isNotEmpty && _pathExists(exePath);

    if (!hasExe) {
      issues.add(ReadinessIssueKind.missingExecutable);
      final base = checkReadiness(
        descriptor: descriptor,
        platform: platform,
        userFilePresence: presence,
      );
      if (base.missing.isNotEmpty) {
        issues.add(ReadinessIssueKind.missingUserFiles);
      }
      final warnings = <String>[
        ...base.warnings,
        if (exePath == null || exePath.isEmpty)
          'no user-supplied executable configured'
        else
          'configured executable was not found',
      ];
      return (
        AdapterReadinessReport(
          descriptor: descriptor,
          platform: platform,
          executablePath: exePath,
          readiness: AdapterReadiness(
            ok: false,
            missing: base.missing,
            warnings: warnings,
          ),
          issues: Set.unmodifiable(issues),
        ),
        null,
      );
    }

    AdapterInstallation? install;
    if (adapter is ExternalAdapter) {
      install = adapter.createInstallation(exePath, platform: platform);
    } else {
      final discovered = await adapter.discover(
        platform: platform,
        userPaths: [exePath],
      );
      if (discovered.isNotEmpty) install = discovered.first;
    }

    if (install == null) {
      issues.add(ReadinessIssueKind.missingExecutable);
      final base = checkReadiness(
        descriptor: descriptor,
        platform: platform,
        userFilePresence: presence,
      );
      if (base.missing.isNotEmpty) {
        issues.add(ReadinessIssueKind.missingUserFiles);
      }
      return (
        AdapterReadinessReport(
          descriptor: descriptor,
          platform: platform,
          executablePath: exePath,
          readiness: AdapterReadiness(
            ok: false,
            missing: base.missing,
            warnings: [...base.warnings, 'executable could not be resolved'],
          ),
          issues: Set.unmodifiable(issues),
        ),
        null,
      );
    }

    final probe = await install.probe();
    if (probe.status == AdapterStatus.unsupportedVersion) {
      issues.add(ReadinessIssueKind.unsupportedVersion);
    } else if (probe.status == AdapterStatus.unknown) {
      issues.add(ReadinessIssueKind.unverifiedVersion);
    }

    final readiness = await adapter.readiness(
      install: install,
      platform: platform,
      userFilePresence: presence,
    );
    if (readiness.missing.isNotEmpty) {
      issues.add(ReadinessIssueKind.missingUserFiles);
    }

    final combinedWarnings = <String>[
      ...readiness.warnings,
      for (final note in probe.notes)
        if (!readiness.warnings.contains(note)) note,
    ];
    final ok = readiness.ok && probe.status == AdapterStatus.ready;

    return (
      AdapterReadinessReport(
        descriptor: descriptor,
        platform: platform,
        executablePath: exePath,
        probe: probe,
        readiness: AdapterReadiness(
          ok: ok,
          missing: readiness.missing,
          warnings: combinedWarnings,
        ),
        issues: Set.unmodifiable(issues),
      ),
      install,
    );
  }
}
