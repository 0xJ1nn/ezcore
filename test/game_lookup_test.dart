// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Titles and covers from the public lists: what is asked for, what is not, and
// that everything found stays without a network.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/services/art_fetcher.dart';
import 'package:ezcore/services/game_archive.dart';
import 'package:ezcore/services/game_art.dart';
import 'package:ezcore/services/local_data_dir.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/theme/tokens.dart';
import 'package:ezcore/widgets/game_match_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

/// A list of games as the libretro project publishes it.
Uint8List _list(List<Map<String, Object>> games) {
  final out = BytesBuilder()..add([...ascii.encode('RARCHDB'), 0]);
  out.add(Uint8List(8));
  void write(Object v) {
    switch (v) {
      case final String s:
        final b = utf8.encode(s);
        out
          ..add(b.length < 32 ? [0xa0 | b.length] : [0xd9, b.length])
          ..add(b);
      case final Uint8List b:
        out
          ..add([0xc4, b.length])
          ..add(b);
      case final int n:
        out.add([0xcd, n >> 8, n & 0xff]);
    }
  }

  for (final g in games) {
    out.addByte(0x80 | g.length);
    g.forEach((k, v) {
      write(k);
      write(v);
    });
  }
  out.addByte(0xc0);
  return out.takeBytes();
}

Uint8List _crc(List<int> bytes) =>
    (ByteData(4)..setUint32(0, GameArchive.crc32(bytes))).buffer.asUint8List();

