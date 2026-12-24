// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';
import 'dart:typed_data';

import '../services/save_folder.dart' show writeWhole;

/// Where snapshots are kept. The runtime produces opaque state bytes;
/// providers store them.
abstract class SaveSyncProvider {
  String get id;

  Future<List<SaveSlot>> list(String gameId);
  Future<Uint8List?> download(String gameId, String slot);
  Future<void> upload(String gameId, String slot, Uint8List bytes);
  Future<void> remove(String gameId, String slot);

  /// The still captured when [slot] was saved, as PNG bytes, or null when the
  /// provider keeps none. The player draws the striped placeholder then.
  Future<Uint8List?> thumbnail(String gameId, String slot) async => null;

  /// Stores [png] beside [slot]. Providers that keep no stills accept and
  /// ignore it, so a save never depends on the picture.
  Future<void> putThumbnail(String gameId, String slot, Uint8List png) async {}

  /// Slots the player pinned, per game: they are never overwritten by a save
  /// and never dropped by cleanup. Providers that keep no marks return none.
  Future<Set<String>> locked(String gameId) async => const {};

  /// Pins or unpins [slot].
  Future<void> setLocked(String gameId, String slot, bool locked) async {}

  /// Gives [slot] the name [to], keeping its bytes and its still. Returns the
  /// new slot id, or null when the provider keeps no names, the name is taken,
  /// or [checkSnapshotName] refuses it. A name is a slot id, so it must not
  /// collide with another one.
  Future<String?> rename(String gameId, String slot, String to) async => null;
}

/// What is wrong with [name] as a snapshot's name, or null when nothing is.
///
/// A name becomes a file name on every target, so it must be one everywhere:
/// no path separators, no "..", none of the characters Windows refuses
/// (`: * ? " < > |` and control characters), no trailing dot or space (Windows
/// drops them), no reserved Windows device name (CON, NUL, COM1...), at most
/// [maxSnapshotNameLength] characters, and not one of the app's own slot names
/// (`auto`, `crash-safe`, `slot0`, `slot 1`, battery save names), which a save
/// or the core itself writes.
const int maxSnapshotNameLength = 48;

final _reservedDeviceNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  for (var i = 1; i <= 9; i++) ...['COM$i', 'LPT$i'],
};

/// The app's own slots: ids the player writes, the core's save files, and the
/// numbered slots.
final _ownSlotNames = RegExp(
  r'^(auto|autosave|crash-safe|crash(?:-\d+)?|slot0|slot-?\d+|slot \d+|battery|sav|srm|eeprom|flash|nvram)$',
  caseSensitive: false,
);

String? checkSnapshotName(String name) {
  // A trailing space or dot is refused as typed, before any trimming, because
  // Windows silently drops both from a file name.
  if (name.endsWith('.') || name.endsWith(' ')) {
    return 'A name cannot end with a dot or a space';
  }
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'Give the snapshot a name';
  if (trimmed.length > maxSnapshotNameLength) {
    return 'Keep the name under $maxSnapshotNameLength characters';
  }
  if (trimmed == '.' || trimmed.contains('..')) {
    return 'A name cannot be "." or contain ".."';
  }
  if (RegExp(r'[/\\]').hasMatch(trimmed)) {
    return 'A name cannot contain / or \\';
  }
  // The characters Windows refuses, and control characters everywhere.
  if (RegExp(r'[:*?"<>|]').hasMatch(trimmed) ||
      trimmed.codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
    return 'A name cannot contain : * ? " < > | or control characters';
  }
  if (trimmed.endsWith('.') || trimmed.endsWith(' ')) {
    return 'A name cannot end with a dot or a space';
  }
  final stem = trimmed.split('.').first.trim().toUpperCase();
  if (_reservedDeviceNames.contains(stem)) {
    return '"$stem" is a reserved name on Windows';
  }
  if (_ownSlotNames.hasMatch(trimmed)) {
    return 'That name belongs to the app\'s own slots; choose another';
  }
  // Two names that differ only in case are one file on macOS and Windows.
  return null;
}

/// Whether two names would be the same file on a target that ignores case.
bool sameNameIgnoringCase(String a, String b) =>
    a.trim().toLowerCase() == b.trim().toLowerCase();

class SaveSlot {
  const SaveSlot({
    required this.id,
    required this.modified,
    required this.size,
  });

  final String id;
  final DateTime modified;
  final int size;
}

/// Ephemeral default: in-memory map. Tests and sessions without storage.
class MemorySaveSyncProvider extends SaveSyncProvider {
  @override
  String get id => 'memory';

  final Map<String, Map<String, _Entry>> _vault = {};

  @override
  Future<List<SaveSlot>> list(String gameId) async {
    final games = _vault[gameId] ?? {};
    return games.entries
        .map(
          (e) => SaveSlot(
            id: e.key,
            modified: e.value.modified,
            size: e.value.bytes.length,
          ),
        )
        .toList();
  }

  @override
  Future<Uint8List?> download(String gameId, String slot) async =>
      _vault[gameId]?[slot]?.bytes;

