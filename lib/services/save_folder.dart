// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

/// A folder the user chose for their saves: a plain folder on Windows and
/// Linux, or one that Android, iOS and macOS hand out through their own
/// document system. Paths inside it use `/`.
///
/// Every method throws when the folder cannot be reached, so a folder that is
/// away for a moment is never mistaken for an empty one.
abstract class SaveFolder {
  /// The names of the files and folders in [path]; none when it is not there.
  Future<List<String>> list(String path);

  /// Null when the file is not there.
  Future<Uint8List?> read(String path);

  Future<void> write(String path, Uint8List bytes);

  Future<void> delete(String path);
}

/// What the app remembers of a chosen folder: [grant] opens it again, [name]
/// is what the user knows it by.
typedef SaveFolderChoice = ({String grant, String name});

const _channel = MethodChannel('ezcore/savefolder');

bool get _byChannel => Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

/// Opens the folder a [choice] stands for.
SaveFolder openSaveFolder(SaveFolderChoice choice) => _byChannel
    ? ChannelSaveFolder(choice.grant)
    : DirectorySaveFolder(choice.grant);

/// Asks the user for a folder. Null when they cancel.
Future<SaveFolderChoice?> pickSaveFolder() async {
  if (_byChannel) {
    final picked = await _channel.invokeMapMethod<String, String>('pick');
    final grant = picked?['grant'] ?? '';
    if (grant.isEmpty) return null;
    return (grant: grant, name: picked?['name'] ?? 'Your folder');
  }
  final path = await getDirectoryPath(confirmButtonText: 'Use this folder');
  if (path == null || path.isEmpty) return null;
  return (
    grant: path,
    name: path
        .split(RegExp(r'[\\/]'))
        .lastWhere((p) => p.isNotEmpty, orElse: () => path),
  );
}

/// A folder on a computer, synced by whatever program looks after it.
class DirectorySaveFolder implements SaveFolder {
  DirectorySaveFolder(this.root);

  final String root;

  /// The folder is never made again: an unplugged drive must not turn into an
  /// empty folder of the same name.
  String _inside(String path) => Directory(root).existsSync()
      ? '$root/$path'
      : throw FileSystemException('The folder is not there', root);

  @override
  Future<List<String>> list(String path) async {
    final dir = Directory(_inside(path));
    if (!dir.existsSync()) return const [];
    return [
      await for (final e in dir.list(followLinks: false))
        e.path.split(RegExp(r'[\\/]')).last,
    ];
  }

  @override
  Future<Uint8List?> read(String path) async {
    final file = File(_inside(path));
    return file.existsSync() ? await file.readAsBytes() : null;
  }

  @override
  Future<void> write(String path, Uint8List bytes) async {
    final file = File(_inside(path));
    await file.parent.create(recursive: true);
    await writeWhole(file, bytes);
  }

  @override
  Future<void> delete(String path) async {
    final file = File(_inside(path));
    if (file.existsSync()) await file.delete();
  }
}

/// A folder behind the document system of Android, iOS or macOS.
class ChannelSaveFolder implements SaveFolder {
  ChannelSaveFolder(this.grant, {this.channel = _channel});

  final String grant;
  final MethodChannel channel;

  Map<String, Object> _at(String path) => {'grant': grant, 'path': path};

  @override
  Future<List<String>> list(String path) async =>
      await channel.invokeListMethod<String>('list', _at(path)) ?? const [];

  @override
  Future<Uint8List?> read(String path) =>
      channel.invokeMethod<Uint8List>('read', _at(path));

  @override
  Future<void> write(String path, Uint8List bytes) =>
      channel.invokeMethod<void>('write', {..._at(path), 'bytes': bytes});

  @override
  Future<void> delete(String path) =>
      channel.invokeMethod<void>('delete', _at(path));
}

/// Replaces [file] in one step: a crash leaves the old contents or the new
/// ones, never half of either.
Future<void> writeWhole(File file, List<int> bytes) async {
  final part = File('${file.path}.part');
  await part.writeAsBytes(bytes, flush: true);
  await part.rename(file.path);
}
