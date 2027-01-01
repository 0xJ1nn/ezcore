// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import '../adapters/adapters.dart';

/// Maps the current operating system to an [AdapterPlatform].
AdapterPlatform currentAdapterPlatform() {
  if (Platform.isWindows) return AdapterPlatform.windows;
  if (Platform.isMacOS) return AdapterPlatform.macos;
  if (Platform.isAndroid) return AdapterPlatform.android;
  if (Platform.isIOS) return AdapterPlatform.ios;
  return AdapterPlatform.linux;
}

/// Human-readable display name for an [AdapterPlatform].
String adapterPlatformLabel(AdapterPlatform platform) => switch (platform) {
  AdapterPlatform.windows => 'Windows',
  AdapterPlatform.linux => 'Linux',
  AdapterPlatform.macos => 'macOS',
  AdapterPlatform.android => 'Android',
  AdapterPlatform.ios => 'iOS',
};

/// User-facing category label for a user-supplied file requirement.
String userFileCategoryLabel(String category) {
  final trimmed = category.trim();
  if (trimmed.isEmpty) return 'Required file';
  return switch (trimmed.toLowerCase()) {
    'firmware' => 'Firmware',
    'keys' => 'Keys',
    'bios' => 'BIOS',
    _ => '${trimmed[0].toUpperCase()}${trimmed.substring(1)}',
  };
}

/// Persisted user configuration for a single external emulator runner.
///
/// Stores user-supplied paths and toggle state only. ezCORE never reads,
/// copies, or logs firmware or key file contents.
class StoredExternalRunnerConfig {
  const StoredExternalRunnerConfig({
    this.executablePath,
    this.userFilePaths = const {},
    this.enabled = true,
    this.systemDir,
    this.saveDir,
    this.configDir,
  });

  factory StoredExternalRunnerConfig.fromJson(Map<String, dynamic> json) {
    final exeRaw = json['executablePath'];
    final exe = exeRaw is String && exeRaw.trim().isNotEmpty
        ? exeRaw.trim()
        : null;

    final userFiles = <String, String>{};
    final rawFiles = json['userFilePaths'];
    if (rawFiles is Map) {
      for (final entry in rawFiles.entries) {
        if (entry.key is String && entry.value is String) {
          final k = (entry.key as String).trim();
          final v = (entry.value as String).trim();
          if (k.isNotEmpty && v.isNotEmpty) userFiles[k] = v;
        }
      }
    }

    String? optString(String key) {
      final raw = json[key];
      return raw is String && raw.trim().isNotEmpty ? raw.trim() : null;
    }

    return StoredExternalRunnerConfig(
      executablePath: exe,
      userFilePaths: Map.unmodifiable(userFiles),
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      systemDir: optString('systemDir'),
      saveDir: optString('saveDir'),
      configDir: optString('configDir'),
    );
  }

  final String? executablePath;
  final Map<String, String> userFilePaths;
  final bool enabled;
  final String? systemDir;
  final String? saveDir;
  final String? configDir;

  String? pathForCategory(String category) => userFilePaths[category];

  bool get hasExecutable =>
      executablePath != null && executablePath!.trim().isNotEmpty;

  bool get isDefault =>
      !hasExecutable &&
      userFilePaths.isEmpty &&
      enabled &&
      systemDir == null &&
      saveDir == null &&
      configDir == null;

  ExternalAdapterConfig toAdapterConfig() => ExternalAdapterConfig(
    executablePath: executablePath,
    userFilePaths: userFilePaths,
    systemDir: systemDir,
    saveDir: saveDir,
    configDir: configDir,
  );

  StoredExternalRunnerConfig copyWith({
    String? executablePath,
    bool clearExecutablePath = false,
    Map<String, String>? userFilePaths,
    bool? enabled,
    String? systemDir,
    String? saveDir,
    String? configDir,
  }) => StoredExternalRunnerConfig(
    executablePath: clearExecutablePath
        ? null
        : (executablePath ?? this.executablePath),
    userFilePaths: userFilePaths != null
        ? Map.unmodifiable(userFilePaths)
        : this.userFilePaths,
    enabled: enabled ?? this.enabled,
    systemDir: systemDir ?? this.systemDir,
    saveDir: saveDir ?? this.saveDir,
    configDir: configDir ?? this.configDir,
  );

