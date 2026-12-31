// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The Cores screen (layout option A): cores named by the systems they play,
// an honest status, a trust label, and every action in the detail view.
import 'dart:convert';
import 'dart:io';

import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/core_manager_screen.dart';
import 'package:ezcore/services/core_downloader.dart';
import 'package:ezcore/services/core_package_installer.dart';
import 'package:ezcore/services/core_path_resolver.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/zip_builder.dart';

CoreManifest core(
  String id,
  List<String> systems, {
  Map<String, String>? delivery,
  bool bios = false,
}) => CoreManifest(
  id: id,
  name: id[0].toUpperCase() + id.substring(1),
  version: '1.0',
  license: 'GPL-2.0-or-later',
  systems: systems,
  extensions: const ['bin'],
  cheatFamilies: const [],
  cheatsSupported: false,
  delivery: delivery ?? {Platform.operatingSystem: 'bundled'},
  artifacts: const {'x': 'pin'},
  biosRequired: bios,
  biosFiles: bios ? const ['scph1001.bin'] : const [],
);

void main() {
  AppState mk() {
    final s = AppState.ephemeral();
    final cores = [
      core('advancebit', ['gba', 'gb']),
      core('geometry1', ['psx'], bios: true),
      core(
        'dreamarc',
        ['dc'],
        delivery: {Platform.operatingSystem: 'download'},
      ),
      core('nesbyte', ['nes'], delivery: {Platform.operatingSystem: 'absent'}),
    ];
    s.registry.loadCatalog({
      for (final c in cores) c.id: jsonEncode(c.toJson()),
    });
    // The download core publishes an asset here, so the manager offers it.
    s.coreRelease = CoreRelease.fromJson({
      'repo': '0xJ1nn/ezcore',
      'tag': 'v0.2.0',
      'assets': {
        CorePathResolver.currentPlatformKey(): {
          'dreamarc': 'dreamarc_libretro-test.core',
        },
      },
    });
    s.registry.install(cores[0], expectedSha256: 'pin');
    s.registry.install(cores[1], expectedSha256: 'pin');
    s.registry.addUserPackage(core('bluemsx', ['msx']));
    s.games = const [
      GameEntry(
        id: 'g',
        title: 'T',
        system: 'gb',
        filePath: '/t.gb',
        extension: 'gb',
        coreId: 'advancebit',
      ),
    ];
    return s;
  }

  Future<AppState> pump(
    WidgetTester t,
    Size size, {
    ValueChanged<String>? onBrowse,
    bool? isIOS,
    Future<String?> Function()? pickPackageFile,
    Directory? vaultOverride,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    final s = mk();
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: CoreManagerScreen(
            state: s,
            onBrowseCore: onBrowse,
            isIOS: isIOS,
            pickPackageFile: pickPackageFile,
            packageVaultOverride: vaultOverride,
          ),
        ),
      ),
    );
    await t.pump();
    return s;
  }

  for (final size in const [Size(1280, 800), Size(390, 844), Size(844, 390)]) {
    testWidgets('card grid: no overflow at $size', (t) async {
      await pump(t, size);
      expect(t.takeException(), isNull);
      await t.tap(find.text('Available'));
      await t.pump();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('the Installed and Available tabs swap the card grid', (t) async {
    await pump(t, const Size(1280, 800));
    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('Installed'), findsOneWidget);
    expect(find.text('Available'), findsOneWidget);
    expect(find.text('Game Boy Advance, Game Boy'), findsWidgets);
    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text('Game Boy Advance, Game Boy'), findsNothing);
    expect(find.text('Dreamcast'), findsWidgets);
  });

  testWidgets('cards carry the system code, never a file name', (t) async {
    await pump(t, const Size(1280, 800));
    expect(find.text('GBA'), findsWidgets);
    expect(find.textContaining('.webp'), findsNothing);
  });

  testWidgets('cores are named by system, with status and trust', (t) async {
    await pump(t, const Size(1280, 800));
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Game Boy Advance, Game Boy'), findsWidgets);
    expect(find.text('Ready · needs BIOS files'), findsOneWidget);
    // The detail panel opens on the first card and shows its Verified pill.
    expect(find.text('Verified'), findsOneWidget);
    // Trust is a detail-panel property, not card decoration.
    expect(find.text('Unverified'), findsNothing);
    await t.tap(find.text('msx').last);
    await t.pump();
    expect(find.text('Unverified'), findsOneWidget, reason: 'user package');

    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text('Not installed · ready to install'), findsWidgets);
    expect(find.text('Not available on this device'), findsWidgets);
    expect(find.text('Install core from file'), findsOneWidget);
  });

  test('titles drop repeats and cap long lists', () {
    expect(
      coreTitle(core('cardcon', ['pce', 'tg16'])),
      'PC Engine / TurboGrafx-16',
    );
    expect(
      coreTitle(core('many', ['genesis', 'sms', 'gg', 'sg1000', 'scd'])),
      endsWith(' +2'),
    );
    expect(coreTitle(core('one', ['nds'])), 'Nintendo DS');
    expect(
      coreTitle(core('gb', ['gba', 'gb'])),
      'Game Boy Advance, Game Boy',
      reason: 'containing a name is not being that system',
    );
    expect(
      coreTitle(core('nes', ['nes', 'fds'])),
      'Nintendo Entertainment System',
      reason: 'the Disk System is an NES add-on, not a second system',
    );
  });

  testWidgets('wide screens show the detail beside the list', (t) async {
    String? browsed;
    await pump(t, const Size(1280, 800), onBrowse: (id) => browsed = id);
    await t.tap(find.text('PlayStation').first);
    await t.pump();
    expect(find.textContaining('scph1001.bin'), findsOneWidget);
    await t.tap(find.text('Show games'));
    await t.pump();
    expect(browsed, 'geometry1');
  });

  testWidgets('phone portrait turns the grid into a list of rows', (t) async {
    await pump(t, const Size(390, 844));
    expect(find.byType(GridView), findsNothing);
    expect(find.byType(ListView), findsOneWidget);
    // The 56 px rows carry the tile without its code.
    expect(find.text('GBA'), findsNothing);
    expect(find.text('Game Boy Advance, Game Boy'), findsOneWidget);
    expect(find.text('Ready'), findsWidgets);
    // Installed / Available pills stay under the title on phones.
    expect(find.text('Installed'), findsOneWidget);
    expect(find.text('Available'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('phones open the detail as a bottom sheet', (t) async {
    await pump(t, const Size(390, 844));
    expect(find.text('Show games'), findsNothing);
    await t.tap(find.text('Game Boy Advance, Game Boy'));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Show games'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('phone rows swap with the Installed / Available tabs', (t) async {
    await pump(t, const Size(390, 844));
    expect(find.text('Ready'), findsWidgets);
    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text('Game Boy Advance, Game Boy'), findsNothing);
    expect(find.text('Dreamcast'), findsOneWidget);
    expect(find.text('Not installed · ready to install'), findsWidgets);
  });

  testWidgets('removing asks first and keeps games', (t) async {
    final s = await pump(t, const Size(1280, 800));
    await t.tap(find.text('Remove'));
    await t.pumpAndSettle();
    expect(find.textContaining('Your games and saves stay'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Remove'));
    await t.pumpAndSettle();
    expect(s.registry.isInstalled('advancebit'), isFalse);
    expect(s.games, hasLength(1));
  });

  testWidgets('iOS says in one sentence that cores cannot be downloaded',
      (t) async {
    const sentence = 'Every core here is included with the app; Apple does '
        'not allow downloading cores.';
    await pump(t, const Size(390, 844), isIOS: true);
    expect(find.text(sentence), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text(sentence), findsOneWidget,
        reason: 'the sentence belongs to the screen, not to one tab');
    expect(t.takeException(), isNull);
  });

  testWidgets('other platforms do not show the iOS sentence', (t) async {
    await pump(t, const Size(390, 844), isIOS: false);
    expect(find.textContaining('Apple does not allow'), findsNothing);
  });

  Future<void> settleAsync(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    await t.pumpAndSettle();
  }

  testWidgets(
      'installing an invalid .ezcore package shows one plain message with no '
      'paths or hashes', (t) async {
    late Directory tmp;
    late File pkgFile;
    await t.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('ezcore_ui_bad_pkg');
      final ext = PackageInstaller.libraryExtension;
      pkgFile = File('${tmp.path}/tampered.ezcore')
        ..writeAsBytesSync(
          zipOf({
            'manifest.json': utf8.encode(
              jsonEncode({
                'id': 'samplecore',
                'name': 'SampleCore',
                'version': '1.0.0',
                'license': 'MIT',
                'systems': ['nes'],
                'extensions': ['nes'],
                'delivery': {Platform.operatingSystem: 'bundled'},
                'artifacts': {PackageInstaller.platformKey: '0' * 64},
              }),
            ),
            'samplecore_libretro.$ext': List<int>.filled(64, 0x42),
            'LICENSE': utf8.encode('MIT'),
          }),
        );
    });
    addTearDown(() => tmp.deleteSync(recursive: true));
    final vault = Directory('${tmp.path}/vault');

    await pump(
      t,
      const Size(1280, 800),
      pickPackageFile: () async => pkgFile.path,
      vaultOverride: vault,
    );
    await t.tap(find.text('Available'));
    await t.pump();
    await t.tap(find.text('Install core from file'));
    await settleAsync(
      t,
      () => find.text('Could not install core').evaluate().isNotEmpty,
    );

    expect(find.text('Could not install core'), findsOneWidget);
    expect(find.textContaining('failed verification'), findsOneWidget);
    expect(find.textContaining(tmp.path), findsNothing);
    expect(find.textContaining('0' * 64), findsNothing);
  });

  testWidgets('installing a valid .ezcore package asks consent and stages it',
      (t) async {
    late Directory tmp;
    late File pkgFile;
    final ext = PackageInstaller.libraryExtension;
    await t.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('ezcore_ui_good_pkg');
      final libBytes = List<int>.filled(64, 0x55);
      final libTmp = File('${tmp.path}/lib.tmp')..writeAsBytesSync(libBytes);
      final pin = (await const DartHashVerifier().sha256File(libTmp.path))
          .toLowerCase();
      pkgFile = File('${tmp.path}/samplecore.ezcore')
        ..writeAsBytesSync(
          zipOf({
            'manifest.json': utf8.encode(
              jsonEncode({
                'id': 'samplecore',
                'name': 'SampleCore',
                'version': '1.0.0',
                'license': 'MIT',
                'systems': ['nes'],
                'extensions': ['nes'],
                'delivery': {Platform.operatingSystem: 'bundled'},
                'artifacts': {PackageInstaller.platformKey: pin},
              }),
            ),
            'samplecore_libretro.$ext': libBytes,
            'LICENSE': utf8.encode('MIT'),
          }),
        );
    });
    addTearDown(() => tmp.deleteSync(recursive: true));
    final vault = Directory('${tmp.path}/vault');

    await pump(
      t,
      const Size(1280, 800),
      pickPackageFile: () async => pkgFile.path,
      vaultOverride: vault,
    );
    await t.tap(find.text('Available'));
    await t.pump();
    await t.tap(find.text('Install core from file'));
    await settleAsync(
      t,
      () => find.text('Install SampleCore?').evaluate().isNotEmpty,
    );

    expect(find.text('Install SampleCore?'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Install'));
    final staged = File('${vault.path}/cores/samplecore/samplecore.$ext');
    await settleAsync(t, () => staged.existsSync());

    expect(staged.existsSync(), isTrue);
  });
}
