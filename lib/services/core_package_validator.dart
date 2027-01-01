// SPDX-License-Identifier: MIT
//
// Package-level validation for libretro core packages.
//
// A "core package" is a directory (e.g. `cores/nesbyte`) containing a
// `manifest.json`. This validator checks the directory against the repo's
// manifest conventions — field shape, identifier rules, artifact pin format,
// delivery policy, package size caps, and symlink rejection.
//
// The set of allowed top-level manifest fields mirrors the reference shape of
// `cores/nesbyte/manifest.json`; any other top-level key is rejected (listed in
// [PackageValidationReport.errors]) rather than silently ignored.
//
// All checks are best-effort and never throw for policy failures: problems are
// collected on the returned [PackageValidationReport].

import 'dart:convert';
import 'dart:io';

import '../controls/package_layouts.dart';
import '../models/core_manifest.dart';
import 'core_system_data.dart';

/// Top-level fields permitted in a core package `manifest.json`.
///
/// Mirrors the reference shape of `cores/nesbyte/manifest.json`. Passed as the
/// default value for [PackageValidationReport.validate]'s [allowedFields]
/// parameter; callers may extend the set for vendor-specific keys.
const Set<String> kKnownManifestFields = <String>{
  'id',
  'name',
  'version',
  'license',
  'license_url',
  'homepage',
  'upstream',
  'systems',
  'extensions',
  'cheats_supported',
  'cheat_families',
  'bios_required',
  'bios_files',
  'delivery',
  'artifacts',
  'execution',
  'bios_notes',
  'provenance',
  // Policy fields written by fill_manifest_data.py / build_catalog.py on
  // real manifests: legal holds, gated (license) cores, and free-form notes.
  'blocked_reason',
  'gated_reason',
  'notes',
  // Recommended starting values for the core's own options (data only).
  'default_options',
  // Where an older version kept a shared save, so a game with none of its
  // own starts from it (data only).
  'save_carry_over',
  // The core's own data folders for the system dir (core system data, data only).
  'system_data',
  // The BIOS and firmware files the core looks for: where each goes, whether
  // it is needed, and the checksum its documentation publishes (data only).
  'system_files',
};

/// Result of validating a core package directory.
///
/// Obtain via [PackageValidationReport.validate]. Validation never throws for
/// policy failures; instead, problems are collected in [errors] and
/// [warnings]. [ok] is `true` only when [errors] is empty.
class PackageValidationReport {
  PackageValidationReport._(this.packagePath, this.allowedFields);

  /// Absolute path of the package directory that was validated.
  final String packagePath;

  /// The set of accepted top-level manifest field names.
  final Set<String> allowedFields;

  /// Hard policy failures (the package does not conform).
  final List<String> errors = <String>[];

  /// Soft concerns that do not by themselves fail the package.
  final List<String> warnings = <String>[];

  /// `true` when [errors] is empty.
  bool get ok => errors.isEmpty;

  /// Default cap on the total byte size of all files in a package.
  static const int defaultMaxPackageBytes = 512 * 1024 * 1024; // 512 MiB

  /// Default cap on the size of `manifest.json` alone.
  static const int defaultMaxManifestBytes = 1 * 1024 * 1024; // 1 MiB

  @override
  String toString() =>
      'PackageValidationReport(ok=$ok, '
      'errors=${errors.length}, warnings=${warnings.length})';

  /// Validates the core package at [package].
  ///
  /// Parameters:
  /// - [allowedFields]: accepted top-level manifest keys; defaults to
  ///   [kKnownManifestFields].
  /// - [maxPackageBytes]: total byte cap for the package tree; defaults to
  ///   [defaultMaxPackageBytes].
  /// - [maxManifestBytes]: byte cap for `manifest.json`; defaults to
  ///   [defaultMaxManifestBytes].
  /// - [checkDirectoryName]: whether `manifest.id` must equal the package
  ///   directory's basename. True for on-disk directory packages; false when
  ///   validating an extracted single-file archive.
  static Future<PackageValidationReport> validate(
    Directory package, {
    Set<String>? allowedFields,
    int? maxPackageBytes,
    int? maxManifestBytes,
    bool checkDirectoryName = true,
  }) async {
    final report = PackageValidationReport._(
      package.path,
      allowedFields ?? kKnownManifestFields,
    );
    final cap = maxPackageBytes ?? defaultMaxPackageBytes;
    final manifestCap = maxManifestBytes ?? defaultMaxManifestBytes;

    if (!await package.exists()) {
      report.errors.add('package directory does not exist');
      return report;
    }

    final manifest = File('${package.path}/manifest.json');
    if (!await manifest.exists()) {
      report.errors.add('manifest.json is missing');
      await _scanPackage(package, report, cap);
      return report;
    }

    List<int> bytes;
    try {
      bytes = await manifest.readAsBytes();
    } catch (_) {
      report.errors.add('manifest.json could not be read');
      await _scanPackage(package, report, cap);
      return report;
    }
    if (bytes.length > manifestCap) {
      report.errors.add(
        'manifest.json exceeds size cap of $manifestCap bytes '
        '(was ${bytes.length})',
      );
    }

    final String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      report.errors.add('manifest.json is not valid UTF-8');
      await _scanPackage(package, report, cap);
      return report;
    }
    dynamic json;
    try {
      json = jsonDecode(text);
    } catch (_) {
      report.errors.add('manifest.json is not valid JSON');
      await _scanPackage(package, report, cap);
      return report;
    }
    if (json is! Map) {
      report.errors.add(
        'manifest.json root must be a JSON object, got ${json.runtimeType}',
      );
      await _scanPackage(package, report, cap);
      return report;
    }

