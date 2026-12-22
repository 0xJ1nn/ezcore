// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import '../models/core_manifest.dart';
import 'checksums.dart';
import 'local_data_dir.dart';

/// What is at one declared system file's place.
enum SystemFileStatus {
  /// The file (or, for a directory entry, at least one file in it) is there
  /// and matches the checksum the core's documentation publishes, or the
  /// documentation publishes none.
  found,

  /// Nothing is there.
  missing,

  /// Something is there, but it is not the dump this core accepts.
  wrongChecksum,
}

/// One line of the BIOS report: the manifest entry and what was found.
class SystemFileReport {
  const SystemFileReport({
    required this.file,
    required this.status,
    this.actualMd5 = '',
    this.actualSha1 = '',
    this.actualSize = 0,
    this.foundAs = '',
  });

  final SystemFile file;
  final SystemFileStatus status;

  /// Checksums of the file that is there (empty when missing).
  final String actualMd5;
  final String actualSha1;
  final int actualSize;

  /// The real name of the matched file when it differs from the declared one
  /// (a directory entry lists what it found; a renamed dump keeps its name).
  final String foundAs;

  bool get satisfied =>
      status == SystemFileStatus.found || !file.required;

  bool get required => file.required;
}

/// BIOS and firmware presence for one core, per file and system.
class BiosReport {
  const BiosReport({
    required this.coreId,
    required this.coreName,
    required this.files,
    required this.systemDir,
    this.coreRequires = false,
  });

  final String coreId;
  final String coreName;
  final List<SystemFileReport> files;

  /// Absolute system folder every dump goes into.
  final String systemDir;

  /// The core's manifest marks BIOS as required (`bios_required`): then every
  /// declared file is needed, not only the entries marked `required`.
  final bool coreRequires;

  bool _needed(SystemFileReport f) => f.required || coreRequires;

  /// Every needed file is present (nothing required is missing).
  bool get satisfied => files.every(
    (f) => f.status == SystemFileStatus.found || !_needed(f),
  );

  /// At least one declared entry is required.
  bool get required => files.any(_needed);

  /// Declared entries the core cannot start without that are not there.
  List<SystemFileReport> get missingRequired => [
    for (final f in files)
      if (_needed(f) && f.status == SystemFileStatus.missing) f,
  ];

  /// Entries that are present but are the wrong dump.
  List<SystemFileReport> get wrong => [
    for (final f in files)
      if (f.status == SystemFileStatus.wrongChecksum) f,
  ];

  List<SystemFileReport> get missing => [
    for (final f in files)
      if (f.status == SystemFileStatus.missing) f,
  ];

  /// Some file is there and accepted.
  bool get anyFound => files.any((f) => f.status == SystemFileStatus.found);

  /// Where [file] goes, absolute.
  String pathOf(SystemFile file) => '$systemDir/${file.path}';

  /// One plain sentence naming what blocks a launch; empty when nothing does.
  String get guidance {
    if (satisfied) return '';
    final paths = missingRequired.map((f) => pathOf(f.file)).join(', ');
    return 'Missing BIOS for $coreId: $paths. '
        'Place your dumps there (files stay on this device).';
  }
}

/// Reads a file's bytes once and digests them; injectable so tests never
/// touch disk and never need a real dump.
typedef FileReader = Future<List<int>> Function(String path);
/// Lists a directory's regular files (empty when it is not one).
typedef DirLister = List<String> Function(String path);

bool _defaultFileExists(String path) => File(path).existsSync();

Future<List<int>> _defaultReadFile(String path) => File(path).readAsBytes();

/// A directory entry counts only when it contains at least one file, so an
/// empty `pcsx2/bios` folder does not satisfy a BIOS requirement.
List<String> _defaultListDir(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) return const [];
  return [
    for (final entity in dir.listSync())
      if (entity is File) entity.path,
  ];
}

/// Checks the BIOS and firmware files a core declares against the system
/// folder.
///
/// Pure logic over injected [fileExists]/[readFile]/[listDir] plus a thin
/// dir-resolved wrapper, so unit tests never touch disk. Each declared file is
/// reported as found, missing or wrong checksum; a file with a published
/// checksum is only accepted when its content matches.
class BiosCheck {
  BiosCheck({
    LocalDataDirProvider? dirs,
    bool Function(String path)? fileExists,
    FileReader? readFile,
    DirLister? listDir,
  }) : _dirs = dirs ?? PlatformLocalDataDirProvider(),
       _fileExists = fileExists ?? _defaultFileExists,
       _readFile = readFile ?? _defaultReadFile,
       _listDir = listDir ?? _defaultListDir;

