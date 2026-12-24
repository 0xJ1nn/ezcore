// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// One version of a battery save or a snapshot.
///
/// [seen] counts the changes each device made to it. A version that has seen
/// every change of another one follows it; two that each miss a change of the
/// other were made apart. Clocks are never compared, since they differ between
/// devices: [time] is only shown.
@immutable
class SaveVersion {
  const SaveVersion({
    required this.hash,
    required this.size,
    required this.time,
    required this.core,
    required this.seen,
    this.still = '',
    this.deleted = false,
  });

  final String hash;
  final int size;
  final DateTime time;

  /// The core that wrote it.
  final String core;
  final Map<String, int> seen;

  /// The picture that belongs to a snapshot, by hash.
  final String still;
  final bool deleted;

  bool follows(SaveVersion other) =>
      other.seen.entries.every((e) => (seen[e.key] ?? 0) >= e.value);

  /// This version, knowing of [others] too. With [changedBy] it also counts
  /// as a new change of that device.
  SaveVersion knowing(Map<String, int> others, {String? changedBy}) {
    final next = {...seen};
    others.forEach((k, v) => next[k] = math.max(next[k] ?? 0, v));
    if (changedBy != null) next[changedBy] = (next[changedBy] ?? 0) + 1;
    return SaveVersion(
      hash: hash,
      size: size,
      time: time,
      core: core,
      seen: next,
      still: still,
      deleted: deleted,
    );
  }

  SaveVersion deletedBy(String device) => SaveVersion(
    hash: '',
    size: 0,
    time: DateTime.now(),
    core: core,
    seen: {...seen, device: (seen[device] ?? 0) + 1},
    deleted: true,
  );

  Map<String, Object> toJson() => {
    'hash': hash,
    'size': size,
    'time': time.toUtc().toIso8601String(),
    'core': core,
    'seen': seen,
    if (still.isNotEmpty) 'still': still,
    if (deleted) 'deleted': true,
  };

  static final _hash = RegExp(r'^[0-9a-f]{64}$');

  /// Null for anything that is not a version, since other devices, and other
  /// programs, write to the folder.
  static SaveVersion? fromJson(Object? json) {
    if (json is! Map) return null;
    final seen = <String, int>{
      if (json['seen'] case final Map<Object?, Object?> m)
        for (final MapEntry(:key, :value) in m.entries)
          if (key is String && value is int && value > 0) key: value,
    };
    final hash = json['hash'], still = json['still'];
    final deleted = json['deleted'] == true;
    if (seen.isEmpty) return null;
    if (!deleted && (hash is! String || !_hash.hasMatch(hash))) return null;
    return SaveVersion(
      hash: deleted ? '' : hash as String,
      size: json['size'] is int ? json['size'] as int : 0,
      time: DateTime.tryParse('${json['time']}')?.toLocal() ?? DateTime(1970),
      core: json['core'] is String ? json['core'] as String : '',
      seen: seen,
      still: still is String && _hash.hasMatch(still) ? still : '',
      deleted: deleted,
    );
  }
}
