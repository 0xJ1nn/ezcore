// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

// Two or more devices, each with its own app data, and one folder between
// them. No save may be lost, whatever arrives late, half or at the same time.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ezcore/models/game_entry.dart';
import 'package:ezcore/services/save_folder.dart';
import 'package:ezcore/state/app_state.dart';
import 'package:ezcore/state/folder_sync.dart';
import 'package:ezcore/state/save_sync.dart';
import 'package:flutter_test/flutter_test.dart';

/// The shared folder, with the faults a cloud folder has.
class _Cloud extends DirectorySaveFolder {
  _Cloud(super.root);

  /// Files that are listed but not, or only half, downloaded.
  final late = <String, int>{};
  bool offline = false;

  /// Throws after this many more writes, as when the app is stopped.
  int? writesLeft;

  void _check() {
    if (offline) throw const FileSystemException('offline');
  }

  @override
  Future<List<String>> list(String path) {
    _check();
    return super.list(path);
  }

  @override
  Future<Uint8List?> read(String path) async {
    _check();
    final bytes = await super.read(path);
    for (final MapEntry(key: part, value: length) in late.entries) {
      if (path.contains(part) && bytes != null) {
        return length == 0
            ? null
            : Uint8List.sublistView(bytes, 0, math.min(length, bytes.length));
      }
    }
    return bytes;
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    _check();
    if (writesLeft case final left?) {
      if (left == 0) throw const FileSystemException('stopped');
      writesLeft = left - 1;
    }
    late.removeWhere((part, _) => path.contains(part)); // here from now on
    return super.write(path, bytes);
  }
}

final _id = 'imp-${'a' * 64}';

/// One device: its app data, its library and what its player does.
class _Machine {
  _Machine(this.data, this.cloud, {this.file = 'lanterns.gb'}) {
    start();
  }

  final Directory data;
  final _Cloud cloud;
  final String file;
  late AppState state;

  /// The app starts, with the data it left.
  void start() {
    state = AppState.internal(
      persistence: null,
      saves: LocalSaveSyncProvider(data),
    );
    state.games = [
      GameEntry(
        id: _id,
        title: 'Lanterns of Vell',
        system: 'gb',
        filePath: '/games/$file',
        extension: 'gb',
        coreId: 'pocketbit',
      ),
    ];
    state.sync.open = (_) => cloud;
    state.setSetting(FolderSync.settingKey, {'grant': 'x', 'name': 'Cloud'});
  }

  FolderSync get sync => state.sync;
  GameEntry get game => state.games.single;
  File get _battery =>
      File('${data.path}/sram/$_id/${file.split('.').first}.srm');

  String? get battery =>
      _battery.existsSync() ? _battery.readAsStringSync() : null;

  /// Plays: the core writes the battery save, the app the automatic snapshot.
  Future<void> play(String? battery, {String? auto}) async {
    if (battery != null) {
      _battery.parent.createSync(recursive: true);
      _battery.writeAsStringSync(battery);
    }
    if (auto != null) await snapshot('auto', auto);
  }

  Future<void> snapshot(String slot, String bytes) =>
      state.saves.upload(_id, slot, utf8.encode(bytes));

  Future<String?> read(String slot) async {
    final bytes = await state.saves.download(_id, slot);
    return bytes == null ? null : utf8.decode(bytes);
  }

  Future<Map<String, String?>> get snapshots async => {
    for (final s in await state.saves.list(_id)) s.id: await read(s.id),
  };

  Future<void> run() async {
    await sync.run();
    expect(sync.problem, isNull);
  }
}

