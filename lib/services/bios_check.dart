// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import '../models/core_manifest.dart';
import 'checksums.dart';
import 'local_data_dir.dart';

/// What is at one declared system file's place.
enum SystemFileStatus {
  /// The file (or, for a folder entry, at least one file in it) is there and
  /// matches the checksum the core's documentation publishes, or the
  /// documentation publishes none.
  found,

  /// Nothing is there.
  missing,

  /// Something is there, but it is not the dump this core accepts. A warning:
  /// the player may still use it (they confirmed it), so it never blocks.
  wrongChecksum,
}

/// One line of the BIOS report: the manifest entry and what was found.
class SystemFileReport {
  const SystemFileReport({
    required this.file,
    required this.status,
    this.actualMd5 = '',
    this.actualSize = 0,
  });

  final SystemFile file;
  final SystemFileStatus status;

  /// MD5 of the file that is there (empty when missing or not hashed).
  final String actualMd5;
  final int actualSize;

  /// The file is absent.
  bool get missing => status == SystemFileStatus.missing;

  /// The file is there (right dump or not).
  bool get present => status != SystemFileStatus.missing;
}

/// BIOS and firmware presence for one core, per file and system.
class BiosReport {
  const BiosReport({
    required this.coreId,
    required this.coreName,
    required this.files,
    required this.systemDir,
  });

  final String coreId;
  final String coreName;
  final List<SystemFileReport> files;

  /// Absolute system folder every dump goes into.
  final String systemDir;

  /// One representative per needed entry: a group counts once, and is
  /// reported satisfied when any member is present.
  List<SystemFileReport> get _needed {
    final out = <SystemFileReport>[];
    final groups = <String, List<SystemFileReport>>{};
    for (final f in files) {
      if (!f.file.required) continue;
      if (f.file.group.isEmpty) {
        out.add(f);
      } else {
        groups.putIfAbsent(f.file.group, () => []).add(f);
      }
    }
    for (final members in groups.values) {
      final present = members.where((f) => f.present).toList();
      out.add(present.isNotEmpty ? present.first : members.first);
    }
    return out;
  }

  /// Every needed file is there. A checksum mismatch does not count against
  /// this: only an absent file blocks a launch.
  bool get satisfied => _needed.every((f) => f.present);

  /// At least one entry is required.
  bool get required => files.any((f) => f.file.required);

  /// Needed entries that are absent, one per file or group.
  List<SystemFileReport> get missingRequired => [
    for (final f in _needed)
      if (f.missing) f,
  ];

  /// Entries that are present but are the wrong dump (a warning only).
  List<SystemFileReport> get wrong => [
    for (final f in files)
      if (f.status == SystemFileStatus.wrongChecksum) f,
  ];

  List<SystemFileReport> get missing => [
    for (final f in files)
      if (f.missing) f,
  ];

  /// Where [file] goes: the file itself, or the folder for a folder entry.
  String pathOf(SystemFile file) => '$systemDir/${file.path}';

  /// One plain sentence naming what blocks a launch and where it goes; empty
  /// when nothing does.
  String get guidance {
    if (satisfied) return '';
    final what = missingRequired
        .map((f) {
          final group = f.file.group;
          if (group.isEmpty) return pathOf(f.file);
          final choices = files
              .where((o) => o.file.group == group)
              .map((o) => pathOf(o.file))
              .join(' or ');
          return 'one of $choices';
        })
        .join(', ');
    return 'Missing BIOS for $coreId: $what. '
        'Add it from the BIOS screen (files stay on this device).';
  }
}

/// Reads a file's bytes once and digests them; injectable so tests never
/// touch disk and never need a real dump.
typedef FileReader = Future<List<int>> Function(String path);

/// Lists a directory's regular files (empty when it is not one).
typedef DirLister = List<String> Function(String path);

/// Largest file that can be a BIOS or firmware dump. Anything bigger is a disc
/// image or an archive, and is never read into memory to be hashed.
const maxSystemFileBytes = 16 * 1024 * 1024;

bool _defaultFileExists(String path) => File(path).existsSync();

Future<List<int>> _defaultReadFile(String path) async {
  final file = File(path);
  // Read the head only: enough to hash a real dump, bounded for anything else.
  final raf = await file.open();
  final length = await raf.length();
  final bytes = await raf.read(
    length > maxSystemFileBytes ? maxSystemFileBytes : length,
  );
  await raf.close();
  return bytes;
}

