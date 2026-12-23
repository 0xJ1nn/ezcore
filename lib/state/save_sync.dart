// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';
import 'dart:typed_data';

/// Save/sync seam. The runtime produces opaque state bytes; providers move
/// them. Local vault today — iCloud / OneDrive / account sync plug in here
/// tomorrow without touching cores, the player, or the library.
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
  /// new slot id, or null when the provider keeps no names or the name is
  /// taken. A name is a slot id, so it must not collide with another one.
  Future<String?> rename(String gameId, String slot, String to) async => null;
}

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
    await file.writeAsBytes(bytes, flush: true);
  }

  @override
  Future<void> remove(String gameId, String slot) async {
    final file = _file(gameId, slot);
    if (file.existsSync()) await file.delete();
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
    await file.writeAsBytes(png, flush: true);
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
    if (name.isEmpty || name == slot) return name.isEmpty ? null : slot;
    final from = _file(gameId, slot);
    final dest = _file(gameId, name);
    if (!from.existsSync() || dest.existsSync()) return null;
    await from.rename(dest.path);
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
