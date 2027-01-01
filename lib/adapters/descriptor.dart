// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import '../emu/exit_classification.dart';

export '../emu/exit_classification.dart';

/// Immutable value types and the static descriptor for an external emulator
/// adapter. Pure Dart: no I/O, no process starts, no file reads.

enum AdapterCapability {
  launch,
  inputInject,
  saveStates,
  perGameConfig,
  shaders,
  metadata,
  artwork,
  cloudSaveHooks,
  compatibilityDetection,
}

enum AdapterPlatform { windows, linux, macos, android, ios }

enum AdapterSupport { supported, experimental, unsupported }

enum AdapterStatus { ready, missingUserFiles, unsupportedVersion, unknown }

enum DeliveryMode { externalRequired, system, absent }

/// A firmware, key, or other file category the user must supply themselves.
class UserFileRequirement {
  const UserFileRequirement({
    required this.category,
    required this.required,
    required this.notes,
  });

  factory UserFileRequirement.fromJson(
    String category,
    Map<String, dynamic> json,
  ) => UserFileRequirement(
    category: category,
    required: json['required'] == true,
    notes: (json['notes'] as String? ?? '').trim(),
  );

  /// Stable category name, e.g. `firmware` or `keys`. Never a path.
  final String category;
  final bool required;
  final String notes;

  Map<String, dynamic> toJson() => {'required': required, 'notes': notes};
}

class UserFilePolicy {
  const UserFilePolicy(this.requirements);

  factory UserFilePolicy.fromJson(Object? raw) {
    if (raw == null) return const UserFilePolicy([]);
    if (raw is Map<String, dynamic>) {
      return UserFilePolicy([
        for (final entry in raw.entries)
          UserFileRequirement.fromJson(
            entry.key,
            entry.value is Map<String, dynamic>
                ? entry.value as Map<String, dynamic>
                : throw FormatException(
                    'user_files.${entry.key} must be an object',
                  ),
          ),
      ]);
    }
    if (raw is List) {
      return UserFilePolicy([
        for (final item in raw)
          if (item is Map<String, dynamic>)
            UserFileRequirement(
              category: (item['category'] as String? ?? '').trim(),
              required: item['required'] == true,
              notes: (item['notes'] as String? ?? '').trim(),
            )
          else
            throw const FormatException(
              'user_files list items must be objects',
            ),
      ]);
    }
    throw const FormatException('user_files must be an object or list');
  }

  final List<UserFileRequirement> requirements;

  Iterable<UserFileRequirement> get required =>
      requirements.where((r) => r.required);

  Map<String, dynamic> toJson() => {
    for (final req in requirements) req.category: req.toJson(),
  };
}

/// Static, declarative description of an external emulator adapter.
/// Validated before use.
class AdapterDescriptor {
  const AdapterDescriptor({
    required this.id,
    required this.name,
    required this.system,
    required this.extensions,
    required this.platforms,
    required this.capabilities,
    required this.userFiles,
    required this.delivery,
    required this.upstream,
    required this.license,
    this.minUpstreamVersion,
    this.testedUpstreamVersion,
    this.platformReasons = const {},
    this.notes = const [],
  });