  @override
  Future<void> upload(String gameId, String slot, Uint8List bytes) async {
    _vault.putIfAbsent(gameId, () => {})[slot] = _Entry(bytes, DateTime.now());
  }

  @override
  Future<void> remove(String gameId, String slot) async {
    _vault[gameId]?.remove(slot);
  }
}

class _Entry {
  _Entry(this.bytes, this.modified);
  final Uint8List bytes;
  final DateTime modified;
}

/// On-disk vault: `<root>/<gameId>/<slot>.bin`. No cloud, no account,
/// no network — the baseline every future provider must beat.
class LocalSaveSyncProvider extends SaveSyncProvider {
  LocalSaveSyncProvider(this.root);
  final Directory root;

  /// Told of every slot the user deletes or gives another name, before its
  /// file goes.
  void Function(String gameId, String slot)? onRemoved;

  @override
  String get id => 'local';

  File _file(String gameId, String slot) =>
      File('${root.path}/$gameId/$slot.bin');

  @override
  Future<List<SaveSlot>> list(String gameId) async {
    final dir = Directory('${root.path}/$gameId');
    if (!dir.existsSync()) return [];
    final out = <SaveSlot>[];
    for (final entity in dir.listSync()) {
      if (entity is File && entity.path.endsWith('.bin')) {
        final stat = entity.statSync();
        out.add(
          SaveSlot(
            id: entity.uri.pathSegments.last.replaceAll('.bin', ''),
            modified: stat.modified,
            size: stat.size,
          ),
        );
      }
    }
    return out;
  }

  @override
  Future<Uint8List?> download(String gameId, String slot) async {
    final file = _file(gameId, slot);
    if (!file.existsSync()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> upload(String gameId, String slot, Uint8List bytes) async {
    final file = _file(gameId, slot);
    file.parent.createSync(recursive: true);
    await writeWhole(file, bytes);
  }

  @override
  Future<void> remove(String gameId, String slot) async {
    final file = _file(gameId, slot);
    if (file.existsSync()) {
      onRemoved?.call(gameId, slot);
      file.deleteSync();
    }
    final still = _still(gameId, slot);
    if (still.existsSync()) await still.delete();
  }

  /// `<root>/<gameId>/<slot>.png`. A different extension on purpose:
  /// [list] reads every `.bin`, so a still never surfaces as a slot.
  File _still(String gameId, String slot) =>
      File('${root.path}/$gameId/$slot.png');

  @override
  Future<Uint8List?> thumbnail(String gameId, String slot) async {
    final file = _still(gameId, slot);
    if (!file.existsSync()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> putThumbnail(String gameId, String slot, Uint8List png) async {
    final file = _still(gameId, slot);
    file.parent.createSync(recursive: true);
    await writeWhole(file, png);
  }

  /// `<root>/<gameId>/<slot>.locked`: an empty file marks a pinned slot, so a
  /// lock survives a restart and never shows up in [list], which reads only
  /// `.bin` files.
  File _lockFile(String gameId, String slot) =>
      File('${root.path}/$gameId/$slot.locked');

  @override
  Future<Set<String>> locked(String gameId) async {
    final dir = Directory('${root.path}/$gameId');
    if (!dir.existsSync()) return const {};
    return {
      for (final entity in dir.listSync())
        if (entity is File && entity.path.endsWith('.locked'))
          entity.uri.pathSegments.last.replaceAll('.locked', ''),
    };
  }

  @override
  Future<void> setLocked(String gameId, String slot, bool locked) async {
    final file = _lockFile(gameId, slot);
    if (locked) {
      file.parent.createSync(recursive: true);
      await file.writeAsString('', flush: true);
    } else if (file.existsSync()) {
      await file.delete();
    }
  }

  /// Renames a slot by moving its file: the bytes stay, the id (the name) is
  /// the file's own name. A name already in use is refused, never merged.
  @override
  Future<String?> rename(String gameId, String slot, String to) async {
    final name = to.trim();
    // The one gate every rename passes, whatever asked for it: a name that is
    // not safe as a file name on every target never reaches the disk.
    if (checkSnapshotName(to) != null) return null;
    if (name == slot) return slot;
    final from = _file(gameId, slot);
    if (!from.existsSync()) return null;
    // Two names that differ only in case are one file on macOS and Windows,
    // so a slot is refused if any other slot has the same name in any case.
    for (final other in await list(gameId)) {
      if (other.id != slot && sameNameIgnoringCase(other.id, name)) {
        return null;
      }
    }
    final dest = _file(gameId, name);
    if (dest.existsSync()) return null;
    onRemoved?.call(gameId, slot);
    from.renameSync(dest.path);
    final still = _still(gameId, slot);
    if (still.existsSync()) {
      await still.rename(_still(gameId, name).path);
    }
    final lock = _lockFile(gameId, slot);
    if (lock.existsSync()) {
      await lock.rename(_lockFile(gameId, name).path);
    }
    return name;
  }
}