/// A folder entry counts only when it contains at least one file, so an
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
/// dir-resolved wrapper, so unit tests never touch disk. Two jobs, with
/// different costs:
///  - [check] answers "can this core start?": presence only, no file is read,
///    because that runs on every launch;
///  - [checkContent] hashes one file, for the BIOS screen and the add flow.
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

  /// Presence report for [manifest]: nothing is read or hashed.
  ///
  /// `system_files` decides wherever it declares a file. A name that only the
  /// older flat `bios_files` list has is still checked by presence, so a core
  /// (or a package installed by hand) that declares BIOS the old way keeps
  /// its gate; a shipped manifest may not mix the two, which
  /// system_files_manifest_test.dart enforces.
  Future<BiosReport> check(CoreManifest manifest) async {
    final dir = systemDirOf(_dirs);
    final declared = <SystemFile>[
      ...manifest.systemFiles,
      for (final name in manifest.biosFiles)
        if (manifest.systemFiles.every((f) => f.path != name))
          SystemFile(path: name, required: manifest.biosRequired),
    ];
    final reports = <SystemFileReport>[
      for (final file in declared) _presence(dir, file),
    ];
    return BiosReport(
      coreId: manifest.id,
      coreName: manifest.name,
      files: reports,
      systemDir: dir,
    );
  }

  SystemFileReport _presence(String dir, SystemFile file) {
    final path = '$dir/${file.path}';
    // A dump may be a file, or a folder the core reads dumps from; either way
    // an empty folder is not a dump.
    final present = _fileExists(path) || _listDir(path).isNotEmpty;
    return SystemFileReport(
      file: file,
      status: present ? SystemFileStatus.found : SystemFileStatus.missing,
    );
  }

  /// Hashes the file at [path] against [expected]'s published checksum.
  ///
  /// A file over [maxSystemFileBytes] is never read and counts as a mismatch.
  /// With no published checksum the file is accepted on presence.
  Future<SystemFileReport> checkContent(
    String path,
    SystemFile expected,
  ) async {
    // Nothing to compare against: presence is the whole answer, and the file
    // is never read.
    if (!expected.hasChecksum) {
      return SystemFileReport(
        file: expected,
        status: _fileExists(path)
            ? SystemFileStatus.found
            : SystemFileStatus.missing,
      );
    }
    final digest = await _digest(path);
    if (digest == null) {
      // Unreadable, or larger than a dump can be: there, but not accepted.
      return SystemFileReport(
        file: expected,
        status: _fileExists(path)
            ? SystemFileStatus.wrongChecksum
            : SystemFileStatus.missing,
      );
    }
    return SystemFileReport(
      file: expected,
      status: _matches(expected, digest)
          ? SystemFileStatus.found
          : SystemFileStatus.wrongChecksum,
      actualMd5: digest.md5,
      actualSize: digest.size,
    );
  }

  /// Checks a core's files with their contents, for the BIOS screen.
  Future<BiosReport> checkAllContent(CoreManifest manifest) async {
    final dir = systemDirOf(_dirs);
    final reports = <SystemFileReport>[];
    for (final file in manifest.systemFiles) {
      reports.add(await _checkOneContent(dir, file));
    }
    return BiosReport(
      coreId: manifest.id,
      coreName: manifest.name,
      files: reports,
      systemDir: dir,
    );
  }

  Future<SystemFileReport> _checkOneContent(String dir, SystemFile file) async {
    final path = '$dir/${file.path}';
    if (file.folder) {
      final inside = _listDir(path);
      if (inside.isEmpty) {
        return SystemFileReport(file: file, status: SystemFileStatus.missing);
      }
      // Any dump inside whose content matches satisfies the folder.
      SystemFileReport? first;
      for (final filePath in inside) {
        final report = await checkContent(filePath, file);
        if (report.status == SystemFileStatus.found) return report;
        first ??= report;
      }
      return SystemFileReport(
        file: file,
        status: SystemFileStatus.wrongChecksum,
        actualMd5: first?.actualMd5 ?? '',
        actualSize: first?.actualSize ?? 0,
      );
    }
    if (!_fileExists(path)) {
      return SystemFileReport(file: file, status: SystemFileStatus.missing);
    }
    return checkContent(path, file);
  }

  Future<FileDigest?> _digest(String path) async {
    try {
      final bytes = await _readFile(path);
      if (bytes.length > maxSystemFileBytes) return null;
      return digestBytes(bytes);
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

/// The systems in the library that will need a system file this device does
/// not have, as the BIOS screen sees it.
///
/// Only systems the player owns games for count: a core that is merely
/// installed with a missing file is not a warning yet. A file that is there
/// with the wrong checksum is not missing either, so it never lights the dot.
/// The presence check is the cheap one (nothing is read); when it finds a gap
/// the files are hashed, exactly as the BIOS screen does, so a dump that is
/// present but not the one the core accepts is not reported as absent.
Future<int> systemsNeedingSystemFiles({
  required Iterable<String> librarySystems,
  required Iterable<CoreManifest> installed,
  required LocalDataDirProvider dirs,
}) async {
  final wanted = librarySystems.toSet();
  if (wanted.isEmpty) return 0;
  final check = BiosCheck(dirs: dirs);
  var count = 0;
  for (final manifest in installed) {
    if (!manifest.systems.any(wanted.contains)) continue;
    final report = await check.check(manifest);
    if (report.missingRequired.isEmpty) continue;
    final deep = await check.checkAllContent(manifest);
    if (deep.missingRequired.isNotEmpty) count++;
  }
  return count;
}
