// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'selftest_verdict.dart';

/// Thrown when a self-check plan JSON file is malformed or missing required fields.
class SelftestPlanException implements Exception {
  const SelftestPlanException(this.message);

  final String message;

  @override
  String toString() => 'SelftestPlanException: $message';
}

/// A real-content self-check plan loaded from a JSON file.
class SelftestContentPlan {
  const SelftestContentPlan({
    required this.name,
    required this.system,
    required this.coreName,
    required this.corePath,
    required this.contentPath,
    required this.frames,
    required this.highestClaim,
    this.systemDir,
    this.saveDir,
    this.specPath,
    this.input = const <Map<String, Object?>>[],
    this.checks = const <String, Object?>{},
    this.outputPath,
  });

  final String name;
  final String system;
  final String coreName;
  final String corePath;
  final String contentPath;
  final int frames;
  final SelftestClaim highestClaim;
  final String? systemDir;
  final String? saveDir;
  final String? specPath;
  final List<Map<String, Object?>> input;
  final Map<String, Object?> checks;
  final String? outputPath;

  /// Converts to a grading [SelftestPlan] with this plan's claim ceiling.
  SelftestPlan toSelftestPlan() => SelftestPlan(
        name: name,
        system: system,
        specFile: specPath ?? '',
        contentFile: contentPath,
        highestClaim: highestClaim,
      );

  /// Builds the JSON spec expected by the native `ezplay` harness.
  Map<String, Object?> toHarnessSpec() => <String, Object?>{
        'system': system,
        'core': coreName,
        'frames': frames,
        if (input.isNotEmpty) 'input': input,
        if (checks.isNotEmpty) 'checks': checks,
      };
}

const Map<String, SelftestClaim> _allowedClaims = <String, SelftestClaim>{
  'implemented': SelftestClaim.implemented,
  'tested': SelftestClaim.tested,
  'boots': SelftestClaim.boots,
  'plays': SelftestClaim.plays,
};

String _basenameWithoutExtension(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  return stem.isEmpty ? 'content' : stem;
}

String _requireNonEmptyString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! String || value.trim().isEmpty) {
    throw SelftestPlanException('Field "$key" must be a non-empty string.');
  }
  return value.trim();
}

String? _optionalNonEmptyString(Map<String, Object?> map, String key) {
  if (!map.containsKey(key) || map[key] == null) return null;
  final value = map[key];
  if (value is! String || value.trim().isEmpty) {
    throw SelftestPlanException('Field "$key" must be a non-empty string.');
  }
  return value.trim();
}

List<Map<String, Object?>> _parseInput(Map<String, Object?> map) {
  final raw = map['input'];
  if (raw == null) return const <Map<String, Object?>>[];
  if (raw is! List) {
    throw const SelftestPlanException('Field "input" must be a JSON array.');
  }
  final parsed = <Map<String, Object?>>[];
  for (var i = 0; i < raw.length; i++) {
    final item = raw[i];
    if (item is! Map) {
      throw SelftestPlanException('input[$i] must be a JSON object.');
    }
    final at = item['at'];
    if (at is! int || at < 0) {
      throw SelftestPlanException(
        'input[$i].at must be a non-negative integer.',
      );
    }
    final rawPress = item['press'];
    if (rawPress is! List || rawPress.isEmpty) {
      throw SelftestPlanException(
        'input[$i].press must be a non-empty list of button names.',
      );
    }
    final press = <String>[];
    for (final button in rawPress) {
      if (button is! String || button.trim().isEmpty) {
        throw SelftestPlanException(
          'input[$i].press entries must be non-empty strings.',
        );
      }
      press.add(button.trim());
    }
    final rawHold = item['hold'];
    final int hold;
    if (rawHold == null) {
      hold = 1;
    } else if (rawHold is int && rawHold >= 1) {
      hold = rawHold;
    } else {
      throw SelftestPlanException('input[$i].hold must be a positive integer.');
    }
    parsed.add(<String, Object?>{'at': at, 'press': press, 'hold': hold});
  }
  return List<Map<String, Object?>>.unmodifiable(parsed);
}

Map<String, Object?> _parseChecks(Map<String, Object?> map) {
  final raw = map['checks'];
  if (raw == null) return const <String, Object?>{};
  if (raw is! Map) {
    throw const SelftestPlanException('Field "checks" must be a JSON object.');
  }
  final parsed = <String, Object?>{};
  raw.forEach((key, value) {
    if (key is! String || key.trim().isEmpty) {
      throw const SelftestPlanException(
        'Field "checks" keys must be non-empty strings.',
      );
    }
    parsed[key] = value;
  });
  return Map<String, Object?>.unmodifiable(parsed);
}

/// Parses and validates a real-content self-check plan from JSON text.
SelftestContentPlan parseSelftestPlanJson(String source) {
  Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException catch (error) {
    throw SelftestPlanException('Plan is not valid JSON: ${error.message}');
  }
  if (decoded is! Map) {
    throw const SelftestPlanException('Plan JSON must be an object.');
  }
  final map = decoded.map((key, value) => MapEntry('$key', value));

  final corePath = _requireNonEmptyString(map, 'corePath');
  final contentPath = _requireNonEmptyString(map, 'contentPath');

  final rawFrames = map['frames'];
  if (rawFrames is! int || rawFrames < 1) {
    throw const SelftestPlanException(
      'Field "frames" must be a positive integer.',
    );
  }

  final name =
      _optionalNonEmptyString(map, 'name') ?? _basenameWithoutExtension(contentPath);
  final system = _optionalNonEmptyString(map, 'system') ?? 'content';
  final coreName =
      _optionalNonEmptyString(map, 'core') ?? _basenameWithoutExtension(corePath);

  final rawClaim = _optionalNonEmptyString(map, 'highestClaim');
  final SelftestClaim highestClaim;
  if (rawClaim == null) {
    highestClaim = SelftestClaim.boots;
  } else if (_allowedClaims.containsKey(rawClaim)) {
    highestClaim = _allowedClaims[rawClaim]!;
  } else {
    throw SelftestPlanException(
      'Field "highestClaim" must be one of ${_allowedClaims.keys.join(', ')}.',
    );
  }

  final systemDir = _optionalNonEmptyString(map, 'systemDir');
  final saveDir = _optionalNonEmptyString(map, 'saveDir');
  final specPath = _optionalNonEmptyString(map, 'specPath');
  final outputPath = _optionalNonEmptyString(map, 'outputPath');
  final input = _parseInput(map);
  final checks = _parseChecks(map);

  return SelftestContentPlan(
    name: name,
    system: system,
    coreName: coreName,
    corePath: corePath,
    contentPath: contentPath,
    frames: rawFrames,
    highestClaim: highestClaim,
    systemDir: systemDir,
    saveDir: saveDir,
    specPath: specPath,
    input: input,
    checks: checks,
    outputPath: outputPath,
  );
}

/// Reads and validates a self-check plan JSON file from [path].
SelftestContentPlan loadSelftestPlanFile(String path) {
  final file = File(path);
  final String text;
  try {
    text = file.readAsStringSync();
  } on FileSystemException catch (error) {
    throw SelftestPlanException('Could not read plan "$path": ${error.message}');
  }
  return parseSelftestPlanJson(text);
}
