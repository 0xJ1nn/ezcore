// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/services/core_artifact_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ezcore_artifact_layout');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('platformKey returns kebab-case os-arch key', () {
    expect(
      CoreArtifactLayout.platformKey,
      matches(RegExp(r'^[a-z]+-[a-z0-9]+$')),
    );
  });

  test('libraryExtensionFor and librarySuffixFor map every platform', () {
    expect(CoreArtifactLayout.libraryExtensionFor('windows-x64'), 'dll');
    expect(CoreArtifactLayout.librarySuffixFor('windows-x64'), '.dll');
    expect(CoreArtifactLayout.libraryExtensionFor('macos-arm64'), 'dylib');
    expect(CoreArtifactLayout.librarySuffixFor('macos-x64'), '.dylib');
    expect(CoreArtifactLayout.libraryExtensionFor('ios-arm64'), 'dylib');
    expect(CoreArtifactLayout.libraryExtensionFor('linux-x64'), 'so');
    expect(CoreArtifactLayout.librarySuffixFor('android-arm64'), '.so');
  });

  test('vault paths and candidate names follow the shared convention', () {
    expect(
      CoreArtifactLayout.coreDir(tmp, 'nesbyte').path,
      '${tmp.path}/cores/nesbyte',
    );
    expect(
      CoreArtifactLayout.stagedLibrary(
        tmp,
        'nesbyte',
        platformKey: 'linux-x64',
      ).path,
      '${tmp.path}/cores/nesbyte/nesbyte.so',
    );
    expect(
      CoreArtifactLayout.stagedLibrary(
        tmp,
        'nesbyte',
        platformKey: 'windows-x64',
      ).path,
      '${tmp.path}/cores/nesbyte/nesbyte.dll',
    );
    expect(
      CoreArtifactLayout.libraryCandidateNames(
        'nesbyte',
        platformKey: 'macos-arm64',
      ),
      ['nesbyte_libretro.dylib', 'nesbyte.dylib'],
    );
    expect(
      CoreArtifactLayout.frameworkLibrary(
        tmp,
        'nesbyte',
        platformKey: 'ios-arm64',
      ).path,
      '${tmp.path}/nesbyte_libretro.framework/nesbyte_libretro.dylib',
    );
    expect(
      CoreArtifactLayout.isCoreLibraryFileName(
        'nesbyte_libretro.so',
        'nesbyte',
        platformKey: 'linux-x64',
      ),
      isTrue,
    );
    expect(
      CoreArtifactLayout.isCoreLibraryFileName(
        'nesbyte.so',
        'nesbyte',
        platformKey: 'linux-x64',
      ),
      isTrue,
    );
    expect(
      CoreArtifactLayout.isCoreLibraryFileName(
        'other.so',
        'nesbyte',
        platformKey: 'linux-x64',
      ),
      isFalse,
    );
  });

  test('findCoreLibrary follows subdir > flat > framework precedence', () async {
    final fw = File('${tmp.path}/demo_libretro.framework/demo_libretro.so')
      ..createSync(recursive: true)
      ..writeAsStringSync('fw');
    expect(
      CoreArtifactLayout.findCoreLibrary(
        tmp,
        'demo',
        platformKey: 'linux-x64',
      ),
      isNull,
      reason: 'framework lookup is opt-in',
    );
    expect(
      CoreArtifactLayout.findCoreLibrary(
        tmp,
        'demo',
        platformKey: 'linux-x64',
        includeFramework: true,
      )?.path,
      fw.path,
    );

    final flatShort = File('${tmp.path}/demo.so')..writeAsStringSync('short');
    expect(
      CoreArtifactLayout.findCoreLibrary(
        tmp,
        'demo',
        platformKey: 'linux-x64',
      )?.path,
      flatShort.path,
    );

    final flatLibretro = File('${tmp.path}/demo_libretro.so')
      ..writeAsStringSync('flat');
    expect(
      CoreArtifactLayout.findCoreLibrary(
        tmp,
        'demo',
        platformKey: 'linux-x64',
      )?.path,
      flatLibretro.path,
    );

    final subLibretro = File('${tmp.path}/demo/demo_libretro.so')
      ..createSync(recursive: true)
      ..writeAsStringSync('sub');
    expect(
      CoreArtifactLayout.findCoreLibrary(
        tmp,
        'demo',
        platformKey: 'linux-x64',
      )?.path,
      subLibretro.path,
    );
  });

  test('pin sidecar read, match, write and paired delete', () async {
    final artifact = File('${tmp.path}/demo.so')..writeAsStringSync('payload');
    final source = File('${tmp.path}/src.so')..writeAsStringSync('payload-src');
    final stat = artifact.statSync();
    final srcStat = source.statSync();
    final pin = 'a' * 64;

    expect(CoreArtifactLayout.readPinSidecar(artifact.path), isNull);

    CoreArtifactLayout.writePinSidecar(
      artifact.path,
      pin.toUpperCase(),
      stat,
      sourceStat: srcStat,
    );
    final sidecar = CoreArtifactLayout.pinSidecar(artifact.path);
    expect(sidecar.existsSync(), isTrue);

    final record = CoreArtifactLayout.readPinSidecar(artifact.path);
    expect(record, isNotNull);
    expect(record!['pin'], pin);
    expect(record['srcSize'], srcStat.size);
    expect(CoreArtifactLayout.pinSidecarMatches(record, pin, stat), isTrue);
    expect(
      CoreArtifactLayout.pinSidecarMatches(record, 'b' * 64, stat),
      isFalse,
    );

    // Corrupt sidecar returns null rather than throwing.
    sidecar.writeAsStringSync('{not json');
    expect(CoreArtifactLayout.readPinSidecar(artifact.path), isNull);

    await CoreArtifactLayout.deleteArtifactWithSidecar(artifact);
    expect(artifact.existsSync(), isFalse);
    expect(sidecar.existsSync(), isFalse);

    // Sync deletion handles missing files cleanly too.
    CoreArtifactLayout.deleteArtifactWithSidecarSync(artifact);
  });
}