  final LocalDataDirProvider _dirs;
  final bool Function(String path) _fileExists;
  final FileReader _readFile;
  final DirLister _listDir;

  static String systemDirOf(LocalDataDirProvider dirs) =>
      '${dirs.localDataDirPath()}/system';

  /// Checks [manifest] against the system folder.
  ///
  /// Legacy `bios_files` entries that have no `system_files` entry are still
  /// checked by presence, so a core whose manifest declares files the older
  /// way keeps its gate.
  Future<BiosReport> check(CoreManifest manifest) async {
    final dir = systemDirOf(_dirs);
    final declared = <SystemFile>[
      ...manifest.systemFiles,
      for (final name in manifest.biosFiles)
        if (manifest.systemFiles.every((f) => f.path != name))
          SystemFile(path: name, required: manifest.biosRequired),
    ];
    final reports = <SystemFileReport>[];
    for (final file in declared) {
      reports.add(await _checkOne(dir, file));
    }
    return BiosReport(
      coreId: manifest.id,
      coreName: manifest.name,
      files: reports,
      systemDir: dir,
      coreRequires: manifest.biosRequired,
    );
  }

  /// Checks one file at [path] against [expected], so the add-files flow can
  /// decide before it writes anything.
  Future<SystemFileReport> checkFile(String path, SystemFile expected) =>
      _describe(path, expected, isDirectory: false);

  Future<SystemFileReport> _checkOne(String dir, SystemFile file) async {
    final path = '$dir/${file.path}';
    // A declared path may be a plain file or a folder the core reads dumps
    // from ("pcsx2/bios"); whichever it is, an empty folder is not a dump.
    final inside = _listDir(path);
    if (inside.isNotEmpty) return _describe(path, file, isDirectory: true);
    if (_fileExists(path)) return _describe(path, file, isDirectory: false);
    return SystemFileReport(file: file, status: SystemFileStatus.missing);
  }

  Future<SystemFileReport> _describe(
    String path,
    SystemFile file, {
    required bool isDirectory,
  }) async {
    if (isDirectory) {
      // A directory entry ("pcsx2/bios") accepts any file inside whose
      // content matches the published checksum.
      var firstMd5 = '';
      var firstSha1 = '';
      var firstSize = 0;
      var firstName = '';
      for (final filePath in _listDir(path)) {
        final name = filePath.split(RegExp(r'[\\/]')).last;
        final digest = await _digest(filePath);
        if (digest == null) continue;
        firstMd5 = firstMd5.isEmpty ? digest.md5 : firstMd5;
        firstSha1 = firstSha1.isEmpty ? digest.sha1 : firstSha1;
        firstSize = firstSize == 0 ? digest.size : firstSize;
        firstName = firstName.isEmpty ? name : firstName;
        if (_matches(file, digest)) {
          return SystemFileReport(
            file: file,
            status: SystemFileStatus.found,
            actualMd5: digest.md5,
            actualSha1: digest.sha1,
            actualSize: digest.size,
            foundAs: name,
          );
        }
      }
      final anyFile = _listDir(path).isNotEmpty;
      return SystemFileReport(
        file: file,
        status: anyFile
            ? SystemFileStatus.wrongChecksum
            : SystemFileStatus.missing,
        actualMd5: firstMd5,
        actualSha1: firstSha1,
        actualSize: firstSize,
        foundAs: firstName,
      );
    }
    final digest = await _digest(path);
    if (digest == null) {
      return SystemFileReport(file: file, status: SystemFileStatus.missing);
    }
    return SystemFileReport(
      file: file,
      status: _matches(file, digest)
          ? SystemFileStatus.found
          : SystemFileStatus.wrongChecksum,
      actualMd5: digest.md5,
      actualSha1: digest.sha1,
      actualSize: digest.size,
    );
  }

  Future<FileDigest?> _digest(String path) async {
    try {
      return digestBytes(await _readFile(path));
    } catch (_) {
      return null;
    }
  }

  /// A file with no published checksum is accepted on presence; one with a
  /// published checksum must match it (MD5 when given, else SHA-1).
  static bool _matches(SystemFile file, FileDigest digest) {
    if (file.md5.isNotEmpty) return digest.md5 == file.md5;
    if (file.sha1.isNotEmpty) return digest.sha1 == file.sha1;
    return true;
  }
}
