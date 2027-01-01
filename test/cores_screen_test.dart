// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// The Cores screen: one unified status model for cards and detail, grouped by
// system, hiding held and unbuildable cores, with friendly versions and system
// display names.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ezcore/cores/core_registry.dart';
import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/core_manager_screen.dart';
import 'package:ezcore/services/core_downloader.dart';
import 'package:ezcore/services/core_package_installer.dart';
import 'package:ezcore/services/core_path_resolver.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/zip_builder.dart';

CoreManifest core(
  String id,
  List<String> systems, {
  String? name,
  String version = '1.0',
  Map<String, String>? delivery,
  Map<String, String>? artifacts,
  bool bios = false,
  String blockedReason = '',
}) => CoreManifest(
  id: id,
  name: name ?? (id[0].toUpperCase() + id.substring(1)),
  version: version,
  license: 'GPL-2.0-or-later',
  systems: systems,
  extensions: const ['bin'],
  cheatFamilies: const [],
  cheatsSupported: false,
  delivery: delivery ?? {Platform.operatingSystem: 'bundled'},
  artifacts: artifacts ?? {CorePathResolver.currentPlatformKey(): 'pin'},
  biosRequired: bios,
  biosFiles: bios ? const ['scph1001.bin'] : const [],
  blockedReason: blockedReason,
);

class _FakeDirs implements LocalDataDirProvider {
  _FakeDirs(this.dir);
  final Directory dir;

  @override
  Future<Directory> localDataDir() async => dir;

  @override
  String localDataDirPath() => dir.path;
}

class _ControlledFetcher implements CoreAssetFetcher {
  _ControlledFetcher(this.openFn);
  final Stream<List<int>> Function(Uri url) openFn;

  @override
  Stream<List<int>> open(Uri url) => openFn(url);
}

