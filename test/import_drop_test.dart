// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/screens/import_screen.dart';
import 'package:ezcore/state/app_state.dart';

/// Dropping files or a folder anywhere on the window starts a scan of what was
/// dropped. The drop arrives on the desktop drop plugin's channel, so these
/// tests send the same messages the platform does.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('desktop_drop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> send(String method, List<Object> args) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  /// The plugin's Linux/Windows/macOS payloads: enter with a position, then
  /// the finished operation with the dropped paths.
  Future<void> drop(WidgetTester tester, List<String> paths) async {
    await send('entered', [200.0, 200.0]);
    await tester.pump();
    await send('performOperation', paths);
    await tester.pump();
  }

  /// A valid GBA file (magic at 0x04, binary, 4 KiB) under [dir].
  Future<File> writeRom(Directory dir, String name) async {
    final bytes = List<int>.filled(4096, 0xFF);
    const magic = [0x24, 0xFF, 0xAE, 0x51, 0x69, 0x9A, 0xA2, 0x21];
    for (var i = 0; i < magic.length; i++) {
      bytes[0x04 + i] = magic[i];
    }
    final file = File('${dir.path}${Platform.pathSeparator}$name.gba');
    await file.writeAsBytes(bytes);
    return file;
  }

  void installGba(AppState state) {
    for (final m in state.registry.catalog) {
      if (m.id != 'advancebit') continue;
      state.registry.install(
        m,
        expectedSha256: m.artifacts.values.isEmpty
            ? 'test'
            : m.artifacts.values.first,
      );
      return;
    }
  }

  Future<void> pumpImport(WidgetTester tester, AppState state) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: ImportScreen(state: state)));
    await tester.pumpAndSettle();
  }

  /// Runs the scan to its end (the progress bar's minimum is 2.2 s).
  Future<void> settleScan(WidgetTester tester) async {
    for (var i = 0; i < 250; i++) {
      if (find.text('Here’s what I found').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a dropped folder starts a scan of it', (tester) async {
    final state = AppState.ephemeral();
    late Directory folder;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('ezcore_drop_folder');
      await writeRom(folder, 'ember-circuit');
      await state.load();
      installGba(state);
    });
    await pumpImport(tester, state);
    expect(find.text('Add games'), findsOneWidget);

    // The whole window is the target, not one card.
    await drop(tester, [folder.path]);
    await tester.pump();
    expect(find.text('Looking for games…'), findsOneWidget);

    await settleScan(tester);
    expect(find.text('Here’s what I found'), findsOneWidget);
    expect(find.text('Ember Circuit'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() => folder.delete(recursive: true));
  });

  testWidgets('several dropped files and folders are one scan', (tester) async {
    final state = AppState.ephemeral();
    late Directory folder;
    late Directory other;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('ezcore_drop_many');
      other = await Directory.systemTemp.createTemp('ezcore_drop_other');
      await writeRom(folder, 'paper-lunar');
      await writeRom(other, 'ember-circuit');
      await state.load();
      installGba(state);
    });
    await pumpImport(tester, state);

    await drop(tester, [
      '${other.path}${Platform.pathSeparator}ember-circuit.gba',
      folder.path,
    ]);
    await tester.pump();
    // One scan over everything dropped, not one per item.
    expect(find.text('Looking for games…'), findsOneWidget);

    await settleScan(tester);
    expect(find.text('Paper Lunar'), findsOneWidget);
    expect(find.text('Ember Circuit'), findsOneWidget);
    expect(find.text('Add 2 games'), findsOneWidget);

    // Dropped once more, the same file is not listed or added a second time.
    await drop(tester, [other.path]);
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Ember Circuit'), findsOneWidget);
    expect(find.text('Add 2 games'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() async {
      await folder.delete(recursive: true);
      await other.delete(recursive: true);
    });
  });

  testWidgets('a drop during the scan is ignored, with no ring',
      (tester) async {
    final state = AppState.ephemeral();
    late Directory folder;
    late Directory other;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('ezcore_drop_busy');
      other = await Directory.systemTemp.createTemp('ezcore_drop_busy2');
      await writeRom(folder, 'paper-lunar');
      await writeRom(other, 'ember-circuit');
      await state.load();
      installGba(state);
    });
    await pumpImport(tester, state);

    await drop(tester, [folder.path]);
    await tester.pump();
    expect(find.text('Looking for games…'), findsOneWidget);

    // A second drop while the first scan runs must not start beside it.
    await send('entered', [200.0, 200.0]);
    await tester.pump();
    expect(find.byKey(const Key('import-drop-overlay')), findsNothing);
    await send('performOperation', [other.path]);
    await tester.pump();

    await settleScan(tester);
    // One scan's worth: the dropped folder of the first drop, not both.
    expect(find.text('Paper Lunar'), findsOneWidget);
    expect(find.text('Ember Circuit'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() async {
      await folder.delete(recursive: true);
      await other.delete(recursive: true);
    });
  });

  testWidgets('a drop on Review adds the files to the list', (tester) async {
    final state = AppState.ephemeral();
    late Directory folder;
    late Directory other;
    await tester.runAsync(() async {
      folder = await Directory.systemTemp.createTemp('ezcore_drop_review');
      other = await Directory.systemTemp.createTemp('ezcore_drop_review2');
      await writeRom(folder, 'paper-lunar');
      await writeRom(other, 'ember-circuit');
      await state.load();
      installGba(state);
    });
    await pumpImport(tester, state);

    await drop(tester, [folder.path]);
    await settleScan(tester);
    expect(find.text('Paper Lunar'), findsOneWidget);
    expect(find.text('Add 1 game'), findsOneWidget);

    // The review is not thrown away: the new file joins the list.
    await drop(tester, [other.path]);
    for (var i = 0; i < 250; i++) {
      if (find.text('Ember Circuit').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('Here’s what I found'), findsOneWidget);
    expect(find.text('Paper Lunar'), findsOneWidget);
    expect(find.text('Ember Circuit'), findsOneWidget);
    expect(find.text('Add 2 games'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
    await tester.runAsync(() async {
      await folder.delete(recursive: true);
      await other.delete(recursive: true);
    });
  });

  test('the desktop platforms are the ones with a drop channel', () {
    // Phones have no window to drop onto; the plugin is desktop-only here.
    expect(
      ImportScreen.supportsDrop,
      Platform.isLinux || Platform.isWindows || Platform.isMacOS,
    );
  });
}
