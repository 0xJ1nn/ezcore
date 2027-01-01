// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// Shared platform key, library naming, vault layout, and `.ezpin` sidecar
/// helpers used by discovery, staging, downloads, path resolution, and
/// package installation.
abstract final class CoreArtifactLayout {
  /// The running platform-arch key in manifest format (e.g. `linux-x64`,
  /// `macos-arm64`, `windows-x64`, `android-arm64`, `ios-arm64`).
  static String get platformKey =>
      Abi.current().toString().replaceAll('_', '-');

  /// Native library extension (without leading dot) for [platformKey]:
  /// `dll` on Windows, `dylib` on macOS/iOS, `so` elsewhere.
  static String libraryExtensionFor(String platformKey) {
    final key = platformKey.toLowerCase();
    if (key.startsWith('windows')) return 'dll';
    if (key.startsWith('macos') || key.startsWith('ios')) return 'dylib';
    return 'so';
  }

  /// Native library extension (without leading dot) for the running platform.
  static String get libraryExtension => libraryExtensionFor(platformKey);

  /// Native library suffix (with leading dot) for [platformKey].
  static String librarySuffixFor(String platformKey) =>
      '.${libraryExtensionFor(platformKey)}';

  /// Native library suffix (with leading dot) for the running platform.
  static String get librarySuffix => '.$libraryExtension';

  /// Directory for [coreId] inside a vault root (`<vault>/cores/<id>`).
  static Directory coreDir(Directory vaultRoot, String coreId) =>
      Directory('${vaultRoot.path}/cores/$coreId');

  /// Staged library file inside a vault root (`<vault>/cores/<id>/<id>.<ext>`).
  static File stagedLibrary(
    Directory vaultRoot,
    String coreId, {
    String? platformKey,
  }) {
    final ext = libraryExtensionFor(
      platformKey ?? CoreArtifactLayout.platformKey,
    );
    return File('${vaultRoot.path}/cores/$coreId/$coreId.$ext');
  }

  /// Candidate filenames for [coreId], in lookup order:
  /// `<id>_libretro.<ext>` first, then `<id>.<ext>`.
  static List<String> libraryCandidateNames(
    String coreId, {
    String? platformKey,
  }) {
    final ext = libraryExtensionFor(
      platformKey ?? CoreArtifactLayout.platformKey,
    );
    return ['${coreId}_libretro.$ext', '$coreId.$ext'];
  }

  /// Apple framework binary location inside a cores root directory:
  /// `<root>/<id>_libretro.framework/<id>_libretro.<ext>`.
  static File frameworkLibrary(
    Directory root,
    String coreId, {
    String? platformKey,
  }) {
    final suffix = librarySuffixFor(
      platformKey ?? CoreArtifactLayout.platformKey,
    );
    return File(
      '${root.path}/${coreId}_libretro.framework/${coreId}_libretro$suffix',
    );
  }

  /// Whether [fileName] matches a libretro core library for [coreId] on
  /// [platformKey].
  static bool isCoreLibraryFileName(
    String fileName,
    String coreId, {
    String? platformKey,
  }) {
    final suffix = librarySuffixFor(
      platformKey ?? CoreArtifactLayout.platformKey,
    );
    return fileName.endsWith('_libretro$suffix') || fileName == '$coreId$suffix';
  }

  /// Locates a core library for [coreId] inside [root].
  ///
  /// Checks `<id>_libretro.<ext>` then `<id>.<ext>`; for each name, looks in
  /// `<root>/<id>/` first, then flat in `<root>/`, and (when
  /// [includeFramework] is true) `<root>/<id>_libretro.framework/`.
  static File? findCoreLibrary(
    Directory root,
    String coreId, {
    String? platformKey,
    bool includeFramework = false,
  }) {
    for (final name in libraryCandidateNames(coreId, platformKey: platformKey)) {
      final sub = File('${root.path}/$coreId/$name');
      if (sub.existsSync()) return sub;
      final flat = File('${root.path}/$name');
      if (flat.existsSync()) return flat;
      if (includeFramework) {
        final fw = File('${root.path}/${coreId}_libretro.framework/$name');
        if (fw.existsSync()) return fw;
      }
    }
    return null;
  }

  /// Verification sidecar file for an artifact at [artifactPath].
  static File pinSidecar(String artifactPath) => File('$artifactPath.ezpin');

  /// Reads the JSON `.ezpin` sidecar for [artifactPath], or returns null if
  /// missing or unreadable.
  static Map<String, dynamic>? readPinSidecar(String artifactPath) {
    try {
      final file = pinSidecar(artifactPath);
      if (!file.existsSync()) return null;
      final decoded = json.decode(file.readAsStringSync());
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Whether [record] matches [pin] and the file metadata in [stat].
  static bool pinSidecarMatches(
    Map<String, dynamic> record,
    String pin,
    FileStat stat,
  ) {
    return (record['pin'] as String?)?.toLowerCase() == pin.toLowerCase() &&
        record['size'] == stat.size &&
        record['mtimeMs'] == stat.modified.millisecondsSinceEpoch;
  }

  /// Writes the `.ezpin` sidecar for [artifactPath]. Optional [sourceStat]
  /// records the bundled source metadata used by staging to skip unchanged
  /// copies. Write failures are ignored because the sidecar is an optimization.
  static void writePinSidecar(
    String artifactPath,
    String pin,
    FileStat stat, {
    FileStat? sourceStat,
  }) {
    try {
      final payload = <String, Object>{
        'pin': pin.toLowerCase(),
        'size': stat.size,
        'mtimeMs': stat.modified.millisecondsSinceEpoch,
        if (sourceStat != null) 'srcSize': sourceStat.size,
        if (sourceStat != null)
          'srcMtimeMs': sourceStat.modified.millisecondsSinceEpoch,
      };
      pinSidecar(artifactPath).writeAsStringSync(json.encode(payload));
    } catch (_) {
      // Sidecar is a pure optimization; verification already succeeded.
    }
  }

  /// Deletes [file] and its `.ezpin` sidecar so a stale sidecar never outlives
  /// the artifact it described.
  static Future<void> deleteArtifactWithSidecar(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
    try {
      final sidecar = pinSidecar(file.path);
      if (await sidecar.exists()) await sidecar.delete();
    } catch (_) {}
  }

  /// Synchronous variant of [deleteArtifactWithSidecar].
  static void deleteArtifactWithSidecarSync(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
    try {
      final sidecar = pinSidecar(file.path);
      if (sidecar.existsSync()) sidecar.deleteSync();
    } catch (_) {}
  }
}
