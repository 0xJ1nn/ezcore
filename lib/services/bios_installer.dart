// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import '../models/core_manifest.dart';
import 'bios_check.dart';
import 'checksums.dart';
import 'local_data_dir.dart';

/// What adding one chosen file did.
enum BiosInstallOutcome {
  /// Checked and copied into the system folder under the declared name.
  installed,

  /// The checksum does not match what the core's documentation publishes;
  /// nothing was written (the player may confirm and retry).
  wrongChecksum,

  /// Nothing to copy it to, or the copy failed.
  failed,
}

class BiosInstallResult {
  const BiosInstallResult({
    required this.outcome,
    this.target = '',
    this.actualMd5 = '',
    this.expectedMd5 = '',
    this.message = '',
  });

  final BiosInstallOutcome outcome;

  /// Absolute destination path when [BiosInstallOutcome.installed].
  final String target;

  final String actualMd5;
  final String expectedMd5;

  /// Plain sentence for the player; empty when installed.
  final String message;

  bool get installed => outcome == BiosInstallOutcome.installed;
}

typedef FileCopier = Future<void> Function(String from, String to);

Future<void> _defaultCopy(String from, String to) async {
  final target = File(to);
  await target.parent.create(recursive: true);
  await File(from).copy(to);
}

/// Takes a file the player chose, checks it against a core's declaration and
/// puts it in the system folder under the name the core looks for.
///
/// The check happens before anything is written: a file whose checksum does
/// not match is refused unless the caller passes [confirm], which the BIOS
/// screen only sets after the player agrees. The folder is the same on every
/// platform (the app's own data folder); on iOS and Android the file itself
/// comes from the system file picker, so no path outside the sandbox is ever
/// assumed.
class BiosInstaller {
  BiosInstaller({
    LocalDataDirProvider? dirs,
    this.readFile,
    FileCopier? copy,
  }) : _dirs = dirs ?? PlatformLocalDataDirProvider(),
       _copy = copy ?? _defaultCopy;

  final LocalDataDirProvider _dirs;

  /// Null means "read from disk"; tests inject the picked file's bytes.
  final FileReader? readFile;
  final FileCopier _copy;

  /// Installs [sourcePath] as [file] (a manifest entry).
  ///
  /// [confirm] allows a checksum mismatch; it never allows a file to be written
  /// under a path the manifest does not declare.
  Future<BiosInstallResult> install(
    String sourcePath,
    SystemFile file, {
    bool confirm = false,
  }) async {
    final systemDir = BiosCheck.systemDirOf(_dirs);
    // The source is one file, wherever it came from: nothing inside the
    // system folder is consulted, only its bytes.
    final check = BiosCheck(
      dirs: _dirs,
      readFile: readFile,
      listDir: (_) => const [],
    );
    final report = await check.checkFile(sourcePath, file);
    if (report.status == SystemFileStatus.wrongChecksum && !confirm) {
      return BiosInstallResult(
        outcome: BiosInstallOutcome.wrongChecksum,
        actualMd5: report.actualMd5,
        expectedMd5: file.md5,
        message:
            'That file is not the ${file.fileName} this core expects '
            '(${_short(report.actualMd5)} found, '
            '${_short(file.md5)} expected).',
      );
    }
    final target = '$systemDir/${file.path}';
    try {
      await _copy(sourcePath, target);
    } catch (e) {
      return BiosInstallResult(
        outcome: BiosInstallOutcome.failed,
        target: target,
        message: 'Could not copy the file to $systemDir: $e',
      );
    }
    return BiosInstallResult(outcome: BiosInstallOutcome.installed, target: target);
  }

  static String _short(String hex) =>
      hex.isEmpty ? 'no checksum' : hex.substring(0, 8);
}

/// The real name of a file the player picked, for display.
String pickedFileName(String path) => path.split(RegExp(r'[\\/]')).last;

/// Where a chosen file would go, for the confirm dialog and the row.
String biosTargetPath(String systemDir, SystemFile file) =>
    '$systemDir/${file.path}';

/// Plain sentence listing the checksum a core accepts.
String biosExpectedLine(SystemFile file) {
  if (file.md5.isNotEmpty) return 'MD5 ${file.md5}';
  if (file.sha1.isNotEmpty) return 'SHA-1 ${file.sha1}';
  return 'No published checksum';
}

/// Digests the file at [path] the same way the installer does; used by the
/// screen to show what was picked before the copy.
Future<FileDigest> digestPickedFile(String path) => digestFile(path);