void main() {
  late Directory data;
  late AppState state;
  late List<Uri> asked;
  late Map<String, List<int>> server;

  final cartridge = List.generate(4096, (i) => i * 7 & 0xff);
  final lanterns = {
    'name': 'Lanterns & Vell, The - 2.5 (Europe)',
    'crc': _crc(cartridge),
    'releaseyear': 1994,
    'genre': 'Puzzle',
  };
  final others = [
    {
      'name': 'Vell Racer (USA)',
      'crc': _crc([1]),
    },
    {
      'name': 'Lanterns & Vell, The - 2.5 (Japan)',
      'crc': _crc([2]),
    },
    // An entry without a name is part of the real lists.
    {
      'crc': _crc([3]),
    },
  ];
  const listPath =
      '/libretro/libretro-database/master/rdb/'
      'Nintendo - Nintendo Entertainment System.rdb';
  String cover(String name) =>
      '/libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master/'
      'Named_Boxarts/$name.png';
  final europe = cover('Lanterns _ Vell, The - 2.5 (Europe)');
  final japan = cover('Lanterns _ Vell, The - 2.5 (Japan)');

  Future<List<int>> fetch(Uri uri, Duration _, int _) async {
    asked.add(uri);
    return server[Uri.decodeComponent(uri.path)] ?? (throw NotOnServer());
  }

  GameEntry add(String name, List<int> bytes, {String system = 'nes'}) {
    final file = File('${data.path}/$name')..writeAsBytesSync(bytes);
    final game = GameEntry(
      id: 'imp-$name',
      title: name.split('.').first,
      system: system,
      filePath: file.path,
      extension: name.split('.').last,
    );
    state.addGame(game);
    return game;
  }

  GameEntry now(GameEntry g) => state.games.firstWhere((e) => e.id == g.id);
  File? art(GameEntry g) => GameArtResolver.shared.resolve(
    GameArtRequest(id: g.id, title: now(g).title, system: g.system),
  );

  setUp(() {
    data = Directory.systemTemp.createTempSync('ezcore-lookup-');
    PlatformLocalDataDirProvider.pinStartupDir(data.path);
    asked = [];
    server = {
      listPath: _list([lanterns, ...others]),
      europe: _png,
      japan: _png,
    };
    state = AppState.ephemeral();
    state.lookup.fetch = fetch;
  });
  tearDown(() {
    GameArtResolver.shared.sync(const {});
    data.deleteSync(recursive: true);
  });

  Future<void> turnOn() => state.setSetting(artLookupKey, true);

  test('nothing is asked for while the setting is off', () async {
    final g = add('secret name.nes', cartridge);
    final result = await state.lookup.run();
    expect(result.titles, 0);
    expect(await state.lookup.search(g, 'lanterns'), isNull);
    expect(asked, isEmpty);
    expect(Directory('${data.path}/catalogs').existsSync(), isFalse);
  });

  test(
    'a game gets its title, year, genre and cover, and keeps them',
    () async {
      await turnOn();
      final g = add('secret name.nes', [
        // The lists describe the cartridge without the header in front of it.
        0x4e, 0x45, 0x53, 0x1a, ...List.filled(12, 0), ...cartridge,
      ]);
      final unknown = add('My own game.nes', [9, 9, 9]);
      final result = await state.lookup.run();
      expect((result.titles, result.covers, result.offline), (1, 1, false));
      expect(now(g).title, 'The Lanterns & Vell - 2.5');
      expect((now(g).year, now(g).genre), (1994, 'Puzzle'));
      expect(art(g), isNotNull);
      expect(now(unknown).title, 'My own game');
      expect(state.lookup.progress, isNull);

      // Only a system and an official name ever leave the device.
      expect(asked.map((u) => Uri.decodeComponent(u.path)), [listPath, europe]);
      expect(asked.map((u) => u.query), everyElement(isEmpty));

      // Without a network: kept, and a game added later is still found.
      asked.clear();
      server.clear();
      final later = add('later.nes', cartridge);
      await state.lookup.run(only: {later.id});
      expect(now(later).title, 'The Lanterns & Vell - 2.5');
      expect(asked.map((u) => Uri.decodeComponent(u.path)), [europe, japan]);
      expect(art(g), isNotNull);
      expect(GameEntry.fromJson(now(g).toJson()), now(g));
      expect(now(g).copyWith(favorite: true).catalogName, isNotEmpty);
    },
  );

  test('the user corrects a match, and later runs leave it alone', () async {
    await turnOn();
    final g = add('secret name.nes', cartridge);
    await state.lookup.run();
    final found = (await state.lookup.search(g, 'lanterns vell'))!;
    expect(found.map((m) => m.name), [
      'Lanterns & Vell, The - 2.5 (Europe)',
      'Lanterns & Vell, The - 2.5 (Japan)',
    ]);
    asked.clear();
    await state.lookup.choose(now(g), found.last);
    expect(now(g).catalogName, contains('Japan'));
    expect(now(g).year, isNull);
    expect(asked.map((u) => Uri.decodeComponent(u.path)), [japan]);
    expect(art(g), isNotNull);

    await state.lookup.choose(now(g), null);
    asked.clear();
    await state.lookup.run();
    expect(now(g).title, 'Secret Name');
    expect(now(g).catalogName, isEmpty);
    expect(art(g), isNull);
    expect(asked, isEmpty);
  });

  test('no network changes nothing and says so', () async {
    await turnOn();
    final g = add('secret name.nes', cartridge);
    state.lookup.fetch = (_, _, _) => throw const SocketException('offline');
    final result = await state.lookup.run();
    expect((result.titles, result.offline), (0, true));
    expect(now(g), g);
  });

  test('a damaged list is refused and does not replace a good one', () async {
    await turnOn();
    final good = server[listPath]!;
    server[listPath] = good.sublist(0, good.length - 9);
    final g = add('secret name.nes', cartridge);
    expect((await state.lookup.run()).offline, isTrue);
    expect(now(g), g);

    server[listPath] = good;
    await state.lookup.run();
    final list = File(
      '${data.path}/catalogs/Nintendo - Nintendo Entertainment System.rdb',
    )..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 40)));
    server[listPath] = utf8.encode('<html>sign in to this network</html>');
    await state.lookup.run();
    add('another.nes', [5]);
    asked.clear();
    await state.lookup.run();
    expect(asked, hasLength(1), reason: 'an old list is asked for again');
    expect(list.readAsBytesSync(), good);
  });

  test('a release without a cover gets the one of another release', () async {
    await turnOn();
    server.remove(europe);
    final g = add('secret name.nes', cartridge);
    expect((await state.lookup.run()).covers, 1);
    expect(asked.skip(1).map((u) => Uri.decodeComponent(u.path)), [
      europe,
      japan,
    ]);
    expect(now(g).catalogName, contains('Europe'));
    expect(art(g), isNotNull);
  });

  test('a cover that is a link to another one is followed once', () async {
    await turnOn();
    server[europe] = utf8.encode(japan.split('/').last);
    final g = add('secret name.nes', cartridge);
    expect((await state.lookup.run()).covers, 1);
    expect(art(g), isNotNull);
  });

  test('missing covers do not end a run, a lost connection does', () async {
    await turnOn();
    server
      ..clear()
      ..[listPath] = _list([
        for (var i = 0; i < 9; i++)
          {
            'name': 'Game $i',
            'crc': _crc([i, i]),
          },
      ]);
    for (var i = 0; i < 9; i++) {
      add('$i.nes', [i, i]);
    }
    expect((await state.lookup.run()).offline, isFalse);
    expect(asked, hasLength(10));
    asked.clear();
    state.lookup.fetch = (uri, _, _) {
      asked.add(uri);
      throw const SocketException('offline');
    };
    expect((await state.lookup.run()).offline, isTrue);
    expect(asked, hasLength(3));
  });

  test('turning the setting off stops a run', () async {
    await turnOn();
    server[listPath] = _list([
      for (var i = 0; i < 9; i++)
        {
          'name': 'Game $i',
          'crc': _crc([i, i]),
        },
    ]);
    for (var i = 0; i < 9; i++) {
      add('$i.nes', [i, i]);
    }
    state.lookup.fetch = (uri, a, b) async {
      if (asked.length == 3) await state.setSetting(artLookupKey, false);
      return fetch(uri, a, b);
    };
    await state.lookup.run();
    expect(asked, hasLength(4));
  });

  testWidgets('the sheet says which game it is and lets the user choose', (
    t,
  ) async {
    await turnOn();
    final g = add('racer.nes', [8]);
    late BuildContext context;
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await t.runAsync(
          () => Future.delayed(const Duration(milliseconds: 60)),
        );
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    // The list is read in the background, which only runs in real time.
    late Future<void> done;
    Future<void> open(GameEntry g) async {
      await t.runAsync(() async {
        done = showGameMatch(context, state: state, game: g);
      });
      await settle();
    }

    await open(g);
    await t.tap(find.text('Vell Racer (USA)'));
    await settle();
    await t.runAsync(() => done);
    expect(now(g).title, 'Vell Racer');

    await open(now(g));
    await t.tap(find.text("Use the file's name"));
    await settle();
    await t.runAsync(() => done);
    expect(now(g).title, 'Racer');
  });
}
