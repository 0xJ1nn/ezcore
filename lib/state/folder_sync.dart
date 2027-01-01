// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/game_entry.dart';
import '../models/save_version.dart';
import '../services/game_archive.dart';
import '../services/save_folder.dart';
import '../services/sha256.dart';
import 'app_state.dart';
import 'save_sync.dart';

/// A battery save that was changed on two devices that did not know of each
/// other. Both are kept on this device until the user picks one.
class SaveConflict {
  const SaveConflict({
    required this.game,
    required this.mine,
    required this.theirs,
    required this.device,
    this.myAuto,
    this.theirAuto,
  });

  final GameEntry game;
  final SaveVersion mine;
  final SaveVersion theirs;

  /// The other device, by its kind: "iPhone or iPad", "Windows".
  final String device;

  /// The automatic snapshots that go with each: a snapshot holds the battery
  /// save of its moment, so resuming the wrong one would undo the choice.
  final SaveVersion? myAuto;
  final SaveVersion? theirAuto;
}

/// Keeps battery saves and snapshots in a folder the user chose, so a game can
/// go on on another device that uses the same folder.
///
/// What is in the folder:
///
/// * `devices/<id>.json`: which version of each save a device has. Only that
///   device writes it, so two devices never write the same file.
/// * `<game>/<hash>.save`: the saves, each named after its own contents. A
///   file that is still downloading, or damaged, does not match its name and
///   is left alone until it does.
///
/// No save on this device is replaced or deleted without a copy in
/// `sync/kept`, and none is touched while its game runs.
class FolderSync extends ChangeNotifier {
  FolderSync(this._state, this._data, {this.open = openSaveFolder});

  final AppState _state;

  /// The app's own data folder, or null in a session that keeps nothing.
  final Directory? _data;

  /// Opens the chosen folder; tests replace it.
  SaveFolder Function(SaveFolderChoice) open;

  static const settingKey = 'saveFolder';
  static const folderName = 'ezCORE saves';
  static const _auto = 'auto';
  static const _maxSaveBytes = 64 * 1024 * 1024;

  /// The game that runs now: its files belong to the core.
  String? playing;

  bool get running => _running;
  bool _running = false;

  /// When the last complete sync of this session ended.
  DateTime? get lastSync => _lastSync;
  DateTime? _lastSync;

  /// Why the last sync did not work, for the user, or null.
  String? get problem => _problem;
  String? _problem;

  /// Games with saves from another device that have not all arrived yet.
  int get waiting => _waiting.length;
  bool isWaiting(String game) => _waiting.contains(game);
  final _waiting = <String>{};

  List<SaveConflict> get conflicts => List.unmodifiable(_conflicts.values);
  SaveConflict? conflictFor(String game) => _conflicts[game];
  final _conflicts = <String, SaveConflict>{};

  SaveFolderChoice? get folder => switch (_state.settings[settingKey]) {
    {'grant': final String grant, 'name': final String name}
        when _data != null =>
      (grant: grant, name: name),
    _ => null,
  };

  bool get enabled => folder != null;

  Future<void> use(SaveFolderChoice choice) => _state.setSetting(settingKey, {
    'grant': choice.grant,
    'name': choice.name,
  });

  /// Saves stay where they are, here and in the folder.
  Future<void> stop() async {
    _retry?.cancel();
    await _state.removeSetting(settingKey);
    _conflicts.clear();
    _waiting.clear();
    _problem = null;
    _lastSync = null;
    _tell();
  }

  bool _disposed = false;

  /// The core has written its last bytes, so the game's files are free again.
  void gameClosed(String game) {
    if (playing == game) playing = null;
    unawaited(run(game: game));
  }

  /// The app came to the front: other devices may have played meanwhile.
  Future<void> refresh() {
    final last = _lastSync;
    return last != null &&
            DateTime.now().difference(last) < const Duration(minutes: 1)
        ? Future.value()
        : run();
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    super.dispose();
  }

  // --- what this device knows ---

  String _device = '';
  String _folderGrant = '';
  final _versions = <String, SaveVersion>{};

  /// Save files as they were at the last look.
  final _files = <String, _Known>{};

  /// Saves that are in the folder: the ones this device put there, which it
  /// also clears up, and the ones it found.
  final _sent = <String, String>{};
  final _found = <String, String>{};

  /// The list this device wrote last, and any it may have written since, by
  /// hash. Another one under its name means that two devices share an
  /// identity, as after moving to a new phone.
  var _published = <String>[];
  bool _loaded = false;

  /// Battery saves that were replaced here, by game, the newest first.
  final _earlier = <String, List<SaveVersion>>{};