void main() {
  late Directory work;
  late _Cloud cloud;
  late _Machine a, b;
  var count = 0;

  _Machine machine({String file = 'lanterns.gb'}) => _Machine(
    Directory('${work.path}/m${count++}')..createSync(),
    cloud,
    file: file,
  );

  setUp(() {
    work = Directory.systemTemp.createTempSync('ezcore-sync-');
    cloud = _Cloud((Directory('${work.path}/cloud')..createSync()).path);
    a = machine();
    b = machine();
  });
  tearDown(() {
    a.state.dispose();
    b.state.dispose();
    work.deleteSync(recursive: true);
  });

  List<String> stored() => [
    for (final f in Directory(cloud.root).listSync(recursive: true))
      if (f is File && f.path.endsWith('.save')) f.path.split('/').last,
  ];

  test('a save made on one device loads on the other', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.state.saves.putThumbnail(_id, 'auto', Uint8List.fromList([1, 2]));
    await a.run();
    await b.run();
    expect(b.battery, 'chapter 1');
    expect(await b.snapshots, {'auto': 'moment 1'});
    expect(await b.state.saves.thumbnail(_id, 'auto'), [1, 2]);
    expect(b.game.stateCount, 1);

    await b.play('chapter 2', auto: 'moment 2');
    await b.run();
    await a.run();
    expect(a.battery, 'chapter 2');
    expect(await a.snapshots, {'auto': 'moment 2'});
    expect(a.sync.conflicts, isEmpty);
    // The replaced save can still be had back.
    expect(a.sync.earlier(_id), hasLength(1));
  });

  test('the file of the game may have another name on each device', () async {
    b = machine(file: 'Vell (Europe).gb');
    await a.play('chapter 1');
    await a.run();
    await b.run();
    expect(b.battery, 'chapter 1');
  });

  test('nothing is written again when nothing changed', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.run();
    await b.run();
    await a.run();
    cloud.writesLeft = 0;
    await a.run();
    await b.run();
    a.start();
    await a.run();
  });

  test('played apart: both saves stay until the user picks one', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.run();
    await b.run();
    await a.play('A went left', auto: 'A left');
    await b.play('B went right', auto: 'B right');
    await a.run();
    await b.run();

    final asked = b.sync.conflicts.single;
    expect(b.battery, 'B went right', reason: 'nothing is replaced unasked');
    expect(await b.snapshots, {'auto': 'B right'});
    expect(asked.device, 'Linux');

    // Asked again after a restart, even without the other file.
    cloud.offline = true;
    b.start();
    cloud.offline = false;
    await b.run();
    expect(b.sync.conflicts, hasLength(1));

    expect(await b.sync.choose(b.sync.conflicts.single, theirs: true), isTrue);
    expect(b.battery, 'A went left');
    expect(await b.read('auto'), 'A left', reason: 'resuming keeps the choice');
    expect((await b.snapshots).values, contains('B right'));
    expect(b.sync.conflicts, isEmpty);

    await b.run();
    await a.run();
    expect(a.battery, 'A went left');
    expect(a.sync.conflicts, isEmpty);
    expect((await a.snapshots).values, contains('B right'));

    // And back again: the save that was not chosen is not gone.
    final other = b.sync.earlier(_id).first;
    expect(await b.sync.bringBack(b.game, other), isTrue);
    expect(b.battery, 'B went right');
    expect(await b.read('auto'), isNull);
    expect((await b.snapshots).values, containsAll(['A left', 'B right']));
    await b.run();
    await a.run();
    expect(a.battery, 'B went right');
  });

  test('choosing the save of this device settles it for both', () async {
    await a.play('A saved');
    await b.play('B saved', auto: 'B moment');
    await a.run();
    await b.run();
    expect(await b.sync.choose(b.sync.conflicts.single, theirs: false), isTrue);
    await b.run();
    await a.run();
    expect([a.battery, b.battery], ['B saved', 'B saved']);
    expect(await a.read('auto'), 'B moment');
    expect(a.sync.earlier(_id), hasLength(1));
    expect(b.sync.earlier(_id), hasLength(1));
  });

  test('both devices answer differently: it is asked again', () async {
    await a.play('A saved');
    await b.play('B saved');
    await a.run();
    await b.run();
    await a.run();
    expect(await a.sync.choose(a.sync.conflicts.single, theirs: false), isTrue);
    expect(await b.sync.choose(b.sync.conflicts.single, theirs: false), isTrue);
    await a.run();
    await b.run();
    expect([a.battery, b.battery], ['A saved', 'B saved']);
    expect(b.sync.conflicts, hasLength(1));
  });

  test('a game played since the question keeps its newer save', () async {
    await a.play('A saved');
    await b.play('B saved');
    await a.run();
    await b.run();
    await b.play('B went on');
    expect(await b.sync.choose(b.sync.conflicts.single, theirs: true), isFalse);
    expect(b.battery, 'B went on');
  });

  test('a half downloaded save is never used', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.run();
    await b.run();
    await a.play('chapter 2, a longer one', auto: 'moment 2');
    await a.run();
    for (final length in [0, 1, 7]) {
      cloud.late[_id] = length;
      await b.run();
      expect(b.battery, 'chapter 1');
      expect(await b.snapshots, {'auto': 'moment 1'});
      expect(b.sync.isWaiting(_id), isTrue);
    }
    cloud.late.clear();
    await b.run();
    expect(b.battery, 'chapter 2, a longer one');
    expect(b.sync.waiting, 0);
  });

  test('a battery save waits for the snapshot that goes with it', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.run();
    await b.run();
    await a.play('chapter 2', auto: 'moment 2');
    final before = stored().toSet();
    await a.run();
    final fresh = stored().toSet().difference(before);
    for (final one in fresh) {
      cloud.late
        ..clear()
        ..[one] = 3;
      await b.run();
      expect(b.battery, 'chapter 1');
      expect(await b.snapshots, {'auto': 'moment 1'});
    }
  });

  test('half a list of another device changes nothing', () async {
    await a.play('chapter 1');
    await a.run();
    cloud.late['devices/'] = 40;
    await b.run();
    expect(b.battery, isNull);
    cloud.late.clear();
    await b.run();
    expect(b.battery, 'chapter 1');
  });

  test(
    'an old automatic snapshot does not undo a newer battery save',
    () async {
      await a.play('chapter 1', auto: 'moment 1');
      await a.run();
      await b.run();
      // B only looks at the game: a new snapshot, the same battery save.
      await b.play(null, auto: 'B looked');
      await a.play('chapter 2', auto: 'moment 2');
      await a.run();
      await b.run();
      expect(b.battery, 'chapter 2');
      expect(await b.read('auto'), 'moment 2');
      expect((await b.snapshots).values, contains('B looked'));
      await a.run();
      expect(a.battery, 'chapter 2');
      expect(await a.read('auto'), 'moment 2');
    },
  );

  test('snapshots made apart under one name both stay', () async {
    await a.snapshot('Before the gate', 'from A');
    await b.snapshot('Before the gate', 'from B');
    for (var i = 0; i < 3; i++) {
      await a.run();
      await b.run();
    }
    expect((await a.snapshots).values.toSet(), {'from A', 'from B'});
    expect((await b.snapshots).values.toSet(), {'from A', 'from B'});
    expect(await a.snapshots, hasLength(2), reason: 'no copies of copies');
    expect(await b.snapshots, hasLength(2));
  });

  test('three devices agree on a slot name created apart in any merge order', () async {
    final c = machine();
    addTearDown(c.state.dispose);
    await a.snapshot('Shared slot', 'from A');
    await b.snapshot('Shared slot', 'from B');
    await a.run();
    // B publishes while A's save is still arriving, so both clocks enter the
    // folder concurrently before either merges the other.
    cloud.late[_id] = 3;
    await b.run();
    cloud.late.clear();
    // C merges both while A and B merge each other independently.
    await c.run();
    await a.run();
    await b.run();
    for (var i = 0; i < 3; i++) {
      await a.run();
      await b.run();
      await c.run();
    }
    final snapA = await a.snapshots;
    final snapB = await b.snapshots;
    final snapC = await c.snapshots;
    expect(snapB, snapA);
    expect(snapC, snapA);
    expect(snapA.values.toSet(), {'from A', 'from B'});
  });

  test('a deleted or renamed snapshot is so on the other device', () async {
    await a.snapshot('one', '1');
    await a.snapshot('two', '2');
    await a.run();
    await b.run();
    await a.state.saves.remove(_id, 'one');
    await a.state.saves.rename(_id, 'two', 'second');
    await a.run();
    await b.run();
    expect(await b.snapshots, {'second': '2'});
    await a.run();
    expect(await a.snapshots, {'second': '2'});
  });

  test('a pinned snapshot is neither deleted nor replaced', () async {
    await a.snapshot('slot0', '1');
    await a.run();
    await b.run();
    await b.state.saves.setLocked(_id, 'slot0', true);
    await a.snapshot('slot0', '2');
    await a.run();
    await b.run();
    expect(await b.read('slot0'), '1');
    await a.run();
    expect(await a.read('slot0'), '2');

    await a.state.saves.remove(_id, 'slot0');
    await a.run();
    await b.run();
    expect(await b.read('slot0'), '1');
  });

  test(
    'a save changed on one device survives its deletion on another',
    () async {
      await a.snapshot('one', '1');
      await a.run();
      await b.run();
      await a.state.saves.remove(_id, 'one');
      await b.snapshot('one', 'went on');
      await a.run();
      await b.run();
      await a.run();
      expect(await b.read('one'), 'went on');
      expect(await a.read('one'), 'went on');
    },
  );

  test('empty save memory never stands for a save', () async {
    await a.play('chapter 1');
    await a.run();
    // A first look at the game: the core writes memory it never used.
    await b.play('\u0000\u0000\u0000\u0000');
    await b.run();
    expect(b.battery, 'chapter 1');
    expect(b.sync.conflicts, isEmpty);
    // A core that cannot read the save starts empty and writes that.
    await b.play('\u0000\u0000\u0000\u0000');
    await b.run();
    await a.run();
    expect([a.battery, b.battery], ['chapter 1', 'chapter 1']);
  });

  test('nothing is touched while the game runs', () async {
    await a.play('chapter 1');
    await a.run();
    await b.run();
    await a.play('chapter 2');
    await a.run();
    b.sync.playing = _id;
    await b.run();
    expect(b.battery, 'chapter 1');
    await b.play('B in the running game');
    b.sync.gameClosed(_id);
    await b.run();
    expect(b.sync.conflicts, hasLength(1));
    expect(b.battery, 'B in the running game');
  });

  test('stopped at any write, the next sync completes it', () async {
    for (var writes = 0; writes < 6; writes++) {
      await a.play('A $writes', auto: 'moment $writes');
      cloud.writesLeft = writes;
      await a.sync.run();
      cloud.writesLeft = null;
      a.start();
      await a.run();
      await b.run();
      expect(b.battery, 'A $writes');
      expect(await b.read('auto'), 'moment $writes');
      expect(b.sync.conflicts, isEmpty);
    }
  });

  test('a folder that is away says so and loses nothing', () async {
    await a.play('chapter 1');
    cloud.offline = true;
    await a.sync.run();
    expect(a.sync.problem, contains('"Cloud" cannot be reached'));
    expect(a.battery, 'chapter 1');
    cloud.offline = false;
    await a.run();
    await b.run();
    expect(b.battery, 'chapter 1');
  });

  test('an emptied folder fills again and deletes nothing', () async {
    await a.play('chapter 1');
    await a.run();
    await b.run();
    for (final e in Directory(cloud.root).listSync()) {
      e.deleteSync(recursive: true);
    }
    await a.run();
    await b.run();
    expect([a.battery, b.battery], ['chapter 1', 'chapter 1']);
    expect(stored(), hasLength(1));
  });

  test('a new device, or the app installed again, gets everything', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.run();
    a.state.dispose();
    a = machine();
    await a.run();
    expect(a.battery, 'chapter 1');
    expect(await a.read('auto'), 'moment 1');
  });

  test('without its record a device asks instead of guessing', () async {
    await a.play('chapter 1');
    await a.run();
    await b.run();
    await a.play('chapter 2');
    await a.run();
    File('${b.data.path}/sync/state.json').writeAsStringSync('{"dev');
    b.start();
    await b.run();
    expect(b.sync.conflicts, hasLength(1));
    expect(b.battery, 'chapter 1');
  });

  test('app data copied to a second device is noticed', () async {
    await a.play('chapter 1');
    await a.run();
    // Moving to a new phone copies the app's data, its identity included.
    final copy = Directory('${work.path}/copy');
    for (final f in a.data.listSync(recursive: true).whereType<File>()) {
      final to = File(f.path.replaceFirst(a.data.path, copy.path));
      to.parent.createSync(recursive: true);
      f.copySync(to.path);
    }
    final c = _Machine(copy, cloud);
    addTearDown(c.state.dispose);
    await a.play('old phone');
    await c.play('new phone');
    await a.run();
    await c.run();
    expect(c.battery, 'new phone');
    expect(c.sync.conflicts, hasLength(1));
  });

  test('a file deleted behind the app comes back', () async {
    await a.play('chapter 1', auto: 'moment 1');
    await a.run();
    Directory('${a.data.path}/sram').deleteSync(recursive: true);
    Directory('${a.data.path}/$_id').deleteSync(recursive: true);
    await a.run();
    expect(a.battery, 'chapter 1');
    expect(await a.read('auto'), 'moment 1');
  });

  test('saves no device has any more leave the folder', () async {
    for (var i = 0; i < 4; i++) {
      await a.play('chapter $i', auto: 'moment $i');
      await a.run();
      await b.run();
    }
    await a.run();
    expect(stored(), hasLength(2));
  });

  test('names from another device cannot leave the save folder', () async {
    await a.snapshot('fine', '1');
    await a.run();
    final list = Directory(
      '${cloud.root}/ezCORE saves/devices',
    ).listSync().whereType<File>().single;
    final text = list.readAsStringSync();
    list.writeAsStringSync(text.replaceAll('/fine"', r'/..\\..\\evil"'));
    File(
      '${list.parent.path}/bad.json',
    ).writeAsStringSync(text.replaceAll('/fine"', '/../../evil"'));
    await b.run();
    expect(await b.snapshots, isEmpty);
    expect(
      work.listSync(recursive: true).where((e) => e.path.contains('evil')),
      isEmpty,
    );
  });

  test("a core's own save folder makes way for a newer save", () async {
    await a.play('packed 1');
    await a.run();
    await b.run();
    final unpacked = Directory('${b.data.path}/sram/$_id/lanterns')
      ..createSync();
    File('${unpacked.path}/card').writeAsStringSync('old');
    await a.play('packed 2');
    await a.run();
    await b.run();
    expect(b.battery, 'packed 2');
    expect(unpacked.existsSync(), isFalse);
  });

  // Three devices play, sync, stop half-way and answer in any order. A save's
  // text lists every save it was made from, so a lost one shows.
  for (var seed = 0; seed < 25; seed++) {
    test('no save is lost and all devices agree in the end ($seed)', () async {
      final random = math.Random(seed);
      final all = [a, b, machine()];
      addTearDown(all.last.state.dispose);
      final written = <String>{};
      final log = <String>[];
      var n = 0;

      Future<void> answer(_Machine m, {bool fresh = false}) async {
        for (final c in m.sync.conflicts) {
          final theirs = random.nextBool();
          log.add('${all.indexOf(m)} takes theirs: $theirs');
          // Refused when the game was played after the question.
          final done = await m.sync.choose(c, theirs: theirs);
          if (fresh) expect(done, isTrue);
        }
      }

      for (var step = 0; step < 40; step++) {
        final m = all[random.nextInt(3)];
        final who = all.indexOf(m);
        switch (random.nextInt(8)) {
          case 0 || 1:
            final save = '${m.battery ?? ''}<${n++}>';
            written.add(save);
            log.add('$who plays $save');
            await m.play(save, auto: 'at $save');
          case 2:
            log.add('$who looks');
            await m.play(null, auto: 'at ${m.battery ?? ''} look ${n++}');
          case 3:
            log.add('$who is stopped');
            cloud.writesLeft = random.nextInt(4);
            await m.sync.run();
            cloud.writesLeft = null;
            m.start();
          case 4:
            final files = stored();
            if (files.isEmpty) continue;
            cloud.late[files[random.nextInt(files.length)]] = random.nextInt(5);
            log.add('$who syncs while a file is late');
            await m.run();
            cloud.late.clear();
          case 5:
            await answer(m);
          default:
            log.add('$who syncs');
            await m.run();
        }
        // Resuming must never go back behind the battery save.
        final auto = await m.read('auto');
        if (auto != null) {
          expect(
            auto,
            startsWith('at ${m.battery ?? ''}'),
            reason: '$who after ${log.join('\n')}',
          );
        }
      }
      for (var round = 0; round < 6; round++) {
        for (final m in all) {
          await m.run();
          await answer(m, fresh: true);
          await m.run();
        }
      }
      final story = log.join('\n');
      expect({for (final m in all) m.battery}, hasLength(1), reason: story);
      expect([for (final m in all) ...m.sync.conflicts], isEmpty);
      final names = [for (final m in all) await m.snapshots];
      expect(names[1], names[0], reason: story);
      expect(names[2], names[0], reason: story);

      // Every save is in use, was played on from, or can be brought back.
      final kept = {
        for (final m in all) ...[
          ?m.battery,
          for (final f in Directory('${m.data.path}/sync/kept').listSync())
            if (f is File) f.readAsStringSync(),
        ],
      };
      for (final save in written) {
        expect(
          kept.any((k) => k.startsWith(save)),
          isTrue,
          reason: '$save is lost\n$story',
        );
      }
    });
  }
}