  /// Parses an adapter descriptor from a JSON manifest map.
  ///
  /// Throws [FormatException] when required structural types or enum values
  /// cannot be parsed. Call [validate] afterwards to check semantic rules.
  factory AdapterDescriptor.fromJson(Map<String, dynamic> json) {
    final platforms = <AdapterPlatform, AdapterSupport>{};
    final platformReasons = <AdapterPlatform, String>{};

    final rawPlatforms = json['platforms'];
    if (rawPlatforms is Map<String, dynamic>) {
      for (final entry in rawPlatforms.entries) {
        final platform = _parsePlatform(entry.key);
        final value = entry.value;
        if (value is String) {
          platforms[platform] = _parseSupport(value);
        } else if (value is Map<String, dynamic>) {
          final supportStr = value['support'] as String? ?? value['status'] as String?;
          if (supportStr == null) {
            throw FormatException('platforms.${entry.key} missing support');
          }
          platforms[platform] = _parseSupport(supportStr);
          final reason = value['reason'];
          if (reason is String && reason.trim().isNotEmpty) {
            platformReasons[platform] = reason.trim();
          }
        } else {
          throw FormatException(
            'platforms.${entry.key} must be a string or object',
          );
        }
      }
    }

    final rawReasons = json['platform_reasons'];
    if (rawReasons is Map<String, dynamic>) {
      for (final entry in rawReasons.entries) {
        final platform = _parsePlatform(entry.key);
        if (entry.value is String) {
          platformReasons[platform] = (entry.value as String).trim();
        }
      }
    }

    final rawCaps = json['capabilities'];
    final capabilities = <AdapterCapability>{};
    if (rawCaps is List) {
      for (final cap in rawCaps) {
        if (cap is! String) {
          throw const FormatException('capabilities entries must be strings');
        }
        capabilities.add(_parseCapability(cap));
      }
    }

    final rawExts = json['extensions'];
    final extensions = <String>{};
    if (rawExts is List) {
      for (final ext in rawExts) {
        if (ext is! String) {
          throw const FormatException('extensions entries must be strings');
        }
        extensions.add(ext);
      }
    }

    String? minVersion = json['min_upstream_version'] as String?;
    String? testedVersion = json['tested_upstream_version'] as String?;
    final rawUpstreamVer = json['upstream_version'];
    if (rawUpstreamVer is Map<String, dynamic>) {
      minVersion ??= rawUpstreamVer['min'] as String?;
      testedVersion ??= rawUpstreamVer['tested'] as String?;
    }

    final rawNotes = json['notes'] ?? json['notices'];
    final notes = <String>[];
    if (rawNotes is List) {
      for (final n in rawNotes) {
        if (n is String) notes.add(n);
      }
    }

    return AdapterDescriptor(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      system: json['system'] as String? ?? '',
      extensions: extensions,
      platforms: platforms,
      capabilities: capabilities,
      userFiles: UserFilePolicy.fromJson(json['user_files']),
      delivery: _parseDelivery(json['delivery'] as String? ?? 'external-required'),
      upstream: json['upstream'] as String? ?? '',
      license: json['license'] as String? ?? '',
      minUpstreamVersion: minVersion,
      testedUpstreamVersion: testedVersion,
      platformReasons: platformReasons,
      notes: notes,
    );
  }

