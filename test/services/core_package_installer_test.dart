// SPDX-License-Identifier: MIT
//
// Tests for lib/services/core_package_installer.dart.
//
// Covers both single-file `.ezcore` / `.zip` packages and directory packages,
// verifying single-pass validation, safe archive extraction, plain player-facing
// messages (never leaking raw paths or SHA-256 hashes), and vault staging.
import 'dart:convert';
import 'dart:io';

import 'package:ezcore/cores/core_registry.dart';
import 'package:ezcore/services/core_discovery.dart';
import 'package:ezcore/services/core_package_installer.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/zip_builder.dart';

/// Minimal but schema-valid core-package manifest. Every top-level key is in
/// `kKnownManifestFields` (so the validator accepts it). [pin] is the sha256
/// placed under the current platform key.
Map<String, dynamic> _manifest(String id, String pin) => <String, dynamic>{
  'id': id,
  'name': 'TestCore',
  'version': '1.0.0',
  'license': 'MIT',
  'license_url': 'https://example.invalid/LICENSE',
  'homepage': 'https://example.invalid',
  'upstream': 'example/TestCore',
  'systems': <String>['test'],
  'extensions': <String>['bin'],
  'delivery': <String, String>{
    'linux': 'bundled',
    'macos': 'bundled',
    'windows': 'bundled',
  },
  'artifacts': <String, String>{PackageInstaller.platformKey: pin},
};

final _sha256Pattern = RegExp(r'[0-9a-fA-F]{64}');
final _rawPathPattern = RegExp(r'(?:^|\s)(?:/[A-Za-z0-9._-]+){2,}|[A-Za-z]:\\');

/// Verifies that player-facing text never leaks filesystem paths or raw hashes.
void _expectPlayerSafeMessages(PackageInstallReport report, Directory base) {
  final messages = <String>[
    report.userMessage,
    ...report.problems,
    ...report.errors,
    ...report.warnings,
  ];
  for (final msg in messages) {
    expect(
      msg.contains(base.path),
      isFalse,
      reason: 'player-facing text must not leak temp path: $msg',
    );
    expect(
      _sha256Pattern.hasMatch(msg),
      isFalse,
      reason: 'player-facing text must not leak a 64-hex hash: $msg',
    );
    expect(
      _rawPathPattern.hasMatch(msg),
      isFalse,
      reason: 'player-facing text must not leak a filesystem path: $msg',
    );
  }
}

