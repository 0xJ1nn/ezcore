// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/services/save_folder.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/folder_sync.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/save_folder_sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_loading.dart';
import 'screen_checks.dart';

void main() {
  setUpAll(loadBundledFonts);

  late Directory work;
  late AppState here, there;
  final id = 'imp-${'a' * 64}';

  AppState device(String name) {
    final state = AppState.internal(
      persistence: null,
      saves: LocalSaveSyncProvider(Directory('${work.path}/$name')),
    );
    state.games = [
      GameEntry(
        id: id,
        title: 'Lanterns of Vell',
        system: 'gb',
        filePath: '/games/lanterns.gb',
        extension: 'gb',
        coreId: 'pocketbit',
      ),
    ];
    state.setSetting(FolderSync.settingKey, {
      'grant': '${work.path}/folder',
      'name': 'folder',
    });
    return state;
  }

  File battery(String name) => File('${work.path}/$name/sram/$id/lanterns.srm');

  void play(String name, String save) => battery(name)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(save);

  setUp(() {
    work = Directory.systemTemp.createTempSync('ezcore-sheets-');
    Directory('${work.path}/folder').createSync();
    here = device('here');
    there = device('there');
  });
  tearDown(() {
    here.dispose();
    there.dispose();
    work.deleteSync(recursive: true);
  });

  /// Files are read and written in real time, the screen in test time.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<BuildContext> screen(WidgetTester t, Size size) async {
    useScreen(t, size);
    late BuildContext context;
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (c) {
            context = c;
            return const Scaffold();
          },
        ),
      ),
    );
    return context;
  }

  testWidgets('played apart: asked before the start, and undone later', (
    t,
  ) async {
    final context = await screen(t, const Size(320, 568));
    play('there', 'saved there');
    play('here', 'saved here');
    await t.runAsync(there.sync.run);

    bool? ready;
    Future<void> start() async {
      await t.runAsync(() async {
        savesReady(context, here, here.games.single).then((v) => ready = v);
      });
      await settle(t);
    }

    await start();
    expect(find.text('Which save do you want?'), findsOneWidget);
    expect(await screenFaults(t), isEmpty);

    // Leaving it open starts nothing and changes nothing.
    Navigator.of(context).pop();
    await settle(t);
    expect(ready, isFalse);
    expect(battery('here').readAsStringSync(), 'saved here');

    await start();
    await t.tap(find.text('Linux'));
    await settle(t);
    expect(ready, isTrue);
    expect(battery('here').readAsStringSync(), 'saved there');

    await t.runAsync(() async {
      showEarlierSaves(context, state: here, game: here.games.single);
    });
    await settle(t);
    await t.tap(find.textContaining('Saved today at'));
    await settle(t);
    expect(battery('here').readAsStringSync(), 'saved here');
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('a save still on its way is said before the start', (t) async {
    final context = await screen(t, const Size(844, 390));
    play('there', 'saved there');
    await t.runAsync(there.sync.run);
    for (final f in work.listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.save')) f.writeAsStringSync('sav');
    }
    bool? ready;
    await t.runAsync(() async {
      savesReady(context, here, here.games.single).then((v) => ready = v);
    });
    await settle(t);
    expect(find.text('A newer save is on its way'), findsOneWidget);
    expect(await screenFaults(t), isEmpty);
    await t.tap(find.text('Play now'));
    await settle(t);
    expect(ready, isTrue);
    expect(battery('here').existsSync(), isFalse);
  });

  testWidgets('without a folder a game starts at once', (t) async {
    final context = await screen(t, const Size(390, 844));
    await here.sync.stop();
    expect(await savesReady(context, here, here.games.single), isTrue);
  });

  test('times read as a person would say them', () {
    final now = DateTime(2026, 3, 2, 9);
    String at(DateTime t) => saveTime(t, now: now);
    expect(at(DateTime(2026, 3, 2, 8, 5)), 'today at 08:05');
    expect(at(DateTime(2026, 3, 1, 23, 59)), 'yesterday at 23:59');
    expect(at(DateTime(2026, 2, 27, 12)), '27 Feb at 12:00');
    expect(at(DateTime(2025, 12, 31, 12)), '31 Dec 2025 at 12:00');
  });

  test('phones and the Mac reach the folder through the system', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('ezcore/savefolder');
    final asked = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          asked.add(call);
          return switch (call.method) {
            'list' => ['a.save'],
            'read' => Uint8List.fromList([1]),
            _ => null,
          };
        });
    final folder = ChannelSaveFolder('grant');
    expect(await folder.list('g'), ['a.save']);
    expect(await folder.read('g/a.save'), [1]);
    await folder.write('g/b.save', Uint8List.fromList([2]));
    await folder.delete('g/a.save');
    expect((asked[2].arguments as Map)['bytes'], [2]);

    // Swift and Kotlin are not compiled here; hold them to the same names.
    final swift = File('apple/EzcoreSaveFolder.swift').readAsStringSync();
    final kotlin = File(
      'android/app/src/main/kotlin/com/ezcore/app/SaveFolder.kt',
    ).readAsStringSync();
    for (final native in [swift, kotlin]) {
      for (final word in [
        channel.name,
        'pick',
        'grant',
        'path',
        'name',
        'bytes',
        for (final call in asked) call.method,
      ]) {
        expect(native, contains('"$word"'));
      }
    }
    for (final runner in [
      'ios/Runner/AppDelegate.swift',
      'macos/Runner/MainFlutterWindow.swift',
    ]) {
      expect(File(runner).readAsStringSync(), contains('EzcoreSaveFolder('));
    }
  });
}
