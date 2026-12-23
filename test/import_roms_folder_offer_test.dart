// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/state/app_state.dart';

/// The managed games folder is the one place imports land, so the offer says
/// where it will be, lets the player put it elsewhere, and warns when that
/// place is synced by a cloud service.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AppState> pump(WidgetTester tester, Directory docs) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState.ephemeral(documentsProvider: () async => docs);
    await tester.runAsync(() async {
      await state.load();
    });
    await tester.pumpWidget(MaterialApp(
      // No watched folder and no drive root: the first card is the offer to
      // create the managed folder, which is what this test is about.
      home: ImportScreen(state: state, driveRoots: () => const []),
    ));
    await tester.pumpAndSettle();
    return state;
  }

  testWidgets('the offer shows the full path before it is created',
      (tester) async {
    late Directory docs;
    await tester.runAsync(() async {
      docs = await Directory.systemTemp.createTemp('ezcore_docs_show');
    });
    final state = await pump(tester, docs);

    // The card names the folder it will make, with its whole path, before
    // anything is created.
    final expected = '${docs.path}${Platform.pathSeparator}ezCORE ROMs';
    expect(find.textContaining(expected), findsOneWidget);
    expect(Directory(expected).existsSync(), isFalse);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() => docs.delete(recursive: true));
  });

  testWidgets('warns when the folder lands in a cloud-synced directory',
      (tester) async {
    late Directory docs;
    await tester.runAsync(() async {
      docs = await Directory.systemTemp.createTemp('ezcore_docs_cloud');
      await Directory('${docs.path}${Platform.pathSeparator}OneDrive')
          .create(recursive: true);
    });
    final state = await pump(
      tester,
      Directory('${docs.path}${Platform.pathSeparator}OneDrive'),
    );
    // The card says where the folder would go and names the service syncing
    // it before the player even opens the offer.
    expect(find.textContaining('OneDrive'), findsNWidgets(2));
    expect(find.textContaining('sync'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() => docs.delete(recursive: true));
  });

  testWidgets('the player can put the folder elsewhere', (tester) async {
    late Directory docs;
    late Directory elsewhere;
    await tester.runAsync(() async {
      docs = await Directory.systemTemp.createTemp('ezcore_docs_elsewhere');
      elsewhere = await Directory.systemTemp.createTemp('ezcore_docs_new_base');
    });
    final state = await pump(tester, docs);
    expect(find.byKey(const Key('import-roms-folder-change')), findsNothing);

    // The card opens the offer; the offer carries the change action.
    await tester.tap(find.byKey(const Key('import-source-watched')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('roms-folder-change')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const Key('roms-folder-path')))
          .data
          ?.endsWith('ezCORE ROMs'),
      isTrue,
    );

    // Picking another place re-opens the offer on it, and creating it puts
    // the folder there.
    ImportScreen.debugPickDirectory = () async => elsewhere.path;
    addTearDown(() => ImportScreen.debugPickDirectory = null);
    await tester.tap(find.byKey(const Key('roms-folder-change')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const Key('roms-folder-path'))).data,
      '${elsewhere.path}${Platform.pathSeparator}ezCORE ROMs',
    );
    await tester.tap(find.byKey(const Key('roms-folder-create')));
    await tester.pumpAndSettle();
    expect(
      Directory('${elsewhere.path}${Platform.pathSeparator}ezCORE ROMs')
          .existsSync(),
      isTrue,
    );

    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() async {
      await docs.delete(recursive: true);
      await elsewhere.delete(recursive: true);
    });
  });
}
