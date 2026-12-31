// SPDX-License-Identifier: MIT
//
// Installs a validated libretro core package into the local vault.
//
// Supports both single-file `.ezcore` / `.zip` packages and directory packages.
// All package requirements (manifest, schema, policy, licence, platform pin,
// library presence, and checksum verification) are evaluated in a single pass
// so every problem is reported together in plain language, never leaking raw
// filesystem paths or SHA-256 hashes to players.
//
// Platform invariants (see docs/PACKAGE_FORMAT.md §3-4):
//  * Package data never executes code and never fetches from the network.
//  * Untrusted native code is opt-in: staging a native library requires
//    explicit user consent ([PackageInstaller.install] / [installFile] with
//    `userConsented: true`).
//  * Staged bytes are sha256-verified against the manifest pin before they
//    leave the package; a pin mismatch is refused and stages nothing.
//  * Native code is never silently updated — an "Unverified" trust label
//    is always surfaced.
//
// No-network proof: this file imports only `dart:io` and `dart:convert` plus
// local services — no `package:*`, no `dart:html`, no HTTP/socket surface.
import 'dart:convert';
import 'dart:io';

import '../controls/package_layouts.dart';
import '../models/core_manifest.dart';
import 'core_artifact_layout.dart';
import 'core_package_archive.dart';
import 'core_package_validator.dart';
import 'core_system_data.dart';
import 'hash_verifier.dart';
import 'local_data_dir.dart';
import 'retro_info_parser.dart';

/// Outcome of [PackageInstaller.install] or [PackageInstaller.installFile].
///
/// [ok] is true only when the core was verified and staged into the vault.
/// [userMessage] is always a single plain-language sentence safe to display
/// directly to players, naming every problem found in one pass and never
/// containing filesystem paths or raw SHA-256 hashes.
class PackageInstallReport {
  PackageInstallReport({
    required this.ok,
    this.coreId,
    this.coreName,
    this.stagedPath,
    this.userMessage = '',
    List<String>? problems,
    List<String>? warnings,
    List<String>? errors,
    this.refusedCode,
  }) : problems = List<String>.unmodifiable(problems ?? <String>[]),
       warnings = List<String>.unmodifiable(warnings ?? <String>[]),
       errors = List<String>.unmodifiable(errors ?? <String>[]);

  /// True when the library was staged and verified into the vault.
  final bool ok;

  /// The manifest `id` of the core, when readable.
  final String? coreId;

  /// The human-readable manifest `name` of the core, when readable.
  final String? coreName;

  /// Absolute path where the library was staged (null on refusal).
  final String? stagedPath;

  /// One plain-language sentence suitable for players (no paths or hashes).
  final String userMessage;

  /// Individual plain-language problems found during single-pass validation.
  final List<String> problems;

  /// Non-fatal, informational concerns (for example the Unverified trust
  /// label).
  final List<String> warnings;

  /// Diagnostic failure entries. Empty when [ok] is true. Never contains raw
  /// filesystem paths or 64-character SHA-256 hashes.
  final List<String> errors;

  /// Stable reason code when the install was refused (null on success).
  ///
  /// Values: `corrupt_archive`, `unsafe_archive`, `encrypted_archive`,
  /// `unsupported_compression`, `unreadable_archive`, `too_large`,
  /// `core_blocked`, `missing_manifest`, `validation_failed`,
  /// `missing_licence`, `no_artifact_pin`, `no_library`, `pin_mismatch`,
  /// `consent_required`.
  final String? refusedCode;

  @override
  String toString() =>
      'PackageInstallReport(ok=$ok, coreId=$coreId, stagedPath=$stagedPath, '
      'errors=${errors.length}, warnings=${warnings.length}, '
      'refusedCode=$refusedCode)';
}

/// Installs libretro core packages (`.ezcore` / `.zip` archives or package
/// directories) into the local vault.
class PackageInstaller {
  PackageInstaller({HashVerifier? hashes})
    : _hashes = hashes ?? const DartHashVerifier();

  final HashVerifier _hashes;

  static final RegExp _hexPin = RegExp(r'^[0-9a-fA-F]{64}$');
  static final RegExp _checksumLine = RegExp(r'^([0-9a-fA-F]{64})\s+[* ]?(.+)$');

  /// The current platform-arch key, e.g. `linux-x64`, `macos-arm64`.
  static String get platformKey => CoreArtifactLayout.platformKey;