    _validateManifest(
      json as Map<String, dynamic>,
      report,
      package,
      checkDirectoryName: checkDirectoryName,
    );
    // layouts/ (controls as data): every file a valid layout for a system this core
    // declares. Same rules the loader applies at play time.
    final systems = json['systems'];
    report.errors.addAll(
      readLayoutDir(
        Directory('${package.path}/layouts'),
        allowedSystems: [if (systems is List) for (final s in systems) '$s'],
      ).errors,
    );
    // system/ (core system data): exactly the declared folders, data only. Same rules
    // staging and the player apply.
    final systemData = CoreManifest.parseSystemData(json['system_data']);
    report.errors.addAll(systemData.errors);
    final bios = json['bios_files'];
    report.errors.addAll(
      checkSystemData(
        Directory('${package.path}/system'),
        declared: systemData.names,
        biosFiles: [if (bios is List) for (final b in bios) '$b'],
        requirePresent: false,
      ).errors,
    );
    await _scanPackage(package, report, cap);
    return report;
  }

  static final RegExp _idRegex = RegExp(r'^[a-z0-9_]+$');
  static final RegExp _pinRegex = RegExp(r'^[0-9a-f]{64}$');
  // The delivery vocabulary matches the app's manifest model
  // (lib/models/core_manifest.dart: 'bundled' | 'download' | 'absent') and
  // every real manifest; `on-demand` was a P2-brief invention no consumer
  // uses — a manifest carrying it fails the validator, by design.
  static const Set<String> _allowedDelivery = <String>{
    'bundled',
    'download',
    'absent',
  };

  static void _validateManifest(
    Map<String, dynamic> manifest,
    PackageValidationReport report,
    Directory package, {
    required bool checkDirectoryName,
  }) {
    // Unknown top-level fields.
    for (final key in manifest.keys) {
      if (!report.allowedFields.contains(key)) {
        report.errors.add('unknown top-level field "$key"');
      }
    }

    // id: present, well-formed, and matching the package directory name when
    // validating a directory package on disk.
    final id = manifest['id'];
    if (id == null || id is! String || id.isEmpty) {
      report.errors.add('missing or non-string "id"');
    } else {
      if (!_idRegex.hasMatch(id)) {
        report.errors.add('id "$id" must match [a-z0-9_]+');
      }
      if (checkDirectoryName) {
        final parts = package.path.split(RegExp(r'[\\/]'));
        final dirName = parts.lastWhere(
          (p) => p.isNotEmpty,
          orElse: () => package.path,
        );
        if (id != dirName) {
          report.errors.add(
            'id "$id" does not match directory name "$dirName"',
          );
        }
      }
    }

    // artifacts: every pin must be a 64-char lowercase hex string.
    final artifacts = manifest['artifacts'];
    if (artifacts != null) {
      if (artifacts is! Map) {
        report.errors.add('"artifacts" must be an object');
      } else {
        for (final e in artifacts.entries) {
          final pin = e.value;
          if (pin is! String || !_pinRegex.hasMatch(pin)) {
            report.errors.add(
              'artifact pin for "${e.key}" is not a 64-char lowercase hex '
              'string',
            );
          }
        }
      }
    }

    // delivery: values must be bundled | download | absent.
    final delivery = manifest['delivery'];
    if (delivery != null) {
      if (delivery is! Map) {
        report.errors.add('"delivery" must be an object');
      } else {
        for (final e in delivery.entries) {
          final value = e.value;
          if (value is! String || !_allowedDelivery.contains(value)) {
            report.errors.add(
              'delivery for "${e.key}" must be one of '
              'bundled|download|absent, got: $value',
            );
          }
        }
      }
    }

    // default_options: a capped string -> string map, one rule shared with
    // the app model.
    report.errors.addAll(
      CoreManifest.parseDefaultOptions(manifest['default_options']).errors,
    );

    // Soft policy: bios_required without bios_files.
    final biosRequired = manifest['bios_required'] == true;
    final biosFiles = manifest['bios_files'];
    if (biosRequired &&
        (biosFiles == null || biosFiles is! List || biosFiles.isEmpty)) {
      report.warnings.add(
        'bios_required is true but no bios_files are declared',
      );
    }
  }

  /// Recursively walks the package, rejecting symlinks and accumulating total
  /// file size against [maxPackageBytes].
  static Future<void> _scanPackage(
    Directory package,
    PackageValidationReport report,
    int maxPackageBytes,
  ) async {
    int totalBytes = 0;
    var oversize = false;
    try {
      await for (final entity in package.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is Link) {
          report.errors.add('symlink found in package');
          continue;
        }
        if (entity is File) {
          int size = 0;
          try {
            size = await entity.length();
          } catch (_) {
            report.warnings.add('cannot read size of a file in package');
          }
          totalBytes += size;
          if (totalBytes > maxPackageBytes && !oversize) {
            oversize = true;
            report.errors.add(
              'package exceeds size cap of $maxPackageBytes bytes',
            );
          }
        }
      }
    } catch (_) {
      report.errors.add('failed to scan package');
    }
  }
}
