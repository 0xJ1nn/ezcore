// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:convert';
import 'dart:io';

import 'package:ezcore/brand/brand_mark.dart';
import 'package:ezcore/main.dart';
import 'package:ezcore/models/core_manifest.dart';
import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/screens/onboarding_screen.dart';
import 'package:ezcore/services/core_downloader.dart';
import 'package:ezcore/services/core_path_resolver.dart';
import 'package:ezcore/services/hash_verifier.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/theme/symbols.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/collection_view.dart' show libraryViewKey;
import 'package:ezcore/widgets/library_header.dart' show LibraryLook;
import 'package:ezcore/widgets/library_looks/library_cover.dart';
import 'package:ezcore/widgets/onboarding_look_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget home) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: Tokens.theme(),
  home: home,
);

/// The gate the app uses: once loading finishes, first run replaces the shell
/// only while the library is empty and the answer has not been saved.
Widget _gated(AppState state) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: Tokens.theme(),
  home: ListenableBuilder(
    listenable: state,
    builder: (context, _) => FirstRunGate(
      state: state,
      shell: (_) => const Scaffold(body: Center(child: Text('Library'))),
    ),
  ),
);

class _FakeDirs implements LocalDataDirProvider {
  _FakeDirs(this.dir);
  final Directory dir;

  @override
  Future<Directory> localDataDir() async => dir;

  @override
  String localDataDirPath() => dir.path;
}

class _FakeFetcher implements CoreAssetFetcher {
  _FakeFetcher(this.respond);
  final Stream<List<int>> Function(Uri url) respond;
  final List<Uri> seen = [];

  @override
  Stream<List<int>> open(Uri url) {
    seen.add(url);
    return respond(url);
  }
}

CoreManifest _manifest(
  String id,
  List<String> systems, {
  String? name,
  String delivery = 'bundled',
  required String pin,
  String blockedReason = '',
}) {
  final key = CorePathResolver.currentPlatformKey();
  return CoreManifest(
    id: id,
    name: name ?? (id[0].toUpperCase() + id.substring(1)),
    version: '1.0',
    license: 'GPL-2.0-or-later',
    systems: systems,
    extensions: const ['bin'],
    cheatFamilies: const [],
    cheatsSupported: false,
    delivery: {Platform.operatingSystem: delivery},
    artifacts: blockedReason.isEmpty && delivery != 'absent'
        ? {key: pin}
        : const {},
    blockedReason: blockedReason,
  );
}

