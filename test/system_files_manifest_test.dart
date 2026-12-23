// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'package:ezcore/models/core_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

/// A manifest that declares a required system file must name it (a plain
/// relative path) and carry the checksum its core's documentation publishes,
/// so the BIOS screen can tell a player whether their dump is the right one.
/// This is the gate over the shipped manifests; the parse rules themselves
/// are tested in bios_system_files_test.dart.
void main() {
  List<(String, Map<String, dynamic>)> manifests() {
    final out = <(String, Map<String, dynamic>)>[];
    for (final entity in Directory('cores').listSync()) {
      if (entity is! Directory) continue;
      final file = File('${entity.path}/manifest.json');
      if (!file.existsSync()) continue;
      out.add((
        file.path,
        json.decode(file.readAsStringSync()) as Map<String, dynamic>,
      ));
    }
    return out;
  }

  test('a required system file is named and carries a checksum', () {
    final problems = <String>[];
    var required = 0;
    for (final (path, json) in manifests()) {
      final manifest = CoreManifest.fromJson(json);
      for (final file in manifest.systemFiles) {
        if (!file.required) continue;
        required++;
        if (file.path.isEmpty) problems.add('$path: required entry has no path');
        if (!file.folder && !file.hasChecksum) {
          problems.add('$path: "${file.path}" is required but has no checksum');
        }
      }
      // The manifest's own validator agrees.
      for (final error in manifest.validate()) {
        if (error.contains('no checksum')) problems.add('$path: $error');
      }
    }
    expect(required, greaterThan(0), reason: 'some core needs a file');
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('manifest checksums are lowercase hex of the right length', () {
    final problems = <String>[];
    for (final (path, json) in manifests()) {
      for (final file in CoreManifest.fromJson(json).systemFiles) {
        if (file.md5.isNotEmpty && !RegExp(r'^[0-9a-f]{32}$').hasMatch(file.md5)) {
          problems.add('$path: ${file.path} md5');
        }
        if (file.sha1.isNotEmpty && !RegExp(r'^[0-9a-f]{40}$').hasMatch(file.sha1)) {
          problems.add('$path: ${file.path} sha1');
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('bios_files and system_files agree', () {
    // The older flat list and the per-file entries state the same thing. When
    // system_files is there it decides; the flat list may not name a file it
    // does not have, or call one required that the entry does not.
    final problems = <String>[];
    for (final (path, json) in manifests()) {
      final manifest = CoreManifest.fromJson(json);
      if (manifest.systemFiles.isEmpty) continue;
      final byPath = {for (final f in manifest.systemFiles) f.path: f};
      for (final name in manifest.biosFiles) {
        if (!byPath.containsKey(name)) {
          problems.add('$path: bios_files names "$name" with no system_files entry');
        }
      }
      if (manifest.biosRequired &&
          manifest.systemFiles.every((f) => !f.required)) {
        problems.add('$path: bios_required is true but no entry is required');
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