  Map<String, dynamic> toJson() {
    final sortedFiles = <String, String>{};
    final keys = userFilePaths.keys.toList()..sort();
    for (final k in keys) {
      final v = userFilePaths[k]?.trim() ?? '';
      if (v.isNotEmpty) sortedFiles[k] = v;
    }
    return {
      if (hasExecutable) 'executablePath': executablePath!.trim(),
      if (sortedFiles.isNotEmpty) 'userFilePaths': sortedFiles,
      'enabled': enabled,
      if (systemDir != null && systemDir!.trim().isNotEmpty)
        'systemDir': systemDir!.trim(),
      if (saveDir != null && saveDir!.trim().isNotEmpty)
        'saveDir': saveDir!.trim(),
      if (configDir != null && configDir!.trim().isNotEmpty)
        'configDir': configDir!.trim(),
    };
  }
}

/// Plain-language readiness summary derived from an [AdapterReadinessReport].
class AdapterReadinessSummary {
  const AdapterReadinessSummary({
    required this.ready,
    required this.headline,
    required this.details,
    this.experimentalNotice,
  });

  final bool ready;
  final String headline;
  final List<String> details;
  final String? experimentalNotice;
}

/// Translates an [AdapterReadinessReport] into concise, plain-language copy for
/// both Settings and the launch dialog.
AdapterReadinessSummary describeAdapterReadiness(
  AdapterReadinessReport report,
) {
  final platformName = adapterPlatformLabel(report.platform);
  final descriptor = report.descriptor;
  final experimentalNotice = report.isExperimental
      ? 'Experimental on $platformName.'
      : null;

  if (report.ok) {
    final version = report.probe?.version;
    final headline = version != null && version.isNotEmpty
        ? 'Ready (v$version)'
        : 'Ready';
    return AdapterReadinessSummary(
      ready: true,
      headline: headline,
      details: const [],
      experimentalNotice: experimentalNotice,
    );
  }

  final details = <String>[];
  if (report.issues.contains(ReadinessIssueKind.unsupportedPlatform)) {
    final reason =
        descriptor.platformReasons[report.platform] ??
        'This external runner is not supported on $platformName.';
    details.add('Not supported on $platformName: $reason');
  }

  if (report.issues.contains(ReadinessIssueKind.missingExecutable)) {
    final configured = report.executablePath?.trim() ?? '';
    details.add(
      configured.isEmpty
          ? 'Missing executable — choose your local ${descriptor.name} build.'
          : 'Configured executable was not found on this device.',
    );
  }

  if (report.issues.contains(ReadinessIssueKind.unsupportedVersion)) {
    final found = report.probe?.version ?? 'unknown';
    final min = descriptor.minUpstreamVersion;
    details.add(
      min != null
          ? 'Unsupported version (found $found, requires $min or newer).'
          : 'Unsupported version (found $found).',
    );
  } else if (report.issues.contains(ReadinessIssueKind.unverifiedVersion)) {
    details.add(
      'Could not verify the ${descriptor.name} executable version.',
    );
  }

  if (report.missingUserFiles.isNotEmpty) {
    final categories = report.missingUserFiles.join(', ');
    details.add('Missing user-supplied files: $categories.');
  }

  final String headline;
  if (report.issues.contains(ReadinessIssueKind.unsupportedPlatform)) {
    headline = 'Not supported on $platformName';
  } else if (report.issues.contains(ReadinessIssueKind.missingExecutable)) {
    headline = 'Missing executable';
  } else if (report.issues.contains(ReadinessIssueKind.unsupportedVersion)) {
    headline = 'Unsupported version';
  } else if (report.issues.contains(ReadinessIssueKind.unverifiedVersion)) {
    headline = 'Version unverified';
  } else if (report.missingUserFiles.isNotEmpty) {
    headline = 'Missing user-supplied files';
  } else {
    headline = 'Setup needed';
  }

  return AdapterReadinessSummary(
    ready: false,
    headline: headline,
    details: details,
    experimentalNotice: experimentalNotice,
  );
}

/// Manages built-in and custom external emulator adapters together with their
/// user-supplied configuration persisted in `AppState.settings`.
class ExternalRunnerStore {
  ExternalRunnerStore({
    ExternalAdapterManager? manager,
    ProcessStarter processStarter = RealProcess.start,
    ProbeRunner probeRunner = defaultProbeRunner,
    bool Function(String path)? pathExists,
    this.watchdog = const Duration(seconds: 10),
    AdapterPlatform? platform,
  }) : _processStarter = processStarter,
       _probeRunner = probeRunner,
       platform = platform ?? currentAdapterPlatform(),
       manager =
           manager ??
           ExternalAdapterManager(
             registry: AdapterRegistry.withBuiltIns(
               processStarter: processStarter,
               probeRunner: probeRunner,
             ),
             pathExists: pathExists,
           );

  /// Settings key storing per-adapter user paths and enabled flags.
  static const runnerConfigsKey = 'externalRunners';

  /// Settings key storing user-registered custom JSON adapter manifests.
  static const customAdaptersKey = 'customExternalAdapters';