  File get _record => File('${_data!.path}/sync/state.json');
  Directory get _kept => Directory('${_data!.path}/sync/kept');

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (jsonDecode(await _record.readAsString()) case {
        'device': final String device,
        'folder': final String folder,
        'versions': final Map<String, Object?> versions,
        'files': final Map<String, Object?> files,
        'sent': final Map<String, Object?> sent,
        'found': final Map<String, Object?> found,
        'published': final List<Object?> published,
        'earlier': final Map<String, Object?> earlier,
      }) {
        _device = device;
        _folderGrant = folder;
        versions.forEach((key, value) {
          if (SaveVersion.fromJson(value) case final v?) _versions[key] = v;
        });
        files.forEach((path, value) {
          if (value case [
            final String key,
            final String hash,
            final int size,
            final int modified,
          ]) {
            _files[path] = _Known(key, hash, size, modified);
          }
        });
        _sent.addAll({
          for (final MapEntry(:key, :value) in sent.entries) key: '$value',
        });
        _found.addAll({
          for (final MapEntry(:key, :value) in found.entries) key: '$value',
        });
        _published = [...published.whereType<String>()];
        earlier.forEach((game, value) {
          if (value is! List) return;
          _earlier[game] = [for (final v in value) ?SaveVersion.fromJson(v)];
        });
      }
    } on Exception {
      // Without the record every save counts as this device's own change, and
      // one that differs from another device's becomes a question, not a loss.
    }
    if (_device.isEmpty) _device = _newId();
  }

  static String _newId() {
    final random = math.Random.secure();
    return [
      for (var i = 0; i < 8; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  Future<void> _store() async {
    await _record.parent.create(recursive: true);
    await writeWhole(
      _record,
      utf8.encode(
        jsonEncode({
          'device': _device,
          'folder': _folderGrant,
          'versions': _versions,
          'files': {
            for (final MapEntry(key: path, value: f) in _files.entries)
              path: [f.key, f.hash, f.size, f.modified],
          },
          'sent': _sent,
          'found': _found,
          'published': _published,
          'earlier': _earlier,
        }),
      ),
    );
  }

  // --- running ---

  Future<void> _last = Future.value();

  /// One job at a time: a sync, a deletion or an answer never overlap.
  Future<T> _queue<T>(Future<T> Function() job) {
    final result = _last.then((_) => job());
    _last = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Timer? _retry;
  int _retries = 0;

  /// Brings this device and the folder up to date, for one [game] or for the
  /// whole library. Never throws: [problem] says what went wrong.
  Future<void> run({String? game}) {
    if (!enabled) return Future.value();
    _retries = 0;
    return _run(game);
  }

  Future<void> _run(String? game) => _queue(() async {
    final choice = folder;
    if (choice == null || _disposed) return;
    _running = true;
    _tell();
    try {
      await _load();
      if (_folderGrant != choice.grant) {
        _folderGrant = choice.grant;
        _sent.clear();
        _found.clear();
        _published = [];
      }
      final complete = await _sync(
        _Inside(open(choice), choice.name == folderName ? '' : '$folderName/'),
        [
          for (final g in _state.games)
            // Only an id made from the game's contents is the same everywhere.
            if ((game == null || g.id == game) && _portable.hasMatch(g.id)) g,
        ],
      );
      _problem = null;
      if (game == null) _lastSync = DateTime.now();
      if (!complete) _again();
    } on Exception catch (e) {
      debugPrint('ezcore: save folder: $e');
      _problem =
          '"${choice.name}" cannot be reached. Your saves are safe on this '
          'device and go there once it is back.';
    } finally {
      _running = false;
      _tell();
    }
  });

  static final _portable = RegExp(r'^imp-[0-9a-f]{64}$');

  /// Another device's save is on its way: look again soon, a few times.
  void _again() {
    _retry?.cancel();
    if (_retries >= 5 || _disposed) return;
    _retries++;
    _retry = Timer(const Duration(seconds: 20), () => _run(null));
  }

  /// False when something of another device has not arrived yet.
  Future<bool> _sync(_Inside folder, List<GameEntry> games) async {
    final names = (await folder.list('devices')).toSet();
    final itself = await _checkIdentity(folder, names);
    final others = <_Device>[];
    var complete = itself;
    for (final name in names) {
      if (!name.endsWith('.json') || name == '$_device.json') continue;
      final device = _Device.parse(await folder.read('devices/$name'));
      device == null ? complete = false : others.add(device);
    }
    for (final game in games) {
      _waiting.remove(game.id);
      final battery = await _batteryPath(game);
      await _look(game, battery);
      // A running game's saves are only sent. What another device has waits.
      if (game.id == playing) continue;
      _asked = null;
      await _restoreMissing(folder, game, battery);
      for (final device in others) {
        try {
          await _merge(folder, game, battery, device);
        } on _StillArriving {
          _waiting.add(game.id);
          complete = false;
        }
      }
      if (_asked case final asked?) {
        _conflicts[game.id] = asked;
      } else if (!_waiting.contains(game.id)) {
        _conflicts.remove(game.id);
      }
      final count = (await _state.saves.list(game.id)).length;
      if (count != game.stateCount) _state.setStateCount(game.id, count);
    }
    // The record first: a stop from here on must not make this device forget
    // which changes it has seen.
    await _store();
    if (itself) await _publish(folder, games);
    if (complete) await _tidy(folder, others);
    await _store();
    return complete;
  }

  /// Takes a new identity when another device writes under this one's. False
  /// while that cannot be told.
  Future<bool> _checkIdentity(_Inside folder, Set<String> names) async {
    if (!names.contains('$_device.json')) return true;
    final list = await folder.read('devices/$_device.json');
    if (list == null) return false;
    if (_published.contains(await _hashOf(list))) return true;
    _device = _newId();
    _published = [];
    // The other device may count different changes under the old identity.
    for (final MapEntry(:key, value: v) in _versions.entries.toList()) {
      if (!v.deleted && !_inFolder(v.hash)) {
        _versions[key] = v.knowing(const {}, changedBy: _device);
      }
    }
    return true;
  }

  bool _inFolder(String hash) =>
      _sent.containsKey(hash) || _found.containsKey(hash);

  // --- files on this device ---

  static String _batteryKey(GameEntry game) => '${game.id}/battery';

  /// Snapshots only fit the core that made them.
  static String _snapshots(GameEntry game) =>
      '${game.id}/snapshot/${game.coreId}/';

  File _file(String path) => File('${_data!.path}/$path');
  File _still(String path) => _file(path.replaceFirst(RegExp(r'bin$'), 'png'));

  /// The path of [game]'s battery save, which the runtime names after the
  /// game's file on this device. Null when that name is not known now.
  Future<String?> _batteryPath(GameEntry game) async {
    var name = game.filePath.split(RegExp(r'[\\/]')).last;
    if (GameArchive.holdsGame(game.filePath, game.extension)) {
      try {
        final inside = (await GameArchive.inspect(game.filePath)).name;
        if (inside == null) return null;
        name = inside;
      } on FileSystemException {
        return null;
      }
    }
    final dot = name.lastIndexOf('.');
    return 'sram/${game.id}/${dot > 0 ? name.substring(0, dot) : name}.srm';
  }

  /// Notes every save of [game] that changed on this device.
  Future<void> _look(GameEntry game, String? battery) async {
    _files.removeWhere(
      (path, f) =>
          f.key.startsWith('${game.id}/') &&
          !_gone.contains(path) &&
          !_file(path).existsSync(),
    );
    if (battery != null) {
      await _lookAt(battery, _batteryKey(game), game.coreId);
    }
    for (final slot in await _state.saves.list(game.id)) {
      if (!_safeSlot(slot.id)) continue;
      await _lookAt(
        '${game.id}/${slot.id}.bin',
        '${_snapshots(game)}${slot.id}',
        game.coreId,
      );
    }
  }

  Future<void> _lookAt(String path, String key, String core) async {
    final file = _file(path);
    if (!file.existsSync()) return;
    final stat = file.statSync();
    final known = _files[path];
    if (known != null && known.matches(stat)) return;
    if (stat.size == 0 || stat.size > _maxSaveBytes) return;
    final bytes = await file.readAsBytes();
    final isBattery = path.endsWith('.srm');
    // A core writes its empty save memory when a new game is only looked at,
    // or when it cannot read the save. That must never stand for a real one.
    if (isBattery && bytes.every((b) => b == bytes.first)) {
      _files.remove(path);
      return;
    }
    final hash = await _hashOf(bytes);
    if (known != null && known.hash == hash) {
      _files[path] = _Known.of(known.key, hash, stat);
      return;
    }
    final before = _versions[key];
    final still = _still(path);
    _versions[key] = SaveVersion(
      hash: hash,
      size: stat.size,
      time: stat.modified,
      core: core,
      seen: before?.seen ?? const {},
      still: !isBattery && still.existsSync()
          ? await _hashOf(await still.readAsBytes())
          : '',
    ).knowing(const {}, changedBy: _device);
    _files[path] = _Known.of(key, hash, stat);
  }

  static Future<String> _hashOf(List<int> bytes) => bytes.length < 1 << 17
      ? Future.value(sha256Hex(bytes))
      : Isolate.run(() => sha256Hex(bytes));

  /// A slot name from another device becomes a file name here.
  static bool _safeSlot(String slot) =>
      slot.length <= 80 &&
      !slot.startsWith('.') &&
      !slot.endsWith('.') &&
      !slot.endsWith(' ') &&
      RegExp(r'^[^\\/:*?"<>|\x00-\x1f\x7f]+$').hasMatch(slot);

  // --- deletions ---

  /// Snapshots the user deleted that are not in the record yet.
  final _gone = <String>{};

  /// The user deleted or renamed a snapshot here, so that name goes away on
  /// the other devices too.
  void removed(String game, String slot) {
    if (_data == null) return;
    final path = '$game/$slot.bin';
    _gone.add(path);
    unawaited(
      _queue(() async {
        await _load();
        final known = _files.remove(path);
        _gone.remove(path);
        final version = known == null ? null : _versions[known.key];
        if (known == null || version == null) return;
        _versions[known.key] = version.deletedBy(_device);
        await _store();
      }),
    );
  }

  // --- what other devices have ---

  /// The save with [hash], or null while it is not all in the folder.
  Future<Uint8List?> _fetch(_Inside folder, String game, String hash) async {
    if (hash.isEmpty) return null;
    if (await _keptBytes(hash) case final kept?) return kept;
    final bytes = await folder.read('$game/$hash.save');
    if (bytes == null || bytes.length > _maxSaveBytes) return null;
    return await _hashOf(bytes) == hash ? bytes : null;
  }

  Future<Uint8List> _need(
    _Inside folder,
    GameEntry game,
    SaveVersion v,
  ) async =>
      await _fetch(folder, game.id, v.hash) ?? (throw const _StillArriving());

  /// Puts back a save whose file is gone, or empty, though nobody deleted it.
  Future<void> _restoreMissing(
    _Inside folder,
    GameEntry game,
    String? battery,
  ) async {
    final changes = <_Change>[];
    for (final MapEntry(:key, value: v) in _versions.entries.toList()) {
      final slot = _slotOf(game, key);
      final path = slot == null ? battery : '${game.id}/$slot.bin';
      if (v.deleted || path == null) continue;
      if (slot == null && key != _batteryKey(game)) continue;
      if (_files.containsKey(path) || _gone.contains(path)) continue;
      if (slot != null && await _guarded(game, slot)) continue;
      final bytes = await _fetch(folder, game.id, v.hash);
      if (bytes == null) continue;
      changes.add(
        _Change(path, key, v, bytes, await _fetch(folder, game.id, v.still)),
      );
    }
    await _commit(game, changes);
  }

  String? _slotOf(GameEntry game, String key) {
    final prefix = _snapshots(game);
    if (!key.startsWith(prefix)) return null;
    final slot = key.substring(prefix.length);
    return _safeSlot(slot) ? slot : null;
  }

  /// Whether a snapshot from elsewhere may not take the name [slot]: it is
  /// pinned here, belongs to another core, or differs from another one only in
  /// capitals and would be the same file on some systems.
  Future<bool> _guarded(GameEntry game, String slot) async {
    final path = '${game.id}/$slot.bin';
    if (_file(path).existsSync() &&
        _files[path]?.key != '${_snapshots(game)}$slot') {
      return true;
    }
    if ((await _state.saves.locked(game.id)).contains(slot)) return true;
    return (await _state.saves.list(
      game.id,
    )).any((s) => s.id != slot && sameNameIgnoringCase(s.id, slot));
  }

  SaveConflict? _asked;

  /// Takes over what [device] has newer for [game]. All of it or nothing: a
  /// new battery save beside an old snapshot would be undone by resuming it.
  Future<void> _merge(
    _Inside folder,
    GameEntry game,
    String? battery,
    _Device device,
  ) async {
    final changes = <_Change>[];
    final copies = <_Copy>[];
    final known = <String, SaveVersion>{};
    final batteryKey = _batteryKey(game);
    final autoKey = '${_snapshots(game)}$_auto';
    final myBattery = _versions[batteryKey];
    var theirBattery = device.versions[batteryKey];
    if (theirBattery != null && theirBattery.deleted) theirBattery = null;
    final (myAuto, theirAuto) = (_versions[autoKey], device.versions[autoKey]);

    final order = _compare(myBattery, theirBattery);
    if (order != _Order.same && order != _Order.mine && battery == null) return;
    switch (order) {
      case _Order.same:
        if (myBattery != null) {
          known[batteryKey] = myBattery.knowing(theirBattery!.seen);
        }
        await _mergeSnapshot(
          folder,
          game,
          _auto,
          device,
          changes,
          copies,
          known,
        );
      case _Order.mine:
        // Their automatic snapshot was made with an older battery save.
        await _mergeSnapshot(
          folder,
          game,
          _auto,
          device,
          changes,
          copies,
          known,
          keepName: true,
        );
      case _Order.theirs:
        changes.add(
          _Change(
            battery!,
            batteryKey,
            theirBattery!.knowing(myBattery?.seen ?? const {}),
            await _need(folder, game, theirBattery),
          ),
        );
        await _takeAuto(folder, game, theirAuto, changes, copies);
      case _Order.apart:
        final bytes = await _need(folder, game, theirBattery!);
        final auto = theirAuto == null || theirAuto.deleted
            ? null
            : await _need(folder, game, theirAuto);
        await _keep(bytes);
        if (auto != null) await _keep(auto);
        for (final path in [battery!, '${game.id}/$_auto.bin']) {
          if (_file(path).existsSync()) {
            await _keep(await _file(path).readAsBytes());
          }
        }
        _asked = SaveConflict(
          game: game,
          mine: myBattery!,
          theirs: theirBattery,
          device: device.name,
          myAuto: myAuto == null || myAuto.deleted ? null : myAuto,
          theirAuto: auto == null ? null : theirAuto,
        );
    }
    for (final key in device.versions.keys) {
      final slot = _slotOf(game, key);
      if (slot == null || slot == _auto) continue;
      await _mergeSnapshot(folder, game, slot, device, changes, copies, known);
    }
    if (!await _commit(game, changes, copies)) return;
    _versions.addAll(known);
    // A question about the save this one replaced is out of date.
    if (order == _Order.theirs) _asked = null;
  }

  /// How two devices' versions of one battery save relate.
  static _Order _compare(SaveVersion? mine, SaveVersion? theirs) {
    if (mine?.hash == theirs?.hash) return _Order.same;
    if (theirs == null) return _Order.mine;
    if (mine == null) return _Order.theirs;
    final newer = mine.follows(theirs), older = theirs.follows(mine);
    if (newer == older) return _Order.apart;
    return newer ? _Order.mine : _Order.theirs;
  }

  /// With [keepName] this device's snapshot, or its absence, stays under the
  /// name [slot] and a newer one of the other device gets a name of its own.
  Future<void> _mergeSnapshot(
    _Inside folder,
    GameEntry game,
    String slot,
    _Device device,
    List<_Change> changes,
    List<_Copy> copies,
    Map<String, SaveVersion> known, {
    bool keepName = false,
  }) async {
    final key = '${_snapshots(game)}$slot';
    final path = '${game.id}/$slot.bin';
    final (mine, theirs) = (_versions[key], device.versions[key]);
    if (theirs == null) return;
    if (mine == null && theirs.deleted) return;
    if (mine != null) {
      final myFollows = mine.follows(theirs);
      final theirFollows = theirs.follows(mine);
      if (mine.hash == theirs.hash) {
        if (!myFollows) known[key] = mine.knowing(theirs.seen);
        return;
      }
      if (myFollows && !theirFollows) return;
      if (theirs.deleted && (keepName || !theirFollows)) {
        // A deletion that did not know of this version, or an older auto.
        known[key] = mine.knowing(
          theirs.seen,
          changedBy: theirFollows ? _device : null,
        );
        return;
      }
      if (theirs.deleted) {
        if ((await _state.saves.locked(game.id)).contains(slot)) {
          known[key] = mine.knowing(theirs.seen, changedBy: _device);
        } else {
          changes.add(_Change(path, key, theirs, null));
        }
        return;
      }
    }
    final bytes = await _need(folder, game, theirs);
    final still = await _fetch(folder, game.id, theirs.still);
    final apart =
        mine != null &&
        !mine.deleted &&
        mine.follows(theirs) == theirs.follows(mine);
    final guarded = await _guarded(game, slot);
    if (guarded && mine != null && !apart) {
      // Pinned: it stays, and the other device keeps its own.
      return;
    } else if (keepName || guarded) {
      copies.add(_Copy(slot, theirs, bytes, still, device.name));
      known[key] =
          mine?.knowing(theirs.seen) ??
          (guarded ? theirs : theirs.deletedBy(_device));
    } else if (apart) {
      // Two devices changed this slot independently. Pick the name winner by
      // content hash so every device converges to the same name, whatever
      // order it merges the others in, and keep the other version as a copy.
      final merged = theirs.knowing(mine.seen);
      if (theirs.hash.compareTo(mine.hash) > 0) {
        if (_file(path).existsSync()) {
          final myStill = _still(path);
          copies.add(
            _Copy(
              slot,
              mine,
              await _file(path).readAsBytes(),
              myStill.existsSync() ? await myStill.readAsBytes() : null,
              _deviceName,
            ),
          );
        }
        changes.add(_Change(path, key, merged, bytes, still));
      } else {
        copies.add(_Copy(slot, theirs, bytes, still, device.name));
        known[key] = mine.knowing(theirs.seen);
      }
    } else {
      changes.add(
        _Change(
          path,
          key,
          theirs.knowing(mine?.seen ?? const {}),
          bytes,
          still,
        ),
      );
    }
  }

  /// Makes [theirs] the automatic snapshot, or leaves none, because the other
  /// device's battery save is taken. This device's stays as a copy.
  Future<void> _takeAuto(
    _Inside folder,
    GameEntry game,
    SaveVersion? theirs,
    List<_Change> changes,
    List<_Copy> copies,
  ) async {
    final key = '${_snapshots(game)}$_auto';
    final path = '${game.id}/$_auto.bin';
    final mine = _versions[key];
    final live = mine != null && !mine.deleted && _file(path).existsSync();
    if (theirs != null && !theirs.deleted) {
      final bytes = await _need(folder, game, theirs);
      final still = await _fetch(folder, game.id, theirs.still);
      if (live && mine.hash != theirs.hash && !theirs.follows(mine)) {
        copies.add(await _autoCopy(game, mine, _deviceName));
      }
      changes.add(
        _Change(
          path,
          key,
          mine == null || theirs.follows(mine)
              ? theirs.knowing(mine?.seen ?? const {})
              : theirs.knowing(mine.seen, changedBy: _device),
          bytes,
          still,
        ),
      );
    } else if (live) {
      copies.add(await _autoCopy(game, mine, _deviceName));
      changes.add(_Change(path, key, mine.deletedBy(_device), null));
    }
  }

  /// The automatic snapshot on this device, to stay under another name.
  Future<_Copy> _autoCopy(GameEntry game, SaveVersion mine, String from) async {
    final path = '${game.id}/$_auto.bin';
    final still = _still(path);
    return _Copy(
      _auto,
      mine,
      await _file(path).readAsBytes(),
      still.existsSync() ? await still.readAsBytes() : null,
      from,
    );
  }

  /// Finds free names for [copies], once every other change is known.
  Future<List<_Change>> _named(
    GameEntry game,
    List<_Copy> copies,
    List<_Change> changes,
  ) async {
    final hashes = {
      for (final MapEntry(key: path, value: f) in _files.entries)
        if (f.key.startsWith('${game.id}/') &&
            !changes.any((c) => c.path == path) &&
            !copies.any((c) => path == '${game.id}/${c.slot}.bin'))
          f.hash,
      for (final c in changes) c.version.hash,
    };
    final names = {
      for (final s in await _state.saves.list(game.id)) s.id.toLowerCase(),
      for (final c in changes) c.slot.toLowerCase(),
    };
    final named = <_Change>[];
    for (final c in copies) {
      if (!hashes.add(c.version.hash)) continue;
      final what = switch (c.slot) {
        _auto => 'Autosave',
        'slot0' => 'Quick save',
        _ when RegExp(r'^slot-\d+$').hasMatch(c.slot) => 'Snapshot',
        _ => c.slot.length > 40 ? c.slot.substring(0, 40).trim() : c.slot,
      };
      var name = '$what from ${c.from}';
      for (var n = 2; !names.add(name.toLowerCase()); n++) {
        name = '$what from ${c.from} $n';
      }
      named.add(
        _Change(
          '${game.id}/$name.bin',
          '${_snapshots(game)}$name',
          SaveVersion(
            hash: c.version.hash,
            size: c.version.size,
            time: c.version.time,
            core: c.version.core,
            seen: {_device: 1},
            still: c.version.still,
          ),
          c.bytes,
          c.still,
        ),
      );
    }
    return named;
  }

  /// Makes [changes] to the saves of [game], and keeps [copies] of snapshots
  /// that lose their name, or does nothing at all: false when its
  /// game runs or one of its files changed since the last look.
  Future<bool> _commit(
    GameEntry game,
    List<_Change> changes, [
    List<_Copy> copies = const [],
  ]) async {
    changes = [...changes, ...await _named(game, copies, changes)];
    if (changes.isEmpty) return true;
    for (final c in changes) {
      final file = _file(c.path);
      if (file.existsSync()) await _keep(await file.readAsBytes());
      if (c.bytes case final bytes?) {
        await file.parent.create(recursive: true);
        await _part(c.path).writeAsBytes(bytes, flush: true);
      }
    }
    // From here on nothing else runs until every file is in place.
    final free =
        playing != game.id &&
        changes.every((c) {
          final file = _file(c.path), known = _files[c.path];
          if (!file.existsSync()) return known == null;
          return known == null || known.matches(file.statSync());
        });
    for (final c in changes) {
      final file = _file(c.path);
      if (!free) {
        if (c.bytes != null) _part(c.path).deleteSync();
        continue;
      }
      if (c.bytes == null) {
        if (file.existsSync()) file.deleteSync();
        _files.remove(c.path);
      } else {
        if (c.path.endsWith('.srm')) {
          _setAsideUnpacked(file, game.id);
          final before = _versions[c.key];
          if (before != null && before.hash == _files[c.path]?.hash) {
            _remember(game.id, before, instead: c.version);
          }
        }
        _part(c.path).renameSync(file.path);
        try {
          file.setLastModifiedSync(c.version.time);
        } on FileSystemException {
          // Only the date it shows.
        }
        _files[c.path] = _Known.of(c.key, c.version.hash, file.statSync());
      }
      _versions[c.key] = c.version;
      if (!c.path.endsWith('.bin')) continue;
      final still = _still(c.path);
      if (still.existsSync()) still.deleteSync();
      if (c.still case final png?) still.writeAsBytesSync(png);
    }
    if (free) await _store();
    return free;
  }

  void _remember(
    String game,
    SaveVersion version, {
    required SaveVersion instead,
  }) {
    _earlier[game] = [
      if (version.hash != instead.hash) version,
      for (final v in _earlier[game] ?? const <SaveVersion>[])
        if (v.hash != version.hash && v.hash != instead.hash) v,
    ].take(10).toList();
  }

  File _part(String path) => _file('$path.part');

  /// Some cores keep a folder of files, which the runtime packs into the
  /// battery save and unpacks only where no file is. The old folder has to go
  /// for the new save to count.
  void _setAsideUnpacked(File battery, String game) {
    final unpacked = Directory(
      battery.path.substring(0, battery.path.length - '.srm'.length),
    );
    if (!unpacked.existsSync()) return;
    _kept.createSync(recursive: true);
    unpacked.renameSync(
      '${_kept.path}/$game-${DateTime.now().microsecondsSinceEpoch}',
    );
  }

  /// Keeps a copy of a save that is about to be replaced.
  Future<void> _keep(Uint8List bytes) async {
    final file = File('${_kept.path}/${await _hashOf(bytes)}');
    if (file.existsSync()) {
      // Its two months start again.
      return file.setLastModified(DateTime.now());
    }
    await _kept.create(recursive: true);
    await writeWhole(file, bytes);
  }

  Future<Uint8List?> _keptBytes(String hash) async {
    final file = File('${_kept.path}/$hash');
    if (!file.existsSync()) return null;
    final bytes = await file.readAsBytes();
    return await _hashOf(bytes) == hash ? bytes : null;
  }

  // --- the user's answer ---

  /// Makes one of the two battery saves of [conflict] the save, here and on
  /// the other devices. The other one stays in `sync/kept`, so the answer can
  /// be taken back, and its automatic snapshot stays as a copy. False when it
  /// cannot be done now.
  Future<bool> choose(
    SaveConflict conflict, {
    required bool theirs,
  }) => _queue(() async {
    final game = conflict.game;
    final battery = await _batteryPath(game);
    if (battery == null || playing == game.id) return false;
    await _load();
    await _look(game, battery);
    final key = _batteryKey(game), autoKey = '${_snapshots(game)}$_auto';
    final now = _versions[key];
    // Played again since the question was asked: it has to be asked anew.
    if (now == null ||
        now.hash != conflict.mine.hash && now.hash != conflict.theirs.hash) {
      return false;
    }
    SaveVersion settled(SaveVersion v, List<SaveVersion?> of) =>
        [for (final o in of) ?o]
            .fold(v, (v, o) => v.knowing(o.seen))
            .knowing(const {}, changedBy: _device);
    final (save, auto) = theirs
        ? (conflict.theirs, conflict.theirAuto)
        : (conflict.mine, conflict.myAuto);
    final bytes = await _keptBytes(save.hash);
    final autoBytes = auto == null ? null : await _keptBytes(auto.hash);
    if (bytes == null || auto != null && autoBytes == null) return false;
    final both = [conflict.mine, conflict.theirs, now];
    final changes = [_Change(battery, key, settled(save, both), bytes)];
    final copies = <_Copy>[];

    final path = '${game.id}/$_auto.bin';
    final there = _versions[autoKey];
    final live = there != null && _file(path).existsSync();
    final autos = [conflict.myAuto, conflict.theirAuto, there];
    if (live && there.hash != auto?.hash) {
      final from = there.hash == conflict.theirAuto?.hash
          ? conflict.device
          : _deviceName;
      copies.add(await _autoCopy(game, there, from));
    }
    // The other answer's snapshot when it is not the one on this device.
    final other = theirs ? conflict.myAuto : conflict.theirAuto;
    if (other != null && other.hash != there?.hash) {
      final otherBytes = await _keptBytes(other.hash);
      if (otherBytes != null) {
        copies.add(
          _Copy(
            _auto,
            other,
            otherBytes,
            null,
            theirs ? _deviceName : conflict.device,
          ),
        );
      }
    }
    if (auto != null) {
      final still = _still(path);
      changes.add(
        _Change(
          path,
          autoKey,
          settled(auto, autos),
          autoBytes,
          there?.hash == auto.hash && still.existsSync()
              ? await still.readAsBytes()
              : null,
        ),
      );
    } else if (live) {
      changes.add(
        _Change(path, autoKey, settled(there, autos).deletedBy(_device), null),
      );
    }
    if (!await _commit(game, changes, copies)) return false;
    _remember(game.id, theirs ? conflict.mine : conflict.theirs, instead: save);
    await _store();
    _conflicts.remove(game.id);
    _state.setStateCount(game.id, (await _state.saves.list(game.id)).length);
    _tell();
    return true;
  });

  /// Battery saves of [game] that were replaced by another device's, or not
  /// chosen, in the last two months.
  List<SaveVersion> earlier(String game) => [
    for (final v in _earlier[game] ?? const <SaveVersion>[])
      if (File('${_kept.path}/${v.hash}').existsSync()) v,
  ];

  /// Makes an earlier save the save again. The one it replaces becomes an
  /// earlier save. False when it cannot be done now.
  Future<bool> bringBack(GameEntry game, SaveVersion version) =>
      _queue(() async {
        final battery = await _batteryPath(game);
        final bytes = await _keptBytes(version.hash);
        if (battery == null || bytes == null) return false;
        await _look(game, battery);
        final key = _batteryKey(game), autoKey = '${_snapshots(game)}$_auto';
        final (now, auto) = (_versions[key], _versions[autoKey]);
        final changes = [
          _Change(
            battery,
            key,
            version.knowing(now?.seen ?? const {}, changedBy: _device),
            bytes,
          ),
        ];
        final copies = <_Copy>[];
        // Resuming would bring back the save it was made with.
        final path = '${game.id}/$_auto.bin';
        if (auto != null && _files.containsKey(path)) {
          copies.add(await _autoCopy(game, auto, _deviceName));
          changes.add(_Change(path, autoKey, auto.deletedBy(_device), null));
        }
        if (!await _commit(game, changes, copies)) return false;
        _tell();
        return true;
      });

  // --- the folder ---

  Future<void> _publish(_Inside folder, List<GameEntry> games) async {
    for (final game in games) {
      final files = [
        for (final MapEntry(key: path, value: f) in _files.entries)
          if (f.key.startsWith('${game.id}/')) (path, f),
      ];
      if (files.isEmpty) continue;
      // Someone may have cleared the folder up by hand.
      final there = (await folder.list(game.id)).toSet();
      bool lost(String hash, String of) =>
          of == game.id && !there.contains('$hash.save');
      _sent.removeWhere(lost);
      _found.removeWhere(lost);
      for (final (path, known) in files) {
        final version = _versions[known.key];
        if (version == null || version.hash != known.hash) continue;
        await _send(folder, game.id, version.hash, _file(path), there);
        if (version.still.isNotEmpty) {
          await _send(folder, game.id, version.still, _still(path), there);
        }
      }
    }
    final list = utf8.encode(
      jsonEncode({
        'format': 1,
        'device': _deviceName,
        'versions': {
          for (final MapEntry(:key, value: v) in _versions.entries)
            // Only what is really there: a save comes first, the list after.
            if (v.deleted || _inFolder(v.hash)) key: v,
        },
      }),
    );
    final hash = await _hashOf(list);
    final path = 'devices/$_device.json';
    final names = await folder.list('devices');
    if (listEquals(_published, [hash]) && names.contains('$_device.json')) {
      return;
    }
    // Noted before it is written, so a stop between the two is not mistaken
    // for another device.
    _published = [..._published, hash];
    await _store();
    await folder.write(path, list);
    _published = [hash];
  }

  Future<void> _send(
    _Inside folder,
    String game,
    String hash,
    File file,
    Set<String> there,
  ) async {
    if (_inFolder(hash)) return;
    final path = '$game/$hash.save';
    if (there.contains('$hash.save')) {
      final bytes = await folder.read(path);
      if (bytes != null && await _hashOf(bytes) == hash) {
        _found[hash] = game;
        return;
      }
    }
    if (!file.existsSync()) return;
    final bytes = await file.readAsBytes();
    if (await _hashOf(bytes) != hash) return; // changed since; next time
    await folder.write(path, bytes);
    // Other devices are only told of what can be read back.
    final back = await folder.read(path);
    if (back == null || await _hashOf(back) != hash) {
      throw FileSystemException('The save did not arrive', path);
    }
    _sent[hash] = game;
  }

  /// Deletes the saves this device put in the folder that no device has any
  /// more, and the copies it kept for two months.
  Future<void> _tidy(_Inside folder, List<_Device> others) async {
    final used = {
      for (final versions in [_versions, for (final d in others) d.versions])
        for (final v in versions.values) ...[v.hash, v.still],
    };
    for (final MapEntry(key: hash, value: game) in _sent.entries.toList()) {
      if (used.contains(hash)) continue;
      await folder.delete('$game/$hash.save');
      _sent.remove(hash);
    }
    if (!_kept.existsSync()) return;
    final asked = {
      for (final c in _conflicts.values)
        for (final v in [c.mine, c.theirs, c.myAuto, c.theirAuto]) ?v?.hash,
    };
    final limit = DateTime.now().subtract(const Duration(days: 60));
    for (final e in _kept.listSync()) {
      final name = e.path.split(RegExp(r'[\\/]')).last;
      if (!asked.contains(name) && e.statSync().modified.isBefore(limit)) {
        e.deleteSync(recursive: true);
      }
    }
  }

  static final String _deviceName = switch (Platform.operatingSystem) {
    'ios' => 'iPhone or iPad',
    'android' => 'Android',
    'macos' => 'Mac',
    'windows' => 'Windows',
    _ => 'Linux',
  };
}

enum _Order { same, mine, theirs, apart }

class _StillArriving implements Exception {
  const _StillArriving();
}

/// A save file on this device as it was at the last look.
class _Known {
  const _Known(this.key, this.hash, this.size, this.modified);
  _Known.of(this.key, this.hash, FileStat stat)
    : size = stat.size,
      modified = stat.modified.microsecondsSinceEpoch;

  final String key;
  final String hash;
  final int size;
  final int modified;

  bool matches(FileStat stat) =>
      stat.size == size && stat.modified.microsecondsSinceEpoch == modified;
}

/// A save to put in place, or to delete when [bytes] is null.
class _Change {
  const _Change(this.path, this.key, this.version, this.bytes, [this.still]);

  final String path;
  final String key;
  final SaveVersion version;
  final Uint8List? bytes;
  final Uint8List? still;

  String get slot => path.split('/').last.replaceFirst(RegExp(r'\.bin$'), '');
}

/// A snapshot that gives up its name and stays under a new one: "Autosave from
/// Mac".
class _Copy {
  const _Copy(this.slot, this.version, this.bytes, this.still, this.from);

  final String slot;
  final SaveVersion version;
  final Uint8List bytes;
  final Uint8List? still;
  final String from;
}

/// The part of the chosen folder that belongs to ezCORE.
class _Inside {
  _Inside(this._folder, this._prefix);
  final SaveFolder _folder;
  final String _prefix;

  Future<List<String>> list(String path) => _folder.list('$_prefix$path');
  Future<Uint8List?> read(String path) => _folder.read('$_prefix$path');
  Future<void> write(String path, Uint8List bytes) =>
      _folder.write('$_prefix$path', bytes);
  Future<void> delete(String path) => _folder.delete('$_prefix$path');
}

/// What another device's list says.
class _Device {
  const _Device(this.name, this.versions);
  final String name;
  final Map<String, SaveVersion> versions;

  /// Null when the list is damaged or not all there.
  static _Device? parse(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      if (jsonDecode(utf8.decode(bytes)) case {
        'format': 1,
        'device': final String name,
        'versions': final Map<String, Object?> versions,
      }) {
        final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9 ]'), '').trim();
        return _Device(
          safe.isEmpty
              ? 'another device'
              : safe.substring(0, math.min(24, safe.length)),
          {
            for (final MapEntry(:key, :value) in versions.entries)
              key: ?SaveVersion.fromJson(value),
          },
        );
      }
    } on FormatException {
      // Half a list: the null says so.
    }
    return null;
  }
}