  final String id;
  final String name;
  final String system;
  final Set<String> extensions;
  final Map<AdapterPlatform, AdapterSupport> platforms;
  final Set<AdapterCapability> capabilities;
  final UserFilePolicy userFiles;
  final DeliveryMode delivery;
  final String upstream;
  final String license;
  final String? minUpstreamVersion;
  final String? testedUpstreamVersion;
  final Map<AdapterPlatform, String> platformReasons;
  final List<String> notes;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'system': system,
    'extensions': extensions.toList()..sort(),
    'platforms': {
      for (final entry in platforms.entries)
        entry.key.name: platformReasons.containsKey(entry.key)
            ? {
                'support': entry.value.name,
                'reason': platformReasons[entry.key],
              }
            : entry.value.name,
    },
    'capabilities': capabilities.map(_capabilityToWire).toList()..sort(),
    'user_files': userFiles.toJson(),
    'delivery': _deliveryToWire(delivery),
    'upstream': upstream,
    'license': license,
    if (minUpstreamVersion != null || testedUpstreamVersion != null)
      'upstream_version': {
        if (minUpstreamVersion != null) 'min': minUpstreamVersion,
        if (testedUpstreamVersion != null) 'tested': testedUpstreamVersion,
      },
    if (notes.isNotEmpty) 'notes': notes,
  };

  /// Returns every validation error. Empty means the descriptor is usable.
  List<String> validate() {
    final errors = <String>[];
    if (!RegExp(r'^[a-z0-9_]+$').hasMatch(id)) {
      errors.add(r'id must match ^[a-z0-9_]+$');
    }
    if (name.trim().isEmpty) errors.add('name must not be empty');
    if (system.trim().isEmpty) errors.add('system must not be empty');
    if (extensions.isEmpty) errors.add('extensions must not be empty');
    for (final ext in extensions) {
      if (!ext.startsWith('.')) {
        errors.add('extension must start with ".": $ext');
      }
    }
    if (platforms.isEmpty) errors.add('platforms must not be empty');
    for (final entry in platformReasons.entries) {
      if (entry.value.trim().isEmpty) {
        errors.add('reason for ${entry.key.name} must not be empty');
      }
    }
    for (final platform in AdapterPlatform.values) {
      if (platforms[platform] == AdapterSupport.unsupported &&
          !platformReasons.containsKey(platform)) {
        errors.add('unsupported ${platform.name} needs a reason');
      }
    }
    if (license.trim().isEmpty) errors.add('license must not be empty');
    if (upstream.trim().isEmpty) errors.add('upstream must not be empty');
    if (minUpstreamVersion != null && testedUpstreamVersion != null) {
      final cmp = _compareVersions(testedUpstreamVersion, minUpstreamVersion);
      if (cmp == null) {
        errors.add('min/tested versions must be dotted numeric strings');
      } else if (cmp < 0) {
        errors.add('testedUpstreamVersion must be >= minUpstreamVersion');
      }
    }
    return errors;
  }

  bool supports(AdapterPlatform platform) =>
      platforms[platform] == AdapterSupport.supported ||
      platforms[platform] == AdapterSupport.experimental;

  bool handlesExtension(String fileName) {
    final lower = fileName.toLowerCase();
    return extensions.any(lower.endsWith);
  }
}

/// Result of probing a user-supplied upstream build.
class AdapterProbe {
  const AdapterProbe({
    required this.version,
    required this.platform,
    required this.status,
    this.artifactSha256,
    this.notes = const [],
  });

  final String? version;
  final AdapterPlatform? platform;
  final AdapterStatus status;
  final String? artifactSha256;
  final List<String> notes;
}

/// Readiness result. [missing] holds file categories, never paths.
class AdapterReadiness {
  const AdapterReadiness({
    required this.ok,
    this.missing = const [],
    this.warnings = const [],
  });

  final bool ok;
  final List<String> missing;
  final List<String> warnings;
}

/// Per-game configuration. Data only; never executed.
class PerGameConfig {
  const PerGameConfig({
    this.fullscreen = true,
    this.renderScale = 1.0,
    this.shaderPath,
    this.options = const {},
  });

  final bool fullscreen;
  final double renderScale;
  final String? shaderPath;
  final Map<String, String> options;
}

/// What a launch needs. All paths are user-supplied and validated, never copied.
class LaunchRequest {
  const LaunchRequest({
    required this.contentPath,
    required this.systemDir,
    required this.saveDir,
    required this.configDir,
    this.shaderPath,
    this.config = const PerGameConfig(),
  });

  final String contentPath;
  final String systemDir;
  final String saveDir;
  final String configDir;
  final String? shaderPath;
  final PerGameConfig config;
}

enum AdapterButton { a, b, x, y, l, r, start, select, up, down, left, right }

class InputEvent {
  const InputEvent(
    this.port,
    this.button,
    this.pressed, {
    this.analogX,
    this.analogY,
  });

  final int port;
  final AdapterButton button;
  final bool pressed;
  final double? analogX;
  final double? analogY;
}

/// How a supervised external adapter session ended.
class AdapterExit {
  const AdapterExit(
    this.outcome,
    this.exitCode, {
    this.watchdogAfter,
    this.stderrTail = '',
  });

  factory AdapterExit.fromClassification(
    ExitClassification classification, {
    String stderrTail = '',
  }) => AdapterExit(
    classification.outcome,
    classification.exitCode,
    watchdogAfter: classification.watchdogAfter,
    stderrTail: stderrTail,
  );