  /// Native library extension for the running platform: `so`, `dylib`, `dll`.
  static String get libraryExtension => CoreArtifactLayout.libraryExtension;

  /// Installs either a single-file `.ezcore`/`.zip` package or a directory
  /// package at [path].
  Future<PackageInstallReport> installPath(
    String path, {
    required bool userConsented,
    Directory? vaultOverride,
    int? maxPackageBytes,
  }) {
    if (FileSystemEntity.isDirectorySync(path)) {
      return install(
        Directory(path),
        userConsented: userConsented,
        vaultOverride: vaultOverride,
        maxPackageBytes: maxPackageBytes,
      );
    }
    return installFile(
      File(path),
      userConsented: userConsented,
      vaultOverride: vaultOverride,
      maxPackageBytes: maxPackageBytes,
    );
  }

  /// Validates and installs a single-file `.ezcore` or `.zip` core package.
  ///
  /// The archive is extracted safely into an isolated temporary folder,
  /// validated in a single pass, verified against its checksums and platform
  /// pin, staged into the vault when [userConsented] is true, and the temporary
  /// folder is always removed before returning.
  Future<PackageInstallReport> installFile(
    File packageFile, {
    required bool userConsented,
    Directory? vaultOverride,
    int? maxPackageBytes,
  }) async {
    if (!await packageFile.exists()) {
      return _refusal(
        code: 'unreadable_archive',
        problems: const ['the package file could not be opened'],
      );
    }

    Directory? unpackDir;
    try {
      unpackDir = await Directory.systemTemp.createTemp('ezcore_pkg_unpack_');
      await CorePackageArchive.extract(
        packageFile,
        unpackDir,
        maxBytes: maxPackageBytes ?? CorePackageArchive.defaultMaxBytes,
      );
      return await _installDirectory(
        unpackDir,
        userConsented: userConsented,
        vaultOverride: vaultOverride,
        maxPackageBytes: maxPackageBytes,
        checkDirectoryName: false,
      );
    } on CorePackageArchiveException catch (e) {
      return _refusal(code: e.code, problems: [e.problem]);
    } finally {
      if (unpackDir != null) {
        try {
          if (await unpackDir.exists()) {
            await unpackDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    }
  }

  /// Installs the core package at [package] into the vault.
  ///
  /// If [package.path] points to a `.ezcore` or `.zip` file on disk, it is
  /// handled as a single-file archive via [installFile].
  Future<PackageInstallReport> install(
    Directory package, {
    required bool userConsented,
    Directory? vaultOverride,
    int? maxPackageBytes,
  }) async {
    if (CorePackageArchive.isArchivePath(package.path) &&
        await File(package.path).exists()) {
      return installFile(
        File(package.path),
        userConsented: userConsented,
        vaultOverride: vaultOverride,
        maxPackageBytes: maxPackageBytes,
      );
    }
    return _installDirectory(
      package,
      userConsented: userConsented,
      vaultOverride: vaultOverride,
      maxPackageBytes: maxPackageBytes,
      checkDirectoryName: true,
    );
  }

  Future<PackageInstallReport> _installDirectory(
    Directory package, {
    required bool userConsented,
    Directory? vaultOverride,
    int? maxPackageBytes,
    required bool checkDirectoryName,
  }) async {
    final problems = <String>[];
    final errors = <String>[];
    final warnings = <String>[];
    String? refusedCode;

    void setCode(String code) {
      refusedCode ??= code;
    }

    if (!await package.exists()) {
      return _refusal(
        code: 'unreadable_archive',
        problems: const ['the package could not be opened'],
      );
    }

    final manifestFile = File('${package.path}/manifest.json');
    final licenceFiles = _findLicenceFiles(package);
    final hasManifest = await manifestFile.exists();

    if (!hasManifest) {
      setCode('missing_manifest');
      problems.add('manifest.json is missing');
      errors.add('package is missing manifest.json');
      if (licenceFiles.isEmpty) {
        problems.add('licence information is missing');
      }
      if (!_hasAnyPlatformLibrary(package)) {
        problems.add('the core library for this device is missing');
      }
      final scan = await PackageValidationReport.validate(
        package,
        maxPackageBytes: maxPackageBytes,
        checkDirectoryName: checkDirectoryName,
      );
      _appendTreeScanProblems(scan, problems);
      return _refusal(
        code: refusedCode!,
        problems: problems,
        errors: errors,
        warnings: warnings,
      );
    }

    // Run structural + policy validation and collect every issue in one pass.
    final validation = await PackageValidationReport.validate(
      package,
      maxPackageBytes: maxPackageBytes,
      checkDirectoryName: checkDirectoryName,
    );
    warnings.addAll(validation.warnings);

    Map<String, dynamic>? rawManifest;
    try {
      final decoded = jsonDecode(await manifestFile.readAsString());
      if (decoded is Map<String, dynamic>) {
        rawManifest = decoded;
      }
    } catch (_) {
      // Already captured by PackageValidationReport.validate.
    }

    if (!validation.ok) {
      setCode('validation_failed');
      errors.addAll(validation.errors);
      _appendValidationProblems(validation.errors, problems);
    }

    if (rawManifest == null) {
      if (licenceFiles.isEmpty) {
        problems.add('licence information is missing');
      }
      if (!_hasAnyPlatformLibrary(package)) {
        problems.add('the core library for this device is missing');
      }
      return _refusal(
        code: refusedCode ?? 'validation_failed',
        problems: problems,
        errors: errors,
        warnings: warnings,
      );
    }

    final manifest = CoreManifest.fromJson(rawManifest);
    final id = manifest.id;
    final coreName = manifest.name.isNotEmpty ? manifest.name : null;

    // Policy gates: legal holds are always refused; license-gated cores warn.
    final blockedReason = rawManifest['blocked_reason'];
    if (blockedReason is String && blockedReason.isNotEmpty) {
      return _refusal(
        code: 'core_blocked',
        coreId: id.isNotEmpty ? id : null,
        coreName: coreName,
        problems: const ['this core is on hold and cannot be installed'],
        errors: ['Core "$id" is a legal hold and cannot be installed.'],
        warnings: warnings,
      );
    }

    final gatedReason = rawManifest['gated_reason'];
    if (gatedReason is String && gatedReason.isNotEmpty) {
      warnings.add(
        "License-gated core '$id': the project distributes the build recipe "
        'only, never binaries — you are responsible for holding the rights '
        'to this build.',
      );
    }

    if (id.isNotEmpty) {
      warnings.addAll(_parseInfoWarnings(package, id));
    }

    final signature = rawManifest['signature'];
    if (signature == null || signature == 'dev-unsigned') {
      warnings.add(
        "Unverified: core '$id' has no trusted signature — native code is "
        'opt-in, never auto-updated, and runs only with your consent.',
      );
    }

    // Licence check: satisfied by a licence file OR manifest license metadata.
    final hasManifestLicense = manifest.license.trim().isNotEmpty;
    if (licenceFiles.isEmpty && !hasManifestLicense) {
      setCode('missing_licence');
      problems.add('licence information is missing');
      errors.add('package is missing a licence file or licence metadata');
    }

    // Platform support / artifact pin check.
    final pin = manifest.artifacts[platformKey];
    if (pin == null) {
      setCode('no_artifact_pin');
      problems.add('it is not built for this device');
      errors.add('manifest has no artifact pin for this platform');
    }

    // Platform library presence check (checked even when pin is missing so all
    // problems surface in one pass).
    final library = id.isNotEmpty
        ? CoreArtifactLayout.findCoreLibrary(package, id)
        : null;
    if (library == null) {
      setCode('no_library');
      problems.add('the core library for this device is missing');
      errors.add('no platform library found for this device');
    }

    // Pin & checksum verification (never leaks raw SHA-256 hashes).
    var verificationFailed = false;
    if (library != null && pin != null && _hexPin.hasMatch(pin)) {
      final expected = pin.toLowerCase();
      final actual = (await _hashes.sha256File(library.path)).toLowerCase();
      if (actual != expected) {
        verificationFailed = true;
      }
    }
    if (!verificationFailed) {
      final checksumsOk = await _verifyOptionalChecksumFiles(package);
      if (!checksumsOk) {
        verificationFailed = true;
      }
    }
    if (verificationFailed) {
      setCode('pin_mismatch');
      problems.add('the core library failed verification');
      errors.add('core failed verification');
    }

    if (problems.isNotEmpty) {
      return _refusal(
        code: refusedCode ?? 'validation_failed',
        coreId: id.isNotEmpty ? id : null,
        coreName: coreName,
        problems: problems,
        errors: errors,
        warnings: warnings,
      );
    }

    // Consent gate: native code is opt-in and never staged without consent.
    if (userConsented != true) {
      return _refusal(
        code: 'consent_required',
        coreId: id,
        coreName: coreName,
        problems: const ['explicit confirmation is required'],
        errors: ['native code staging requires explicit user consent'],
        warnings: warnings,
      );
    }

    // Stage the verified library into the vault and re-verify in place.
    final vaultRoot =
        vaultOverride ?? Directory(PlatformLocalDataDirProvider.path());
    final staged = CoreArtifactLayout.stagedLibrary(vaultRoot, id);
    await staged.create(recursive: true);
    await library!.copy(staged.path);

    if (!await verifyPinnedFile(staged.path, pin!, hashes: _hashes)) {
      await CoreArtifactLayout.deleteArtifactWithSidecar(staged);
      return _refusal(
        code: 'pin_mismatch',
        coreId: id,
        coreName: coreName,
        problems: const ['the core library failed verification'],
        errors: ['staged core failed verification'],
        warnings: warnings,
      );
    }

    final coreDir = CoreArtifactLayout.coreDir(vaultRoot, id);
    await manifestFile.copy('${coreDir.path}/manifest.json');
    for (final licence in licenceFiles) {
      final name = _baseName(licence.path);
      if (name.isNotEmpty) {
        await licence.copy('${coreDir.path}/$name');
      }
    }

    final infoFile = File('${package.path}/info/$id.info');
    if (await infoFile.exists()) {
      final infoDir = Directory('${coreDir.path}/info');
      await infoDir.create(recursive: true);
      await infoFile.copy('${infoDir.path}/$id.info');
    }

    final layouts = readLayoutDir(
      Directory('${package.path}/layouts'),
      allowedSystems: manifest.systems,
    ).layouts;
    final layoutDir = Directory('${coreDir.path}/layouts');
    if (await layoutDir.exists()) await layoutDir.delete(recursive: true);
    if (layouts.isNotEmpty) {
      await layoutDir.create(recursive: true);
      for (final (file, _) in layouts) {
        await File('${package.path}/layouts/$file')
            .copy('${layoutDir.path}/$file');
      }
    }

    final systemCopy = await copySystemData(
      from: Directory('${package.path}/system'),
      to: Directory('${coreDir.path}/system'),
      coreId: id,
      version: manifest.version,
      declared: manifest.systemData,
      biosFiles: manifest.biosFiles,
    );
    warnings.addAll(systemCopy.errors);
    warnings.addAll(systemCopy.warnings);

    final displayName = coreName ?? id;
    return PackageInstallReport(
      ok: true,
      coreId: id,
      coreName: coreName,
      stagedPath: staged.path,
      userMessage: '$displayName installed (unverified).',
      warnings: warnings,
    );
  }

  Future<bool> _verifyOptionalChecksumFiles(Directory package) async {
    for (final name in const ['checksums.txt', 'SHA256SUMS', 'SHA256SUMS.txt']) {
      final file = File('${package.path}/$name');
      if (!await file.exists()) continue;
      if (!await _verifyTextChecksums(package, file)) return false;
    }
    final jsonFile = File('${package.path}/checksums.json');
    if (await jsonFile.exists()) {
      if (!await _verifyJsonChecksums(package, jsonFile)) return false;
    }
    return true;
  }

  Future<bool> _verifyTextChecksums(Directory package, File checksumFile) async {
    try {
      final lines = await checksumFile.readAsLines();
      for (final raw in lines) {
        final line = raw.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        final match = _checksumLine.firstMatch(line);
        if (match == null) return false;
        final expected = match.group(1)!.toLowerCase();
        final rel = match.group(2)!.trim();
        if (!await _verifyRelativeFileHash(package, rel, expected)) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _verifyJsonChecksums(Directory package, File checksumFile) async {
    try {
      final decoded = jsonDecode(await checksumFile.readAsString());
      if (decoded is! Map) return false;
      for (final entry in decoded.entries) {
        final rel = entry.key;
        final expected = entry.value;
        if (rel is! String || expected is! String || !_hexPin.hasMatch(expected)) {
          return false;
        }
        if (!await _verifyRelativeFileHash(package, rel, expected.toLowerCase())) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _verifyRelativeFileHash(
    Directory package,
    String relativePath,
    String expectedLowerHex,
  ) async {
    final cleaned = relativePath.startsWith('./')
        ? relativePath.substring(2)
        : relativePath;
    if (cleaned.isEmpty ||
        cleaned.startsWith('/') ||
        cleaned.startsWith(r'\') ||
        cleaned.contains('\x00') ||
        RegExp(r'^[A-Za-z]:').hasMatch(cleaned)) {
      return false;
    }
    final parts = cleaned.split(RegExp(r'[/\\]'));
    if (parts.any((p) => p.isEmpty || p == '.' || p == '..')) {
      return false;
    }
    final target = File(
      '${package.path}${Platform.pathSeparator}'
      '${parts.join(Platform.pathSeparator)}',
    );
    final rootPrefix = '${package.absolute.path}${Platform.pathSeparator}';
    if (!target.absolute.path.startsWith(rootPrefix)) return false;
    if (!await target.exists()) return false;
    final actual = (await _hashes.sha256File(target.path)).toLowerCase();
    return actual == expectedLowerHex;
  }

  static List<File> _findLicenceFiles(Directory package) {
    final found = <File>[];
    void scanDir(Directory dir) {
      if (!dir.existsSync()) return;
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final lower = _baseName(entity.path).toLowerCase();
        if (lower.startsWith('license') ||
            lower.startsWith('licence') ||
            lower.startsWith('notice') ||
            lower.startsWith('copying')) {
          try {
            if (entity.lengthSync() > 0) found.add(entity);
          } catch (_) {}
        }
      }
    }

    scanDir(package);
    scanDir(Directory('${package.path}/licenses'));
    scanDir(Directory('${package.path}/LICENSES'));
    return found;
  }

  static bool _hasAnyPlatformLibrary(Directory package) {
    final suffix = CoreArtifactLayout.librarySuffix;
    try {
      for (final entity in package.listSync(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith(suffix)) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  static void _appendTreeScanProblems(
    PackageValidationReport scan,
    List<String> problems,
  ) {
    for (final err in scan.errors) {
      if (err.contains('symlink')) {
        _addUnique(problems, 'the package contains unsafe links');
      } else if (err.contains('size cap')) {
        _addUnique(problems, 'the package is too large');
      }
    }
  }

  static void _appendValidationProblems(
    List<String> validationErrors,
    List<String> problems,
  ) {
    for (final err in validationErrors) {
      if (err.contains('symlink')) {
        _addUnique(problems, 'the package contains unsafe links');
      } else if (err.contains('package exceeds size cap')) {
        _addUnique(problems, 'the package is too large');
      } else if (err.contains('system/')) {
        _addUnique(problems, 'system data inside the package is not valid');
      } else if (err.contains('layout')) {
        _addUnique(problems, 'control layouts inside the package are not valid');
      } else {
        _addUnique(problems, 'manifest.json is not valid');
      }
    }
  }

  static void _addUnique(List<String> list, String item) {
    if (!list.contains(item)) list.add(item);
  }

  static PackageInstallReport _refusal({
    required String code,
    required List<String> problems,
    String? coreId,
    String? coreName,
    List<String>? errors,
    List<String>? warnings,
  }) {
    final uniqueProblems = <String>[];
    for (final p in problems) {
      _addUnique(uniqueProblems, p);
    }
    final userMessage = formatProblems(uniqueProblems);
    final diagnosticErrors = (errors != null && errors.isNotEmpty)
        ? errors
        : <String>[userMessage];
    return PackageInstallReport(
      ok: false,
      coreId: coreId,
      coreName: coreName,
      userMessage: userMessage,
      problems: uniqueProblems,
      errors: diagnosticErrors,
      warnings: warnings,
      refusedCode: code,
    );
  }

  /// Combines all problems discovered in a single pass into one plain sentence
  /// for the player.
  static String formatProblems(List<String> problems) {
    if (problems.isEmpty) return 'Could not install this core.';
    return 'Could not install this core: ${problems.join('; ')}.';
  }

  static String _baseName(String path) =>
      path.split(RegExp(r'[\\/]')).lastWhere((s) => s.isNotEmpty, orElse: () => '');

  /// Best-effort parse of `info/<id>.info`; returns the parser's own warnings
  /// (empty for well-formed metadata). Never throws.
  static List<String> _parseInfoWarnings(Directory package, String id) {
    final info = File('${package.path}/info/$id.info');
    if (!info.existsSync()) return <String>[];
    try {
      final parsed = RetroInfo.parse(info.readAsStringSync());
      return parsed.warnings.toList();
    } catch (_) {
      return <String>['Could not read the core info metadata.'];
    }
  }
}