  /// Built-in adapter identifiers that cannot be overwritten or deleted.
  static const builtInIds = <String>{'azahar', 'eden', 'proton', 'wine'};

  final ExternalAdapterManager manager;
  final AdapterPlatform platform;
  final ProcessStarter _processStarter;
  final ProbeRunner _probeRunner;
  final Duration watchdog;

  final Map<String, StoredExternalRunnerConfig> _configs = {};
  final Map<String, Map<String, dynamic>> _customManifests = {};
  final List<String> _loadWarnings = [];

  List<EmulatorAdapter> get adapters => manager.registry.adapters;
  List<AdapterDescriptor> get descriptors => [
    for (final a in adapters) a.descriptor,
  ];
  List<String> get loadWarnings => List.unmodifiable(_loadWarnings);
  Map<String, Map<String, dynamic>> get customManifests =>
      Map.unmodifiable(_customManifests);

  bool isBuiltIn(String adapterId) => builtInIds.contains(adapterId);
  bool isCustom(String adapterId) => _customManifests.containsKey(adapterId);

  StoredExternalRunnerConfig configFor(String adapterId) =>
      _configs[adapterId] ?? const StoredExternalRunnerConfig();

  bool isEnabled(String adapterId) => configFor(adapterId).enabled;

  /// True when at least one enabled adapter for [system] has an executable path
  /// configured on this platform.
  bool hasConfiguredSystem(String system) {
    final norm = _normalizeSystem(system);
    for (final adapter in adapters) {
      final desc = adapter.descriptor;
      if (_normalizeSystem(desc.system) != norm) continue;
      if (!desc.supports(platform)) continue;
      final cfg = configFor(desc.id);
      if (cfg.enabled && cfg.hasExecutable) return true;
    }
    return false;
  }

  /// Descriptors whose extensions may be imported by [ContentImporter].
  ///
  /// Windows PC runners are included only when the user has configured an
  /// executable, so general folder scans do not pull in unrelated `.exe` files.
  List<AdapterDescriptor> importableDescriptors() {
    final out = <AdapterDescriptor>[];
    for (final adapter in adapters) {
      final desc = adapter.descriptor;
      if (desc.delivery == DeliveryMode.absent) continue;
      if (!isEnabled(desc.id)) continue;
      if (_normalizeSystem(desc.system) == 'windows' &&
          !configFor(desc.id).hasExecutable) {
        continue;
      }
      out.add(desc);
    }
    return out;
  }

  /// Synchronizes custom adapters and user paths from a persisted settings map.
  void loadFromSettings(Map<String, dynamic> settings) {
    _loadWarnings.clear();

    // Unregister any previously loaded custom adapters before reloading.
    for (final id in _customManifests.keys.toList()) {
      manager.removeConfig(id);
      manager.registry.unregister(id);
    }
    _customManifests.clear();
    for (final id in _configs.keys.toList()) {
      manager.removeConfig(id);
    }
    _configs.clear();

    final rawCustom = settings[customAdaptersKey];
    if (rawCustom is Map) {
      for (final entry in rawCustom.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        final map = Map<String, dynamic>.from(entry.value as Map);
        final id = map['id'] as String? ?? '';
        if (builtInIds.contains(id)) continue;
        try {
          final adapter = manager.registerAdapterMap(
            map,
            processStarter: _processStarter,
            probeRunner: _probeRunner,
            watchdog: watchdog,
          );
          _customManifests[adapter.descriptor.id] = map;
        } catch (e) {
          _loadWarnings.add('Skipped custom runner "${entry.key}": $e');
        }
      }
    }

    final rawConfigs = settings[runnerConfigsKey];
    if (rawConfigs is Map) {
      for (final entry in rawConfigs.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        final id = entry.key as String;
        final config = StoredExternalRunnerConfig.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
        _configs[id] = config;
        manager.configure(id, config.toAdapterConfig());
      }
    }
  }

  void setConfig(String adapterId, StoredExternalRunnerConfig config) {
    if (config.isDefault) {
      _configs.remove(adapterId);
      manager.removeConfig(adapterId);
    } else {
      _configs[adapterId] = config;
      manager.configure(adapterId, config.toAdapterConfig());
    }
  }

  void setExecutablePath(String adapterId, String? path) {
    final trimmed = path?.trim();
    final current = configFor(adapterId);
    final next = trimmed == null || trimmed.isEmpty
        ? current.copyWith(clearExecutablePath: true)
        : current.copyWith(executablePath: trimmed);
    setConfig(adapterId, next);
  }