void main() {
  AppState mk() {
    final s = AppState.ephemeral();
    final key = CorePathResolver.currentPlatformKey();
    final cores = [
      core('advancebit', ['gba', 'gb'], version: '0.11-dev'),
      core('geometry1', ['psx'], bios: true),
      core(
        'dreamarc',
        ['dc'],
        version: '2.2+git.eddf263',
        delivery: {Platform.operatingSystem: 'download'},
      ),
      core('nesbyte', ['nes'], delivery: {Platform.operatingSystem: 'absent'}),
      core(
        'switch_hold',
        ['switch'],
        delivery: {Platform.operatingSystem: 'absent'},
        artifacts: const {},
        blockedReason: 'on hold',
      ),
      core(
        'nobuild',
        ['saturn'],
        delivery: {Platform.operatingSystem: 'bundled'},
        artifacts: {'other-arch': 'deadbeef'},
      ),
      core(
        'pocketbit',
        ['gb', 'gbc'],
        delivery: {Platform.operatingSystem: 'bundled'},
        artifacts: {key: 'pin'},
      ),
    ];
    s.registry.loadCatalog({
      for (final c in cores) c.id: jsonEncode(c.toJson()),
    });
    // The download core publishes an asset here, so the manager offers it.
    s.coreRelease = CoreRelease.fromJson({
      'repo': '0xJ1nn/ezcore',
      'tag': 'v0.2.0',
      'assets': {
        key: {'dreamarc': 'dreamarc_libretro-test.core'},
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
    AppState? state,
    ValueChanged<String>? onBrowse,
    bool? isIOS,
    Future<String?> Function()? pickPackageFile,
    Directory? vaultOverride,
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    final s = state ?? mk();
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
    testWidgets('card layout: no overflow at $size', (t) async {
      await pump(t, size);
      expect(t.takeException(), isNull);
      await t.tap(find.text('Available'));
      await t.pump();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('screen title is Cores and tabs swap installed and available', (
    t,
  ) async {
    await pump(t, const Size(1280, 800));
    expect(find.text('Cores'), findsOneWidget);
    expect(find.text('Systems'), findsNothing);
    expect(find.byType(SliverGrid), findsWidgets);
    expect(find.text('Installed'), findsOneWidget);
    expect(find.text('Available'), findsOneWidget);
    expect(find.text('Game Boy Advance, Game Boy'), findsWidgets);
    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text('Game Boy Advance, Game Boy'), findsNothing);
    expect(find.text('Dreamcast'), findsWidgets);
  });

  testWidgets('cards carry system codes and friendly versions, never build strings or filenames', (
    t,
  ) async {
    await pump(t, const Size(1280, 800));
    expect(find.text('GBA'), findsWidgets);
    expect(find.textContaining('.webp'), findsNothing);
    expect(find.textContaining('0.11-dev'), findsNothing);
    expect(find.text('Advancebit 0.11'), findsWidgets);

    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.textContaining('+git.'), findsNothing);
    expect(find.text('Dreamarc 2.2'), findsWidgets);
  });

  testWidgets('held cores and cores with no build here are hidden from catalog', (
    t,
  ) async {
    await pump(t, const Size(1280, 800));
    // Installed: advancebit, geometry1, bluemsx = 3
    // Available: dreamarc (download), pocketbit (bundled) = 2
    // Hidden: nesbyte (absent), switch_hold (blocked), nobuild (wrong arch)
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);

    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text('Dreamcast'), findsWidgets);
    expect(find.text('Game Boy, Game Boy Color'), findsWidgets);
    expect(find.text('Nintendo Switch'), findsNothing);
    expect(find.text('On hold'), findsNothing);
    expect(find.text('Nintendo Entertainment System'), findsNothing);
    expect(find.text('Saturn'), findsNothing);
  });

  testWidgets('cores are grouped by system with human-readable headings', (
    t,
  ) async {
    final s = AppState.ephemeral();
    final key = CorePathResolver.currentPlatformKey();
    final cores = [
      core('lrps2', ['ps2'], name: 'LRPS2', artifacts: {key: 'pin'}),
      core('dualvu', ['ps2'], name: 'DualVU', artifacts: {key: 'pin'}),
      core('gw', ['lcdhandheld'], name: 'PocketTick', artifacts: {key: 'pin'}),
      core('potator', ['watara'], name: 'SpritePocket', artifacts: {key: 'pin'}),
    ];
    s.registry.loadCatalog({
      for (final c in cores) c.id: jsonEncode(c.toJson()),
    });
    for (final c in cores) {
      s.registry.install(c, expectedSha256: 'pin');
    }

    await pump(t, const Size(1280, 800), state: s);
    // Group headers exist using human-readable system display names, never raw IDs.
    expect(find.byKey(const Key('system-group-ps2')), findsOneWidget);
    expect(find.byKey(const Key('system-group-lcdhandheld')), findsOneWidget);
    expect(find.byKey(const Key('system-group-watara')), findsOneWidget);
    expect(find.text('LCD Handheld'), findsWidgets);
    expect(find.text('Supervision'), findsWidgets);
    expect(find.text('lcdhandheld'), findsNothing);
    expect(find.text('watara'), findsNothing);
    // Both PS2 cores are present under the one PlayStation 2 group.
    expect(find.text('LRPS2 1.0'), findsWidgets);
    expect(find.text('DualVU 1.0'), findsWidgets);
  });

  testWidgets('unified status: card and detail panel agree for every status', (
    t,
  ) async {
    final s = AppState.ephemeral();
    final key = CorePathResolver.currentPlatformKey();
    final installedReady = core('nesbyte', ['nes'], name: 'NesByte');
    final installedBios = core('geometry1', ['psx'], name: 'Geometry1', bios: true);
    final installedUpdateV1 = core('advancebit', ['gba'], name: 'AdvanceBit', version: '0.10');
    final installedUpdateV2 = core('advancebit', ['gba'], name: 'AdvanceBit', version: '0.11-dev');
    final availBundled = core('pocketbit', ['gb'], name: 'PocketBit');
    final availDownload = core(
      'dreamarc',
      ['dc'],
      name: 'DreamArc',
      delivery: {Platform.operatingSystem: 'download'},
    );

    s.registry.loadCatalog({
      installedReady.id: jsonEncode(installedReady.toJson()),
      installedBios.id: jsonEncode(installedBios.toJson()),
      installedUpdateV1.id: jsonEncode(installedUpdateV1.toJson()),
      availBundled.id: jsonEncode(availBundled.toJson()),
      availDownload.id: jsonEncode(availDownload.toJson()),
    });
    s.coreRelease = CoreRelease.fromJson({
      'repo': '0xJ1nn/ezcore',
      'tag': 'v0.2.0',
      'assets': {
        key: {'dreamarc': 'dreamarc_libretro-test.core'},
      },
    });
    s.registry.install(installedReady, expectedSha256: 'pin');
    s.registry.install(installedBios, expectedSha256: 'pin');
    s.registry.install(installedUpdateV1, expectedSha256: 'pin');
    // Load newer catalog version for advancebit -> updateAvailable.
    s.registry.loadCatalog({
      installedUpdateV2.id: jsonEncode(installedUpdateV2.toJson()),
    });

    await pump(t, const Size(1280, 800), state: s);

    // 1. Update available (first alphabetically by system: Game Boy Advance)
    expect(s.registry.statusOf(installedUpdateV2), CoreStatus.updateAvailable);
    // Appears in both card and detail panel.
    expect(find.text('Update available'), findsNWidgets(2));
    expect(find.text('Update'), findsOneWidget);

    // 2. Installed + Ready (Nintendo Entertainment System)
    await t.tap(find.text('NesByte 1.0').first);
    await t.pump();
    expect(find.text('Ready'), findsNWidgets(2));
    expect(find.text('Bundled with ezCORE · installs offline'), findsOneWidget);

    // 3. Installed + Needs BIOS (PlayStation) — scroll into view if below fold.
    final gridScroll = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    await t.scrollUntilVisible(
      find.text('Geometry1 1.0'),
      150,
      scrollable: gridScroll,
    );
    await t.pump();
    await t.tap(find.text('Geometry1 1.0').first);
    await t.pump();
    expect(find.text('Ready · needs BIOS files'), findsNWidgets(2));

    // Switch to Available tab
    await t.tap(find.text('Available'));
    await t.pump();

    // 4. Downloadable (Dreamcast) — first alphabetically
    expect(find.text('Available to download'), findsNWidgets(2));
    expect(find.text('Download on demand · SHA-256 verified'), findsOneWidget);

    // 5. Bundled / ready to install (Game Boy)
    await t.tap(find.text('PocketBit 1.0').first);
    await t.pump();
    expect(find.text('Included · ready to install'), findsNWidgets(2));
    expect(find.text('Bundled with ezCORE · installs offline'), findsOneWidget);
  });

  testWidgets('installing status is reflected in both card and detail while downloading', (
    t,
  ) async {
    final tmpDir = Directory.systemTemp.createTempSync('ezcore_busy_status');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });
    final controller = StreamController<List<int>>();
    final key = CorePathResolver.currentPlatformKey();
    final bytes = utf8.encode('core-bytes');
    final pin = await t.runAsync(() async {
      final f = File('${tmpDir.path}/pin')..writeAsBytesSync(bytes);
      return const DartHashVerifier().sha256File(f.path);
    });
    final dl = CoreDownloader(
      dirs: _FakeDirs(tmpDir),
      fetcher: _ControlledFetcher((_) => controller.stream),
      hashes: const DartHashVerifier(),
      isIOS: () => false,
    );
    final s = AppState.internal(
      persistence: null,
      saves: MemorySaveSyncProvider(),
      coreDirProvider: _FakeDirs(tmpDir),
      downloader: dl,
    );
    final m = core(
      'dreamarc',
      ['dc'],
      name: 'DreamArc',
      delivery: {Platform.operatingSystem: 'download'},
      artifacts: {key: pin!},
    );
    s.registry.loadCatalog({m.id: jsonEncode(m.toJson())});
    s.coreRelease = CoreRelease.fromJson({
      'repo': '0xJ1nn/ezcore',
      'tag': 'v0.2.0',
      'assets': {
        key: {'dreamarc': 'dreamarc_libretro-test.core'},
      },
    });

    await pump(t, const Size(1280, 800), state: s);
    await t.tap(find.text('Available'));
    await t.pump();
    await t.tap(find.text('Install'));
    await t.pump();

    // While in-flight, both card and detail agree on Downloading….
    expect(find.text('Downloading…'), findsNWidgets(2));
    expect(find.text('Cancel download'), findsOneWidget);

    controller.add(bytes);
    unawaited(controller.close());
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      if (s.registry.isInstalled('dreamarc')) break;
    }
    expect(s.registry.isInstalled('dreamarc'), isTrue);
  });

  testWidgets('cores are named by system, with status and trust', (t) async {
    await pump(t, const Size(1280, 800));
    expect(find.text('3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Game Boy Advance, Game Boy'), findsWidgets);
    // The detail panel opens on the first card and shows its Verified pill.
    expect(find.text('Verified'), findsOneWidget);
    // Trust is a detail-panel property, not card decoration.
    expect(find.text('Unverified'), findsNothing);
    await t.tap(find.text('MSX').last);
    await t.pump();
    expect(find.text('Unverified'), findsOneWidget, reason: 'user package');
    expect(find.text('Installed from a file'), findsOneWidget);
    final gridScroll = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    await t.scrollUntilVisible(
      find.text('Ready · needs BIOS files'),
      150,
      scrollable: gridScroll,
    );
    await t.pump();
    expect(find.text('Ready · needs BIOS files'), findsOneWidget);

    await t.tap(find.text('Available'));
    await t.pump();
    expect(find.text('Available to download'), findsWidgets);
    expect(find.text('Included · ready to install'), findsWidgets);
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

  test('displayCoreVersion strips git hashes and prerelease tags', () {
    expect(displayCoreVersion('0.11-dev'), '0.11');
    expect(displayCoreVersion('2.2+git.eddf263'), '2.2');
    expect(displayCoreVersion('0.30+git.d44bfa1'), '0.30');
    expect(displayCoreVersion('7.0-pre'), '7.0');
    expect(displayCoreVersion('1.0-preview6'), '1.0');
    expect(displayCoreVersion('1.32.1'), '1.32.1');
  });

  testWidgets('wide screens show the detail beside the list', (t) async {
    String? browsed;
    await pump(t, const Size(1280, 800), onBrowse: (id) => browsed = id);
    final gridScroll = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    await t.scrollUntilVisible(
      find.text('PlayStation'),
      150,
      scrollable: gridScroll,
    );
    await t.pump();
    await t.tap(find.text('PlayStation').last);
    await t.pump();
    expect(find.textContaining('scph1001.bin'), findsOneWidget);
    await t.tap(find.text('Show games'));
    await t.pump();
    expect(browsed, 'geometry1');
  });

  testWidgets('phone portrait turns the grid into a list of rows', (t) async {
    await pump(t, const Size(390, 844));
    expect(find.byType(SliverGrid), findsNothing);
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
    expect(find.text('Dreamcast'), findsWidgets);
    expect(find.text('Available to download'), findsWidgets);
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
