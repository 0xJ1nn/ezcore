// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:typed_data';

import 'descriptor.dart';

/// One user-supplied upstream emulator build. Discovered, never bundled.
abstract interface class AdapterInstallation {
  String get executablePath;
  String? get version;
  Future<AdapterProbe> probe();
}

/// Lifecycle and control plane for one external emulator.
abstract interface class EmulatorAdapter {
  AdapterDescriptor get descriptor;

  /// Find candidate installations without executing them.
  Future<List<AdapterInstallation>> discover({
    required AdapterPlatform platform,
    required List<String> userPaths,
  });

  /// Validate readiness. Reports reasons; never throws for a missing file.
  Future<AdapterReadiness> readiness({
    required AdapterInstallation install,
    required AdapterPlatform platform,
    required Map<String, bool> userFilePresence,
  });

  /// Start a supervised session. The adapter owns the child process.
  Future<AdapterSession> launch({
    required AdapterInstallation install,
    required LaunchRequest request,
    void Function(AdapterExit)? onExit,
  });
}

/// An open external emulator session. Commands are serialised and
/// watchdog-bounded by the implementation, matching `ProcessSessionBackend`.
abstract interface class AdapterSession {
  Future<void> pause(bool value);
  Future<void> sendInput(InputEvent event);
  Future<void> applyConfig(PerGameConfig config);
  Future<Uint8List> saveState();
  Future<void> loadState(Uint8List bytes);
  Future<void> reset();
  Future<void> close();
  Future<AdapterExit> waitForExit();
}

/// A declarative command specification for launching an external emulator.
class CommandSpec {
  const CommandSpec({
    required this.tokens,
    this.fullscreenFlag,
    this.configDirFlag,
    this.systemDirFlag,
    this.shaderFlag,
  });

  factory CommandSpec.fromJson(Map<String, dynamic> json) {
    final rawTokens = json['tokens'];
    if (rawTokens is! List || rawTokens.isEmpty) {
      throw const FormatException('command.tokens must be a non-empty list');
    }
    final tokens = <String>[];
    for (final token in rawTokens) {
      if (token is! String) {
        throw const FormatException('command.tokens entries must be strings');
      }
      tokens.add(token);
    }
    return CommandSpec(
      tokens: tokens,
      fullscreenFlag: json['fullscreen_flag'] as String?,
      configDirFlag: json['config_dir_flag'] as String?,
      systemDirFlag: json['system_dir_flag'] as String?,
      shaderFlag: json['shader_flag'] as String?,
    );
  }

  final List<String> tokens;
  final String? fullscreenFlag;
  final String? configDirFlag;
  final String? systemDirFlag;
  final String? shaderFlag;

  Map<String, dynamic> toJson() => {
    'tokens': tokens,
    if (fullscreenFlag != null) 'fullscreen_flag': fullscreenFlag,
    if (configDirFlag != null) 'config_dir_flag': configDirFlag,
    if (systemDirFlag != null) 'system_dir_flag': systemDirFlag,
    if (shaderFlag != null) 'shader_flag': shaderFlag,
  };
}

/// Builds an argv vector from a [CommandSpec] and a [LaunchRequest]. Pure
/// function: no process is started and no path is opened.
List<String> buildCommand({
  required CommandSpec spec,
  required String executable,
  required LaunchRequest request,
}) {
  final args = <String>[executable];
  for (final token in spec.tokens) {
    switch (token) {
      case '{content}':
        args.add(request.contentPath);
      case '{configDir}':
        if (spec.configDirFlag != null) args.add(spec.configDirFlag!);
        args.add(request.configDir);
      case '{systemDir}':
        if (spec.systemDirFlag != null) args.add(spec.systemDirFlag!);
        args.add(request.systemDir);
      case '{saveDir}':
        args.add(request.saveDir);
      case '{shader}':
        final shader = request.shaderPath ?? request.config.shaderPath;
        if (shader != null) {
          if (spec.shaderFlag != null) args.add(spec.shaderFlag!);
          args.add(shader);
        }
      default:
        args.add(token);
    }
  }
  if (request.config.fullscreen && spec.fullscreenFlag != null) {
    args.add(spec.fullscreenFlag!);
  }
  return args;
}