void main() {
  group('first-run gate', () {
    test('is due with an empty library and no saved answer', () {
      final state = AppState.ephemeral();
      expect(OnboardingScreen.shouldShow(state), isTrue);
    });

    test('a finished first run keeps the empty library', () async {
      final state = AppState.ephemeral();
      await state.setSetting(OnboardingScreen.completeKey, true);
      expect(OnboardingScreen.shouldShow(state), isFalse);
    });

    test('an existing collection skips first run', () {
      final state = AppState.ephemeral()
        ..games = const [
          GameEntry(
            id: 'lanterns',
            title: 'Lanterns of Vell',
            system: 'nds',
            filePath: '/Games/lanterns.nds',
            extension: 'nds',
          ),
        ];
      expect(OnboardingScreen.shouldShow(state), isFalse);
    });

    testWidgets('does not flash before loading finishes', (tester) async {
      final state = AppState.ephemeral();
      await tester.pumpWidget(_gated(state));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(OnboardingScreen), findsNothing);

      // Loading itself belongs to app startup; a loaded state makes the
      // gate's decision, so rebuild with the flag set.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(_gated(AppState.ephemeral()..loaded = true));
      await tester.pump();
      expect(find.byType(OnboardingScreen), findsOneWidget);
    });
  });

  testWidgets('welcome shows the mark and advances to the input step', (
    tester,
  ) async {
    final state = AppState.ephemeral();
    await tester.pumpWidget(_app(OnboardingScreen(state: state)));

    expect(find.byType(BrandMark), findsWidgets);
    expect(find.byType(BrandWordmark), findsOneWidget);
    expect(find.text('Get started'), findsOneWidget);

    await tester.tap(find.text('Get started'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // No pad is connected in a widget test, so the step says that instead of
    // claiming a controller came in.
    expect(find.text('Controller connected'), findsNothing);
    expect(find.text('Ready when you are'), findsOneWidget);
    expect(
      find.textContaining('Keys, mouse, touch and a controller all work'),
      findsOneWidget,
    );
    expect(find.byIcon(Symbols.sportsEsports), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
  });

  testWidgets('the look step previews every look and remembers the choice', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = AppState.ephemeral();
    await tester.pumpWidget(
      _app(OnboardingScreen(state: state, initialStep: 2)),
    );
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.text('Pick a look for your library'), findsOneWidget);
    expect(find.byType(OnboardingLookPicker), findsOneWidget);
    for (final look in LibraryLook.values) {
      expect(find.byKey(Key('look-card-${look.value}')), findsOneWidget);
    }
    expect(find.byKey(const Key('look-check-3d')), findsOneWidget);
    expect(find.byKey(const Key('look-check-shelf')), findsNothing);

    // The chosen look gets the full-width card; the rest are compact.
    expect(
      tester.getSize(find.byKey(const Key('look-card-3d'))),
      const Size(358, 170),
    );
    expect(
      tester.getSize(find.byKey(const Key('look-card-shelf'))),
      const Size(174, 128),
    );

    await tester.tap(find.byKey(const Key('look-card-shelf')));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byKey(const Key('look-check-shelf')), findsOneWidget);
    expect(find.byKey(const Key('look-check-3d')), findsNothing);

    await tester.tap(find.text('Continue'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(state.settings[libraryViewKey], 'shelf');
    expect(find.text('Pick systems to set up'), findsOneWidget);
  });

  testWidgets('each look shows its own arrangement of covers', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: OnboardingLookPicker(
            selected: LibraryLook.flow,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    int covers(LibraryLook look) => find
        .byWidgetPredicate(
          (w) =>
              w is LibraryCover &&
              w.gameId.startsWith('onboarding-${look.value}-'),
        )
        .evaluate()
        .length;
    expect(
      {for (final look in LibraryLook.values) look: covers(look)},
      {
        LibraryLook.flow: 3,
        LibraryLook.shelf: 8,
        LibraryLook.wall: 5,
        LibraryLook.grid: 18,
        LibraryLook.list: 4,
      },
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the active dot is the 24 px step marker', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(OnboardingScreen(state: AppState.ephemeral(), initialStep: 2)),
    );
    await tester.pump(const Duration(milliseconds: 700));

    expect(tester.getSize(find.byKey(const Key('step-dot-2'))).width, 24);
    expect(tester.getSize(find.byKey(const Key('step-dot-0'))).width, 6);
    expect(tester.getSize(find.byKey(const Key('step-dot-4'))).width, 6);
  });

  testWidgets(
    'systems step installs selected downloadable cores and advances to game import',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final tmpDir = Directory.systemTemp.createTempSync('ezcore_onboard_dl');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final bytes = utf8.encode('verified-dreamarc-bytes');
      final pin = await tester.runAsync(() async {
        final f = File('${tmpDir.path}/pin')..writeAsBytesSync(bytes);
        return const DartHashVerifier().sha256File(f.path);
      });
      final fetcher = _FakeFetcher((_) => Stream.fromIterable([bytes]));
      final dirs = _FakeDirs(tmpDir);
      final dl = CoreDownloader(
        dirs: dirs,
        fetcher: fetcher,
        hashes: const DartHashVerifier(),
        isIOS: () => false,
      );
      final state = AppState.internal(
        persistence: null,
        saves: MemorySaveSyncProvider(),
        coreDirProvider: dirs,
        downloader: dl,
      )..loaded = true;
      final key = CorePathResolver.currentPlatformKey();
      final dreamarc = _manifest(
        'dreamarc',
        ['dc'],
        name: 'DreamArc',
        delivery: 'download',
        pin: pin!,
      );
      final held = _manifest(
        'switch_hold',
        ['switch'],
        name: 'Switch',
        delivery: 'absent',
        pin: '',
        blockedReason: 'on hold',
      );
      final absent = _manifest(
        'bsnes',
        ['snes'],
        name: 'SuperBit',
        delivery: 'absent',
        pin: '',
      );
      state.registry.loadCatalog({
        dreamarc.id: jsonEncode(dreamarc.toJson()),
        held.id: jsonEncode(held.toJson()),
        absent.id: jsonEncode(absent.toJson()),
      });
      state.coreRelease = CoreRelease.fromJson({
        'repo': '0xJ1nn/ezcore',
        'tag': 'v0.2.0',
        'assets': {
          key: {'dreamarc': 'dreamarc_libretro-$key.so'},
        },
      });

      await tester.pumpWidget(
        _app(OnboardingScreen(state: state, initialStep: 3)),
      );
      await tester.pump();

      expect(find.text('Pick systems to set up'), findsOneWidget);
      // Installable downloadable core is offered; held and absent cores are hidden.
      expect(find.byKey(const Key('onboarding-core-dreamarc')), findsOneWidget);
      expect(find.text('Dreamcast'), findsOneWidget);
      expect(find.text('Nintendo Switch'), findsNothing);
      expect(find.text('Super Nintendo'), findsNothing);

      // Select Dreamcast and trigger install.
      await tester.tap(find.byKey(const Key('onboarding-core-dreamarc')));
      await tester.pump();
      expect(find.text('Install 1 core'), findsOneWidget);

      await tester.tap(find.text('Install 1 core'));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        if (find.text('Where are your games?').evaluate().isNotEmpty) break;
      }

      // Core was downloaded, verified, and installed in the registry.
      expect(fetcher.seen, hasLength(1));
      expect(state.registry.isInstalled('dreamarc'), isTrue);
      // Flow advanced cleanly to the games folder step, ready to import & play.
      expect(find.text('Where are your games?'), findsOneWidget);

      await tester.tap(find.text('Choose a folder'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(ImportScreen), findsOneWidget);
      expect(state.settings[OnboardingScreen.completeKey], isTrue);
    },
  );

  testWidgets('systems step reports download failure cleanly and lets player continue', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final tmpDir = Directory.systemTemp.createTempSync('ezcore_onboard_fail');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });
    final pin = await tester.runAsync(() async {
      final f = File('${tmpDir.path}/pin')..writeAsBytesSync(utf8.encode('good'));
      return const DartHashVerifier().sha256File(f.path);
    });
    final fetcher = _FakeFetcher((_) => Stream.fromIterable([utf8.encode('bad')]));
    final dirs = _FakeDirs(tmpDir);
    final dl = CoreDownloader(
      dirs: dirs,
      fetcher: fetcher,
      hashes: const DartHashVerifier(),
      isIOS: () => false,
    );
    final state = AppState.internal(
      persistence: null,
      saves: MemorySaveSyncProvider(),
      coreDirProvider: dirs,
      downloader: dl,
    )..loaded = true;
    final key = CorePathResolver.currentPlatformKey();
    final dreamarc = _manifest(
      'dreamarc',
      ['dc'],
      name: 'DreamArc',
      delivery: 'download',
      pin: pin!,
    );
    state.registry.loadCatalog({dreamarc.id: jsonEncode(dreamarc.toJson())});
    state.coreRelease = CoreRelease.fromJson({
      'repo': '0xJ1nn/ezcore',
      'tag': 'v0.2.0',
      'assets': {
        key: {'dreamarc': 'dreamarc_libretro-$key.so'},
      },
    });

    await tester.pumpWidget(
      _app(OnboardingScreen(state: state, initialStep: 3)),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('onboarding-core-dreamarc')));
    await tester.pump();
    await tester.tap(find.text('Install 1 core'));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      if (find
          .text(CoreDownloadFailure.checksumMismatch.sentence)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }

    expect(state.registry.isInstalled('dreamarc'), isFalse);
    expect(
      find.text(CoreDownloadFailure.checksumMismatch.sentence),
      findsOneWidget,
    );
    // Player is not trapped: Skip advances to the games folder step.
    await tester.tap(find.text('Skip'));
    await tester.pump();
    expect(find.text('Where are your games?'), findsOneWidget);
  });

  testWidgets('Not now finishes first run and lands on the library', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = AppState.ephemeral()..loaded = true;
    await tester.pumpWidget(_gated(state));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Get started'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Continue'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Continue'));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Continue'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Where are your games?'), findsOneWidget);
    expect(find.text('Choose a folder'), findsOneWidget);
    expect(find.text('Not now'), findsOneWidget);

    await tester.tap(find.text('Not now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(state.settings[OnboardingScreen.completeKey], isTrue);
    expect(OnboardingScreen.shouldShow(state), isFalse);
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.text('Library'), findsOneWidget);
  });

  testWidgets('Choose a folder opens Import and records the answer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final state = AppState.ephemeral();
    await tester.pumpWidget(
      _app(OnboardingScreen(state: state, initialStep: 4)),
    );
    await tester.pump(const Duration(milliseconds: 700));

    await tester.tap(find.text('Choose a folder'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(ImportScreen), findsOneWidget);
    expect(state.settings[OnboardingScreen.completeKey], isTrue);
  });

  testWidgets('the look cards keep five 200 px previews in one row', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Center(
            child: SizedBox(
              width: 1160,
              child: OnboardingLookPicker(
                selected: LibraryLook.grid,
                onSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    for (final look in LibraryLook.values) {
      expect(find.byKey(Key('look-card-${look.value}')), findsOneWidget);
    }
    expect(tester.getSize(find.byKey(const Key('look-card-grid'))).width, 200);
    expect(find.byKey(const Key('look-check-grid')), findsOneWidget);
  });
}
