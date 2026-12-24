// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// A list of games the user made, beside Favorites.
///
/// It keeps the id of a game that was removed from the library, so adding the
/// game back, or undoing the removal, finds it in its lists again.
class GameCollection {
  const GameCollection({
    required this.id,
    required this.name,
    this.gameIds = const [],
  });

  final String id;
  final String name;
  final List<String> gameIds;

  static const maxNameLength = 40;

  bool contains(String gameId) => gameIds.contains(gameId);

  GameCollection copyWith({String? name, List<String>? gameIds}) =>
      GameCollection(
        id: id,
        name: name ?? this.name,
        gameIds: gameIds ?? this.gameIds,
      );

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'games': gameIds};

  /// Null for an entry that is not a collection.
  static GameCollection? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], name = json['name'], games = json['games'];
    if (id is! String || name is! String) return null;
    return GameCollection(
      id: id,
      name: name,
      gameIds: [
        if (games is List)
          for (final g in games)
            if (g is String) g,
      ],
    );
  }
}
