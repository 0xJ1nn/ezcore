// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cover_art.dart' show coverRevision;
import 'game_art.dart';
import 'game_catalog.dart';

/// Outcome of an explicit art lookup. Callers may ignore it; nothing is shown
/// to the user on failure.
enum ArtFetchOutcome {
  /// The opt-in setting is off — no request was made.
  disabled,

  /// A valid image was written to the local cache.
  saved,

  /// There is no cover for this game.
  missing,

  /// The lookup failed for any reason and was silently ignored.
  failed,
}

/// Where the libretro project keeps the cover of [request]. Its file names
/// have an underscore for each character some disks refuse.
Uri defaultThumbnailUri(GameArtRequest request) {
  final system = catalogNames[request.system] ?? request.system;
  final name = request.catalogName.replaceAll(RegExp(r'[&*/:`<>?\\|"]'), '_');
  return Uri.https(
    'raw.githubusercontent.com',
    '/libretro-thumbnails/${system.replaceAll(' ', '_')}/master/'
        'Named_Boxarts/$name.png',
  );
}

/// The file [bytes] point to when a cover is only a link to another one, as
/// several releases of a game share a cover. Null for a cover itself.
String? _linkedCover(List<int> bytes) {
  if (bytes.length > 512) return null;
  final text = utf8.decode(bytes, allowMalformed: true).trim();
  return text.endsWith('.png') && !text.contains('/') ? text : null;
}

/// Fetches [uri] and returns its bytes, enforcing a hard [deadline] and a
/// [maxBytes] cap. Overridable in tests.
typedef ArtBytesFetcher =
    Future<List<int>> Function(Uri uri, Duration deadline, int maxBytes);

/// The server answered that it has no such file.
class NotOnServer implements Exception {}

/// Default [ArtBytesFetcher] using the platform HTTP client.
Future<List<int>> httpBytes(Uri uri, Duration deadline, int maxBytes) async {
  final client = HttpClient()..connectionTimeout = deadline;
  try {
    final req = await client.getUrl(uri).timeout(deadline);
    final response = await req.close().timeout(deadline);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      if (response.statusCode == HttpStatus.notFound) throw NotOnServer();
      throw StateError('HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(deadline)) {
      bytes.add(chunk);
      if (bytes.length > maxBytes) throw StateError('Response too large');
    }
    return bytes.takeBytes();
  } finally {
    client.close();
  }
}

/// Fetches box art for a single library game into the local-only cache.
///
/// This lookup is **strictly opt-in**: it never runs unless the user has
/// enabled the art-lookup setting, and the resolver itself never touches the
/// network. The only datum sent is the official name of a game that was found in
/// a public list (and its system) as the request path — no file names, paths,
/// hashes, identifiers or analytics leave the device, and a game without an
/// official name is never asked for.
///
/// The libretro project's cover collection is credited for the artwork: it is freely
/// available but is **not** public domain, and the images originate with each
/// game's developers, publishers and the project's contributors. ezCORE
/// neither owns nor redistributes it. A fetched image is written only to the
/// user's own cache under the local data directory, is never bundled,
/// uploaded or shared, and the user can purge it at any time. If anything
/// fails — setting off, timeout, limit exceeded, bad bytes, no network — the
/// lookup gives up silently and the procedural cover is shown instead.
Future<ArtFetchOutcome> fetchArtFor(
  GameArtRequest request, {
  GameArtResolver? resolver,
  ArtBytesFetcher? fetchBytes,
  Uri Function(GameArtRequest)? uriFor,
  Duration? timeout,
  int? maxBytes,
}) async {
  final art = resolver ?? GameArtResolver.shared;
  if (!art.lookupEnabled) return ArtFetchOutcome.disabled;
  if (request.catalogName.isEmpty) return ArtFetchOutcome.missing;

  final limit = maxBytes ?? 4 * 1024 * 1024;
  final deadline = timeout ?? const Duration(seconds: 6);
  final uri = (uriFor ?? defaultThumbnailUri)(request);
  if (!uri.hasScheme) return ArtFetchOutcome.failed;

  try {
    final fetch = fetchBytes ?? httpBytes;
    var bytes = await fetch(uri, deadline, limit);
    if (_linkedCover(bytes) case final other?) {
      bytes = await fetch(
        uri.replace(pathSegments: [...uri.pathSegments]..last = other),
        deadline,
        limit,
      );
    }
    if (bytes.isEmpty || !isImageBytes(bytes)) return ArtFetchOutcome.failed;

    final target = File(art.cachePath(request));
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(target.path);
    coverRevision.value++;
    return ArtFetchOutcome.saved;
  } on NotOnServer {
    return ArtFetchOutcome.missing;
  } catch (_) {
    return ArtFetchOutcome.failed;
  }
}