  final SessionOutcome outcome;
  final int? exitCode;
  final Duration? watchdogAfter;
  final String stderrTail;

  ExitClassification get classification =>
      ExitClassification(outcome, exitCode, watchdogAfter: watchdogAfter);
}

/// Compares dotted numeric versions, zero-padding shorter segment lists so
/// two-part versions (such as `2126.2`) compare cleanly against three-part
/// versions (such as `2126.2.1`). Returns null if either side is malformed.
int? _compareVersions(String? a, String? b) {
  if (a == null || b == null) return null;
  final pa = a.split('.').map(int.tryParse).toList();
  final pb = b.split('.').map(int.tryParse).toList();
  if (pa.length < 2 ||
      pb.length < 2 ||
      pa.any((v) => v == null || v < 0) ||
      pb.any((v) => v == null || v < 0)) {
    return null;
  }
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final va = i < pa.length ? pa[i]! : 0;
    final vb = i < pb.length ? pb[i]! : 0;
    final cmp = va.compareTo(vb);
    if (cmp != 0) return cmp;
  }
  return 0;
}

/// True when [version] is >= [min] under dotted numeric comparison. Unknown
/// or malformed versions fail closed (false) so an unverified build is never
/// treated as ready.
bool versionAtLeast(String? version, String min) {
  final cmp = _compareVersions(version, min);
  return cmp != null && cmp >= 0;
}

AdapterPlatform _parsePlatform(String value) => switch (value.toLowerCase()) {
  'windows' => AdapterPlatform.windows,
  'linux' => AdapterPlatform.linux,
  'macos' => AdapterPlatform.macos,
  'android' => AdapterPlatform.android,
  'ios' => AdapterPlatform.ios,
  _ => throw FormatException('unknown platform: $value'),
};

AdapterSupport _parseSupport(String value) => switch (value.toLowerCase()) {
  'supported' => AdapterSupport.supported,
  'experimental' => AdapterSupport.experimental,
  'unsupported' => AdapterSupport.unsupported,
  _ => throw FormatException('unknown platform support: $value'),
};

DeliveryMode _parseDelivery(String value) => switch (value.toLowerCase()) {
  'external-required' || 'externalrequired' => DeliveryMode.externalRequired,
  'system' => DeliveryMode.system,
  'absent' => DeliveryMode.absent,
  _ => throw FormatException('unknown delivery mode: $value'),
};

String _deliveryToWire(DeliveryMode mode) => switch (mode) {
  DeliveryMode.externalRequired => 'external-required',
  DeliveryMode.system => 'system',
  DeliveryMode.absent => 'absent',
};

AdapterCapability _parseCapability(String value) =>
    switch (value.toLowerCase()) {
      'launch' => AdapterCapability.launch,
      'input-inject' || 'inputinject' => AdapterCapability.inputInject,
      'save-states' || 'savestates' => AdapterCapability.saveStates,
      'per-game-config' || 'pergameconfig' => AdapterCapability.perGameConfig,
      'shaders' => AdapterCapability.shaders,
      'metadata' => AdapterCapability.metadata,
      'artwork' => AdapterCapability.artwork,
      'cloud-save-hooks' || 'cloudsavehooks' => AdapterCapability.cloudSaveHooks,
      'compatibility-detection' ||
      'compatibilitydetection' => AdapterCapability.compatibilityDetection,
      _ => throw FormatException('unknown capability: $value'),
    };

String _capabilityToWire(AdapterCapability cap) => switch (cap) {
  AdapterCapability.launch => 'launch',
  AdapterCapability.inputInject => 'input-inject',
  AdapterCapability.saveStates => 'save-states',
  AdapterCapability.perGameConfig => 'per-game-config',
  AdapterCapability.shaders => 'shaders',
  AdapterCapability.metadata => 'metadata',
  AdapterCapability.artwork => 'artwork',
  AdapterCapability.cloudSaveHooks => 'cloud-save-hooks',
  AdapterCapability.compatibilityDetection => 'compatibility-detection',
};