  void setUserFilePath(String adapterId, String category, String? path) {
    final current = configFor(adapterId);
    final updated = Map<String, String>.from(current.userFilePaths);
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      updated.remove(category);
    } else {
      updated[category] = trimmed;
    }
    setConfig(adapterId, current.copyWith(userFilePaths: updated));
  }

  void setEnabled(String adapterId, bool enabled) {
    final current = configFor(adapterId);
    setConfig(adapterId, current.copyWith(enabled: enabled));
  }

  /// Validates and registers a custom external adapter from a JSON manifest.
  ///
  /// Throws [FormatException] when the JSON is malformed, fails
  /// [AdapterDescriptor.validate], or attempts to replace a built-in runner.
  ExternalAdapter addCustomAdapterJson(String jsonSource) {
    final decoded = jsonDecode(jsonSource);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Adapter manifest JSON must be a JSON object.');
    }
    final id = decoded['id'];
    if (id is String && builtInIds.contains(id)) {
      throw FormatException('Cannot replace built-in external runner "$id".');
    }
    final adapter = manager.registerAdapterMap(
      decoded,
      processStarter: _processStarter,
      probeRunner: _probeRunner,
      watchdog: watchdog,
    );
    _customManifests[adapter.descriptor.id] = Map<String, dynamic>.from(decoded);
    return adapter;
  }

  /// Removes a user-registered custom adapter. Returns false for built-ins or
  /// unknown ids.
  bool removeCustomAdapter(String adapterId) {
    if (builtInIds.contains(adapterId) ||
        !_customManifests.containsKey(adapterId)) {
      return false;
    }
    _customManifests.remove(adapterId);
    _configs.remove(adapterId);
    manager.removeConfig(adapterId);
    return manager.registry.unregister(adapterId);
  }

  Map<String, dynamic> serializeRunnerConfigs() => {
    for (final entry in _configs.entries)
      if (!entry.value.isDefault) entry.key: entry.value.toJson(),
  };

  Map<String, dynamic> serializeCustomAdapters() => {
    for (final entry in _customManifests.entries) entry.key: entry.value,
  };

  /// Runs a full readiness check for [adapterId] on [platform].
  Future<AdapterReadinessReport> inspect(
    String adapterId, {
    AdapterPlatform? platform,
  }) => manager.inspect(adapterId, platform: platform ?? this.platform);

  /// Runs readiness checks for all adapters matching [fileName].
  Future<List<AdapterReadinessReport>> inspectForContent(
    String fileName, {
    AdapterPlatform? platform,
    bool enabledOnly = false,
  }) async {
    final reports = await manager.inspectForContent(
      fileName,
      platform: platform ?? this.platform,
    );
    if (!enabledOnly) return reports;
    return [
      for (final r in reports)
        if (isEnabled(r.descriptor.id)) r,
    ];
  }

  /// Candidate external adapters matching a library entry's file and system.
  ///
  /// When [system] is non-empty and belongs to a different platform (such as a
  /// DOS `.exe` game), Windows-only runners are excluded so DOS games continue
  /// through the libretro path.
  List<EmulatorAdapter> candidatesForGame({
    required String filePath,
    required String extension,
    required String system,
    bool libretroCatalogClaimsSystem = false,
  }) {
    final contentName = _contentNameFor(filePath, extension);
    final byExt = manager.registry.candidatesFor(contentName);
    if (byExt.isEmpty) return const [];
    final normSystem = _normalizeSystem(system);
    if (normSystem.isEmpty) return byExt;

    final systemMatched = byExt
        .where((a) => _normalizeSystem(a.descriptor.system) == normSystem)
        .toList();
    if (systemMatched.isNotEmpty) return systemMatched;
    if (libretroCatalogClaimsSystem) return const [];
    return const [];
  }

  /// True when any candidate adapter explicitly declares [system].
  bool matchesGameSystem(
    Iterable<EmulatorAdapter> candidates,
    String system,
  ) {
    final norm = _normalizeSystem(system);
    if (norm.isEmpty) return false;
    return candidates.any(
      (a) => _normalizeSystem(a.descriptor.system) == norm,
    );
  }

  static String _contentNameFor(String filePath, String extension) {
    final ext = extension.trim().toLowerCase().replaceFirst('.', '');
    if (filePath.trim().isNotEmpty) {
      if (ext.isEmpty || filePath.toLowerCase().endsWith('.$ext')) {
        return filePath;
      }
      return '$filePath.$ext';
    }
    return ext.isEmpty ? '' : 'game.$ext';
  }

  static String _normalizeSystem(String system) {
    final lower = system.trim().toLowerCase();
    return switch (lower) {
      'pc' || 'win' || 'win32' || 'windows' => 'windows',
      _ => lower,
    };
  }
}
