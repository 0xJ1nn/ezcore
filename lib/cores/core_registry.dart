// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/core_manifest.dart';

/// Install state of a single core plugin.
enum CoreStatus { notInstalled, installed, updateAvailable, blocked }

/// Unified, user-facing status kind for one core on the current device.
///
/// Cards, phone rows, and the detail panel all read from [CoreStatusInfo] so
/// they can never disagree.
enum CoreStatusKind {
  installing,
  blocked,
  ready,
  needsBios,
  updateAvailable,
  downloadFailed,
  unavailable,
  downloadable,
  bundled,
}

/// Complete, honest status description for one core on this device.
class CoreStatusInfo {
  const CoreStatusInfo({
    required this.kind,
    required this.label,
    required this.source,
    required this.canInstall,
    required this.canUpdate,
  });

  final CoreStatusKind kind;
  final String label;
  final String source;
  final bool canInstall;
  final bool canUpdate;

  bool get isInstalled =>
      kind == CoreStatusKind.ready ||
      kind == CoreStatusKind.needsBios ||
      kind == CoreStatusKind.updateAvailable;
}

/// Strips git commit hashes and pre-release build tags from a manifest
/// version for display (`2.2+git.eddf263` -> `2.2`, `0.11-dev` -> `0.11`).
String displayCoreVersion(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final withoutBuild = trimmed.split('+').first;
  final cleaned = withoutBuild.replaceFirst(
    RegExp(
      r'-(?:dev|pre|preview\d*|alpha[\w.-]*|beta[\w.-]*|rc[\w.-]*|blocked|git[\w.-]*)$',
      caseSensitive: false,
    ),
    '',
  );
  return cleaned.isEmpty ? trimmed : cleaned;
}

/// Pure-logic core plugin registry: manifest index + install/remove/update.
///
/// Platform loaders (desktop dlopen, Android .so, iOS bundled) consume
/// [installedCores]; this class never touches native code so it stays
/// unit-testable.
class CoreRegistry extends ChangeNotifier {
  CoreRegistry();

  final Map<String, CoreManifest> _catalog = {};
  final Map<String, String> _installed = {}; // id -> version
  final Map<String, String> _artifactSha = {}; // id -> verified sha256

  List<CoreManifest> get catalog =>
      _catalog.values.toList()..sort((a, b) => a.name.compareTo(b.name));

  List<CoreManifest> get installedCores =>
      _catalog.values.where((m) => _installed.containsKey(m.id)).toList()
        ..sort((a, b) => a.name.compareTo(b.name));

  bool isInstalled(String id) => _installed.containsKey(id);

  final Set<String> _userPackageIds = {};

  /// Cores installed from user packages (the package path, not the bundled
  /// catalog). Always rendered as **Unverified**: native code is opt-in,
  /// never auto-updated, and — until P7 signatures land — unsigned.
  bool isUserPackage(String id) => _userPackageIds.contains(id);

  /// Registers a user-installed package manifest: it joins the catalog (so
  /// it renders and resolves compatibility like any core) and is marked
  /// installed at its own declared version.
  void addUserPackage(CoreManifest m) {
    _catalog[m.id] = m;
    _installed[m.id] = m.version;
    _userPackageIds.add(m.id);
    notifyListeners();
  }

  CoreStatus statusOf(CoreManifest m) {
    if (m.blocked) return CoreStatus.blocked;
    final installed = _installed[m.id];
    if (installed == null) return CoreStatus.notInstalled;
    if (installed != m.version) return CoreStatus.updateAvailable;
    return CoreStatus.installed;
  }