/// Computes the real SHA-256 hex digest of [bytes].
Future<String> _shaOfBytes(Directory base, List<int> bytes) async {
  final tmp = File(
    '${base.path}/hash_${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  await tmp.writeAsBytes(bytes);
  try {
    return (await const DartHashVerifier().sha256File(tmp.path)).toLowerCase();
  } finally {
    if (await tmp.exists()) await tmp.delete();
  }
}

/// Writes a package directory `<base>/<id>` with [manifestJson], an optional
/// library file (named [libraryName]), and an optional `.info` file.
Future<Directory> _writePackage(
  Directory base,
  String id,
  Map<String, dynamic> manifestJson, {
  String? libraryName,
  List<int>? libraryBytes,
  String? infoText,
  String? licenseText,
}) async {
  final dir = Directory('${base.path}/$id');
  await dir.create(recursive: true);
  await File(
    '${dir.path}/manifest.json',
  ).writeAsString(jsonEncode(manifestJson));
  if (libraryName != null) {
    await File(
      '${dir.path}/$libraryName',
    ).writeAsBytes(libraryBytes ?? List<int>.filled(32, 7));
  }
  if (infoText != null) {
    await Directory('${dir.path}/info').create(recursive: true);
    await File('${dir.path}/info/$id.info').writeAsString(infoText);
  }
  if (licenseText != null) {
    await File('${dir.path}/LICENSE').writeAsString(licenseText);
  }
  return dir;
}

/// Writes a `.ezcore` or `.zip` file containing [entries].
Future<File> _writeArchive(
  Directory base,
  String filename,
  Map<String, List<int>> entries, {
  bool deflate = true,
  int? crc,
  int? size,
  int? method,
  int flags = 0,
  int versionMadeBy = 20,
  int externalAttr = 0,
}) async {
  final file = File('${base.path}/$filename');
  await file.writeAsBytes(
    zipOf(
      entries,
      deflate: deflate,
      crc: crc,
      size: size,
      method: method,
      flags: flags,
      versionMadeBy: versionMadeBy,
      externalAttr: externalAttr,
    ),
  );
  return file;
}

/// Overwrites the current-platform artifact pin in the package's manifest with
/// the real sha256 of `<package>/<id>.<suffix>`, so a good-install round-trip
/// can use the real hash rather than a placeholder.
Future<String> _setRealPin(Directory pkg, String id, String suffix) async {
  final libPath = '${pkg.path}/$id.$suffix';
  final realPin = await const DartHashVerifier().sha256File(libPath);
  final manifestPath = '${pkg.path}/manifest.json';
  final manifest =
      jsonDecode(await File(manifestPath).readAsString())
          as Map<String, dynamic>;
  manifest['artifacts'] = <String, String>{
    PackageInstaller.platformKey: realPin,
  };
  await File(manifestPath).writeAsString(jsonEncode(manifest));
  return realPin;
}

void main() {
  late Directory base;
  late String suffix;
  late String platformKey;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('ezcore_installer');
    suffix = PackageInstaller.libraryExtension;
    platformKey = PackageInstaller.platformKey;
  });
  tearDown(() async {
    if (await base.exists()) await base.delete(recursive: true);
  });

  group('single-file .ezcore and .zip packages', () {
    test('installs a valid .ezcore package with manifest, library, licence '
        'and checksums, and discovers it cleanly', () async {
      final libBytes = List<int>.filled(128, 0x42);
      final licenseBytes = utf8.encode('MIT License\nCopyright Test\n');
      final libPin = await _shaOfBytes(base, libBytes);
      final licensePin = await _shaOfBytes(base, licenseBytes);
      final manifestBytes = utf8.encode(
        jsonEncode(_manifest('testcore', libPin)),
      );
      final checksumsBytes = utf8.encode(
        '$libPin  testcore_libretro.$suffix\n'
        '$licensePin  LICENSE\n',
      );
      // Arbitrary archive filename: players should never have to rename files.
      final archive = await _writeArchive(base, 'my-download-v1.ezcore', {
        'manifest.json': manifestBytes,
        'testcore_libretro.$suffix': libBytes,
        'LICENSE': licenseBytes,
        'checksums.txt': checksumsBytes,
      });

      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isTrue, reason: report.userMessage);
      expect(report.coreId, 'testcore');
      expect(report.coreName, 'TestCore');
      expect(report.errors, isEmpty);
      expect(report.problems, isEmpty);
      expect(report.refusedCode, isNull);
      expect(
        report.warnings,
        contains(predicate((String w) => w.contains('Unverified'))),
      );
      _expectPlayerSafeMessages(report, base);

      final stagedPath = '${vault.path}/cores/testcore/testcore.$suffix';
      expect(report.stagedPath, stagedPath);
      expect(File(stagedPath).readAsBytesSync(), libBytes);
      expect(File('$stagedPath.ezpin').existsSync(), isTrue);
      expect(
        File('${vault.path}/cores/testcore/manifest.json').existsSync(),
        isTrue,
      );
      expect(File('${vault.path}/cores/testcore/LICENSE').existsSync(), isTrue);

      // Discovery registers the installed core on next boot.
      final registry = CoreRegistry();
      final discovery = CoreDiscovery(Directory('${vault.path}/cores'));
      await discovery.discover(registry);
      expect(registry.isInstalled('testcore'), isTrue);
      expect(registry.isUserPackage('testcore'), isTrue);
      expect(discovery.errors, isEmpty);
    });

    test('installs a .zip package wrapped in one top-level directory', () async {
      final libBytes = List<int>.filled(64, 0x33);
      final libPin = await _shaOfBytes(base, libBytes);
      final archive = await _writeArchive(base, 'wrapped-package.zip', {
        'testcore/manifest.json': utf8.encode(
          jsonEncode(_manifest('testcore', libPin)),
        ),
        'testcore/testcore.$suffix': libBytes,
        'testcore/NOTICE.txt': utf8.encode('Third-party notice'),
      });

      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isTrue, reason: report.userMessage);
      expect(report.coreId, 'testcore');
      expect(
        File('${vault.path}/cores/testcore/testcore.$suffix').existsSync(),
        isTrue,
      );
    });

    test('corrupt archive is refused with a plain message', () async {
      final corrupt = File('${base.path}/broken.ezcore')
        ..writeAsBytesSync(utf8.encode('not a zip file at all'));
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        corrupt,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'corrupt_archive');
      expect(report.userMessage.toLowerCase(), contains('damaged'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('CRC mismatch inside zip is refused as corrupt archive', () async {
      final libBytes = List<int>.filled(64, 0x11);
      final libPin = await _shaOfBytes(base, libBytes);
      final archive = await _writeArchive(
        base,
        'badcrc.ezcore',
        {
          'manifest.json': utf8.encode(
            jsonEncode(_manifest('testcore', libPin)),
          ),
          'testcore.$suffix': libBytes,
          'LICENSE': utf8.encode('MIT'),
        },
        crc: 0xDEADBEEF,
      );
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'corrupt_archive');
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    for (final evilPath in const [
      '../escape.so',
      'sub/../../escape.so',
      '/etc/passwd',
      r'C:\Windows\evil.dll',
    ]) {
      test('zip-slip entry "$evilPath" is refused safely', () async {
        final archive = await _writeArchive(base, 'slip.ezcore', {
          evilPath: utf8.encode('nope'),
        });
        final vault = Directory('${base.path}/vault');
        final report = await PackageInstaller().installFile(
          archive,
          userConsented: true,
          vaultOverride: vault,
        );

        expect(report.ok, isFalse);
        expect(report.refusedCode, 'unsafe_archive');
        expect(report.userMessage.toLowerCase(), contains('unsafe'));
        expect(vault.existsSync(), isFalse);
        _expectPlayerSafeMessages(report, base);
      });
    }

    test('symlink entry inside zip is refused safely', () async {
      // Unix creator (3 << 8) + S_IFLNK mode (0xA1FF << 16).
      final archive = await _writeArchive(
        base,
        'symlink.ezcore',
        {'manifest.json': utf8.encode('/etc/passwd')},
        versionMadeBy: (3 << 8) | 20,
        externalAttr: 0xA1FF << 16,
      );
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'unsafe_archive');
      expect(report.userMessage.toLowerCase(), contains('unsafe'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('password-protected zip is refused cleanly', () async {
      final archive = await _writeArchive(
        base,
        'locked.ezcore',
        {'manifest.json': utf8.encode('{}')},
        flags: 1,
      );
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'encrypted_archive');
      expect(report.userMessage.toLowerCase(), contains('password'));
      _expectPlayerSafeMessages(report, base);
    });

    test('oversized zip entry is refused cleanly', () async {
      final archive = await _writeArchive(base, 'huge.ezcore', {
        'manifest.json': utf8.encode('{}'),
        'big.bin': List<int>.filled(4096, 0x55),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
        maxPackageBytes: 1024,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'too_large');
      expect(report.userMessage.toLowerCase(), contains('too large'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('hash mismatch says "failed verification" with no hash or path',
        () async {
      final libBytes = List<int>.filled(64, 0x42);
      final archive = await _writeArchive(base, 'tampered.ezcore', {
        'manifest.json': utf8.encode(
          jsonEncode(_manifest('testcore', '0' * 64)),
        ),
        'testcore_libretro.$suffix': libBytes,
        'LICENSE': utf8.encode('MIT'),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'pin_mismatch');
      expect(report.userMessage.toLowerCase(), contains('failed verification'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('checksums.txt mismatch says "failed verification"', () async {
      final libBytes = List<int>.filled(64, 0x42);
      final libPin = await _shaOfBytes(base, libBytes);
      final archive = await _writeArchive(base, 'badsum.ezcore', {
        'manifest.json': utf8.encode(jsonEncode(_manifest('testcore', libPin))),
        'testcore_libretro.$suffix': libBytes,
        'LICENSE': utf8.encode('MIT'),
        'checksums.txt': utf8.encode('${'f' * 64}  LICENSE\n'),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'pin_mismatch');
      expect(report.userMessage.toLowerCase(), contains('failed verification'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('missing licence file and manifest license is refused', () async {
      final libBytes = List<int>.filled(64, 0x42);
      final libPin = await _shaOfBytes(base, libBytes);
      final m = _manifest('testcore', libPin)..remove('license');
      final archive = await _writeArchive(base, 'nolicence.ezcore', {
        'manifest.json': utf8.encode(jsonEncode(m)),
        'testcore_libretro.$suffix': libBytes,
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'missing_licence');
      expect(report.userMessage.toLowerCase(), contains('licence'));
      _expectPlayerSafeMessages(report, base);
    });

    test('wrong platform reports unsupported device cleanly', () async {
      final libBytes = List<int>.filled(64, 0x42);
      final m = _manifest('testcore', '0' * 64);
      final foreignKey = platformKey == 'macos-arm64'
          ? 'linux-x64'
          : 'macos-arm64';
      m['artifacts'] = <String, String>{foreignKey: 'a' * 64};
      final archive = await _writeArchive(base, 'wrongplat.ezcore', {
        'manifest.json': utf8.encode(jsonEncode(m)),
        'testcore_libretro.$suffix': libBytes,
        'LICENSE': utf8.encode('MIT'),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'no_artifact_pin');
      expect(report.userMessage.toLowerCase(), contains('this device'));
      _expectPlayerSafeMessages(report, base);
    });

    test('blocked core inside .ezcore is refused before staging', () async {
      final m = _manifest('citra_hold', 'a' * 64)
        ..['blocked_reason'] = 'legal hold';
      final archive = await _writeArchive(base, 'held.ezcore', {
        'manifest.json': utf8.encode(jsonEncode(m)),
        'LICENSE': utf8.encode('GPL-2.0'),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'core_blocked');
      expect(report.userMessage.toLowerCase(), contains('on hold'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('multiple problems are all reported in one pass', () async {
      final foreignKey = platformKey == 'macos-arm64'
          ? 'linux-x64'
          : 'macos-arm64';
      // Simultaneously broken in 4 ways:
      // 1. invalid manifest field ("evil_field")
      // 2. missing licence (no license field and no LICENSE file)
      // 3. wrong platform (no pin for this device)
      // 4. missing core library file
      final bad = _manifest('testcore', 'a' * 64)
        ..remove('license')
        ..['evil_field'] = true
        ..['artifacts'] = <String, String>{foreignKey: 'a' * 64};
      final archive = await _writeArchive(base, 'broken-all.ezcore', {
        'manifest.json': utf8.encode(jsonEncode(bad)),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.problems.length, greaterThanOrEqualTo(4));
      final msg = report.userMessage.toLowerCase();
      expect(msg, contains('manifest.json'));
      expect(msg, contains('licence'));
      expect(msg, contains('not built for this device'));
      expect(msg, contains('core library'));
      expect(vault.existsSync(), isFalse);
      _expectPlayerSafeMessages(report, base);
    });

    test('missing manifest in .ezcore also reports missing licence and library '
        'in one pass', () async {
      final archive = await _writeArchive(base, 'emptyish.ezcore', {
        'README.txt': utf8.encode('hello'),
      });
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().installFile(
        archive,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'missing_manifest');
      final msg = report.userMessage.toLowerCase();
      expect(msg, contains('manifest.json'));
      expect(msg, contains('licence'));
      expect(msg, contains('core library'));
      _expectPlayerSafeMessages(report, base);
    });
  });

  group('directory packages', () {
    test('good install round-trip: verifies pin, stages library, emits '
        'Unverified warning', () async {
      final libBytes = List<int>.filled(64, 0x42);
      final pkg = await _writePackage(
        base,
        'testcore',
        _manifest('testcore', '0' * 64),
        libraryName: 'testcore.$suffix',
        libraryBytes: libBytes,
        infoText:
            'corename = "TestCore"\nsystemname = "Test"\n'
            'systemid = "test"\nsupported_extensions = "bin|rom"',
      );
      await _setRealPin(pkg, 'testcore', suffix);

      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().install(
        pkg,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isTrue);
      expect(report.coreId, 'testcore');
      expect(report.errors, isEmpty);
      expect(report.refusedCode, isNull);
      expect(
        report.warnings,
        contains(predicate((String w) => w.contains('Unverified'))),
      );
      _expectPlayerSafeMessages(report, base);

      final stagedPath = '${vault.path}/cores/testcore/testcore.$suffix';
      expect(report.stagedPath, stagedPath);
      expect(File(stagedPath).existsSync(), isTrue);
      expect(await File(stagedPath).readAsBytes(), libBytes);
      expect(File('$stagedPath.ezpin').existsSync(), isTrue);
      expect(
        File('${vault.path}/cores/testcore/manifest.json').existsSync(),
        isTrue,
      );
    });

    test('pin mismatch: refused as failed verification, nothing staged',
        () async {
      final libBytes = List<int>.filled(64, 0x42);
      final pkg = await _writePackage(
        base,
        'testcore',
        _manifest('testcore', '0' * 64),
        libraryName: 'testcore.$suffix',
        libraryBytes: libBytes,
      );
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().install(
        pkg,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'pin_mismatch');
      expect(report.errors, isNotEmpty);
      expect(report.userMessage.toLowerCase(), contains('failed verification'));
      expect(
        File('${vault.path}/cores/testcore/testcore.$suffix').existsSync(),
        isFalse,
      );
      _expectPlayerSafeMessages(report, base);
    });

    test(
      'no consent: valid pin refused at the consent gate, nothing staged',
      () async {
        final libBytes = List<int>.filled(64, 0x42);
        final pkg = await _writePackage(
          base,
          'testcore',
          _manifest('testcore', '0' * 64),
          libraryName: 'testcore.$suffix',
          libraryBytes: libBytes,
        );
        await _setRealPin(pkg, 'testcore', suffix);

        final vault = Directory('${base.path}/vault');
        final report = await PackageInstaller().install(
          pkg,
          userConsented: false,
          vaultOverride: vault,
        );

        expect(report.ok, isFalse);
        expect(report.refusedCode, 'consent_required');
        expect(report.errors.first.toLowerCase(), contains('consent'));
        expect(
          File('${vault.path}/cores/testcore/testcore.$suffix').existsSync(),
          isFalse,
        );
        _expectPlayerSafeMessages(report, base);
      },
    );

    test('invalid manifest: every validator error surfaced, nothing staged',
        () async {
      final bad = _manifest('testcore', '0' * 64);
      bad['evil_field'] = true;
      (bad['delivery'] as Map<String, String>)['ios'] = 'streaming';
      (bad['artifacts'] as Map<String, String>)[platformKey] = 'A' * 64;
      final pkg = await _writePackage(base, 'testcore', bad);
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().install(
        pkg,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'validation_failed');
      expect(report.errors, contains('unknown top-level field "evil_field"'));
      expect(
        report.errors,
        contains(predicate((String e) => e.contains('delivery for "ios"'))),
      );
      expect(
        report.errors,
        contains(predicate((String e) => e.contains('artifact pin for'))),
      );
      expect(report.errors.length, greaterThanOrEqualTo(3));
      expect(
        File('${vault.path}/cores/testcore/testcore.$suffix').existsSync(),
        isFalse,
      );
      _expectPlayerSafeMessages(report, base);
    });

    test('missing manifest.json: refused as missing_manifest', () async {
      final pkg = Directory('${base.path}/nomanifest');
      await pkg.create();
      final vault = Directory('${base.path}/vault');
      final report = await PackageInstaller().install(
        pkg,
        userConsented: true,
        vaultOverride: vault,
      );

      expect(report.ok, isFalse);
      expect(report.refusedCode, 'missing_manifest');
      expect(report.errors.first, contains('manifest.json'));
      _expectPlayerSafeMessages(report, base);
    });

    test(
      'missing platform library: refused as no_library, nothing staged',
      () async {
        final pkg = await _writePackage(
          base,
          'testcore',
          _manifest('testcore', '0' * 64),
        );
        final vault = Directory('${base.path}/vault');
        final report = await PackageInstaller().install(
          pkg,
          userConsented: true,
          vaultOverride: vault,
        );

        expect(report.ok, isFalse);
        expect(report.refusedCode, 'no_library');
        expect(report.userMessage.toLowerCase(), contains('core library'));
        _expectPlayerSafeMessages(report, base);
      },
    );

    test(
      'no artifact pin for current platform: refused as no_artifact_pin',
      () async {
        final libBytes = List<int>.filled(64, 0x42);
        final m = _manifest('testcore', '0' * 64);
        final foreignKey = platformKey == 'macos-arm64'
            ? 'linux-x64'
            : 'macos-arm64';
        (m['artifacts'] as Map<String, String>).clear();
        (m['artifacts'] as Map<String, String>)[foreignKey] = 'a' * 64;
        final pkg = await _writePackage(
          base,
          'testcore',
          m,
          libraryName: 'testcore.$suffix',
          libraryBytes: libBytes,
        );
        final vault = Directory('${base.path}/vault');
        final report = await PackageInstaller().install(
          pkg,
          userConsented: true,
          vaultOverride: vault,
        );

        expect(report.ok, isFalse);
        expect(report.refusedCode, 'no_artifact_pin');
        expect(report.userMessage.toLowerCase(), contains('this device'));
        _expectPlayerSafeMessages(report, base);
      },
    );

    test('vaultOverride is used as the vault root', () async {
      final libBytes = List<int>.filled(64, 0x99);
      final pkg = await _writePackage(
        base,
        'testcore',
        _manifest('testcore', '0' * 64),
        libraryName: 'testcore.$suffix',
        libraryBytes: libBytes,
      );
      await _setRealPin(pkg, 'testcore', suffix);

      final customVault = Directory('${base.path}/custom_vault');
      final report = await PackageInstaller().install(
        pkg,
        userConsented: true,
        vaultOverride: customVault,
      );

      expect(report.ok, isTrue);
      expect(
        report.stagedPath,
        '${customVault.path}/cores/testcore/testcore.$suffix',
      );
      expect(File(report.stagedPath!).existsSync(), isTrue);
    });

    test('installer never touches the network (code-review invariant)', () {
      final src = File(
        'lib/services/core_package_installer.dart',
      ).readAsStringSync();
      final imports = src
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trimLeft())
          .where((l) => l.startsWith('import '))
          .toList();
      expect(
        imports.any((l) => l.startsWith("import 'package:")),
        isFalse,
        reason: 'no package: imports (no http/html/etc.)',
      );
      expect(
        imports.any((l) => l.contains('dart:html')),
        isFalse,
        reason: 'no dart:html import',
      );
      final codeOnly = src
          .split(RegExp(r'\r?\n'))
          .map((l) {
            final idx = l.indexOf('//');
            return idx == -1 ? l : l.substring(0, idx);
          })
          .join('\n');
      expect(codeOnly.contains('HttpClient'), isFalse, reason: 'no HttpClient');
      expect(codeOnly.contains('WebSocket'), isFalse, reason: 'no WebSocket');
      expect(imports.any((l) => l == "import 'dart:io';"), isTrue);
    });

    test(
      'a legal-hold manifest (blocked_reason) is refused before anything stages',
      () async {
        final pin = List.filled(64, 'a').join();
        final m = _manifest('citra_hold', pin)
          ..['blocked_reason'] =
              'Nintendo 3DS core — legal hold, never built or shipped';
        final pkg = await _writePackage(base, 'citra_hold', m);
        final vault = await Directory.systemTemp.createTemp(
          'ezcore_vault_blocked',
        );
        try {
          final report = await PackageInstaller().install(
            pkg,
            userConsented: true,
            vaultOverride: vault,
          );
          expect(report.ok, isFalse);
          expect(report.refusedCode, 'core_blocked');
          expect(report.userMessage.toLowerCase(), contains('on hold'));
          expect(
            vault
                .listSync(recursive: true)
                .whereType<Directory>()
                .where((d) => d.path.contains('cores'))
                .isEmpty,
            isTrue,
          );
          _expectPlayerSafeMessages(report, base);
        } finally {
          await vault.delete(recursive: true);
        }
      },
    );

    test('a license-gated core installs with a responsibility warning',
        () async {
      final m = _manifest('gated_core', List.filled(64, 'b').join())
        ..['gated_reason'] =
            'upstream license terms — recipe only, never distributed';
      final pkg = await _writePackage(
        base,
        'gated_core',
        m,
        libraryName: 'gated_core.$suffix',
      );
      await _setRealPin(pkg, 'gated_core', suffix);
      final vault = await Directory.systemTemp.createTemp('ezcore_vault_gated');
      try {
        final report = await PackageInstaller().install(
          pkg,
          userConsented: true,
          vaultOverride: vault,
        );
        expect(report.ok, isTrue);
        expect(
          report.warnings.any(
            (w) => w.contains('responsible for holding the rights'),
          ),
          isTrue,
        );
      } finally {
        await vault.delete(recursive: true);
      }
    });
  });
}