  /// Resolves the single honest user-facing status for [m] on this device.
  CoreStatusInfo resolveStatus(
    CoreManifest m, {
    required bool needsDownload,
    String? unavailableReason,
    bool busy = false,
    String? failureMessage,
  }) {
    final installedSource = isUserPackage(m.id)
        ? 'Installed from a file'
        : needsDownload
        ? 'Download on demand · SHA-256 verified'
        : 'Bundled with ezCORE · installs offline';
    final deliverySource = needsDownload
        ? 'Download on demand · SHA-256 verified'
        : 'Bundled with ezCORE · installs offline';

    if (busy) {
      return CoreStatusInfo(
        kind: CoreStatusKind.installing,
        label: needsDownload ? 'Downloading…' : 'Installing…',
        source: needsDownload
            ? 'Downloading and verifying'
            : 'Installing from the app bundle',
        canInstall: false,
        canUpdate: false,
      );
    }
    switch (statusOf(m)) {
      case CoreStatus.blocked:
        return const CoreStatusInfo(
          kind: CoreStatusKind.blocked,
          label: 'On hold',
          source: 'Not offered in this release',
          canInstall: false,
          canUpdate: false,
        );
      case CoreStatus.updateAvailable:
        return CoreStatusInfo(
          kind: CoreStatusKind.updateAvailable,
          label: 'Update available',
          source: installedSource,
          canInstall: false,
          canUpdate: unavailableReason == null,
        );
      case CoreStatus.installed:
        if (m.biosRequired) {
          return CoreStatusInfo(
            kind: CoreStatusKind.needsBios,
            label: 'Ready · needs BIOS files',
            source: installedSource,
            canInstall: false,
            canUpdate: false,
          );
        }
        return CoreStatusInfo(
          kind: CoreStatusKind.ready,
          label: 'Ready',
          source: installedSource,
          canInstall: false,
          canUpdate: false,
        );
      case CoreStatus.notInstalled:
        if (failureMessage != null) {
          return CoreStatusInfo(
            kind: CoreStatusKind.downloadFailed,
            label: failureMessage,
            source: deliverySource,
            canInstall: unavailableReason == null,
            canUpdate: false,
          );
        }
        if (unavailableReason != null) {
          return CoreStatusInfo(
            kind: CoreStatusKind.unavailable,
            label: unavailableReason,
            source: 'Not available on this device',
            canInstall: false,
            canUpdate: false,
          );
        }
        if (needsDownload) {
          return CoreStatusInfo(
            kind: CoreStatusKind.downloadable,
            label: m.biosRequired
                ? 'Available to download · needs BIOS'
                : 'Available to download',
            source: deliverySource,
            canInstall: true,
            canUpdate: false,
          );
        }
        return CoreStatusInfo(
          kind: CoreStatusKind.bundled,
          label: m.biosRequired
              ? 'Included · needs BIOS'
              : 'Included · ready to install',
          source: deliverySource,
          canInstall: true,
          canUpdate: false,
        );
    }
  }

  /// Loads `id -> manifest JSON` pairs (from bundled assets or tests).
  /// Returns manifest validation errors keyed by id.
  Map<String, List<String>> loadCatalog(Map<String, String> jsonById) {
    final errors = <String, List<String>>{};
    for (final entry in jsonById.entries) {
      try {
        final m = CoreManifest.fromJson(
          json.decode(entry.value) as Map<String, dynamic>,
        );
        final problems = m.validate();
        if (problems.isNotEmpty) {
          errors[entry.key] = problems;
          continue;
        }
        _catalog[m.id] = m;
      } catch (e) {
        errors[entry.key] = ['unparseable manifest: $e'];
      }
    }
    notifyListeners();
    return errors;
  }

  /// Installs a core after verifying [expectedSha256] of the artifact.
  /// Throws [StateError] on policy violation or hash mismatch.
  void install(CoreManifest m, {required String expectedSha256}) {
    if (m.blocked) {
      throw StateError('${m.name} is on hold: ${m.blockedReason}');
    }
    final pinned = m.artifacts.values;
    if (pinned.isNotEmpty && !pinned.contains(expectedSha256)) {
      throw StateError('Artifact hash not pinned in manifest for ${m.id}');
    }
    _installed[m.id] = m.version;
    _artifactSha[m.id] = expectedSha256;
    notifyListeners();
  }

  void update(CoreManifest m, {required String expectedSha256}) {
    if (!isInstalled(m.id)) {
      throw StateError('${m.id} is not installed');
    }
    install(m, expectedSha256: expectedSha256);
  }

  /// Removes a core. Returns reclaimed bytes when [artifactBytes] known.
  int remove(String id, {int artifactBytes = 0}) {
    _installed.remove(id);
    _artifactSha.remove(id);
    _userPackageIds.remove(id);
    notifyListeners();
    return artifactBytes;
  }

  /// Cores able to open [extension] (installed only).
  List<CoreManifest> compatibleCores(String extension) {
    final ext = extension.toLowerCase().replaceFirst('.', '');
    return installedCores
        .where((m) => m.extensions.map((e) => e.toLowerCase()).contains(ext))
        .toList();
  }
}
