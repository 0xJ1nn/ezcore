// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// Names a game for people, not for the filesystem.
///
/// A dump's file name carries metadata nobody wants to read: the extension,
/// underscores and dashes instead of spaces, region and revision tags, dump
/// flags, version tags. [cleanFileName] drops that noise; [gameTitle] picks
/// between the three names the app can know for a file.
library;

/// One bracketed tag: `(Europe)`, `[b]`, `(Rev 1)`, `[!]`.
final _tag = RegExp(r'[\(\[][^\)\]]*[\)\]]');

/// A version marker outside brackets: `v1.2`, `V2`. Ends where the name
/// stops being a version: `_v1.2_(Europe)` is a version followed by an
/// underscore, not a word boundary.
final _version =
    RegExp(r'(?<![A-Za-z])v\d+(?:\.\d+)*(?![A-Za-z0-9])', caseSensitive: false);

/// A file name with its extension stripped, for a path that is only a file.
String _stem(String filePath) {
  final name = filePath.split(RegExp(r'[\\/]')).last;
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/// Capitalises each word, shortening only an all-caps word (`MEGAMAN` ->
/// `Megaman`) and leaving mixed case alone (`GameBoy`, `AE7J`).
String titleCase(String text) => text
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .map((w) {
      final rest = w.substring(1);
      final capped = w == w.toUpperCase();
      return '${w[0].toUpperCase()}${capped ? rest.toLowerCase() : rest}';
    })
    .join(' ');

/// The file's own name with the dump noise gone: no extension, no
/// underscores or dashes, no region/revision tags, no dump flags, no
/// version tags.
String cleanFileName(String filePath) {
  var stem = _stem(filePath).replaceAll(_tag, ' ').replaceAll(_version, ' ');
  final words = stem
      .replaceAll(RegExp(r'[_\-\.]+'), ' ')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return '';
  return titleCase(words.join(' '));
}

/// True when [name] says nothing about which game it is: no letter at all
/// (`1942`, `1234`), or one short token mixing letters and digits with no
/// space (`AE7J`, `AB12`) — a dump code, not a title.
bool _isCode(String name) {
  if (!RegExp('[A-Za-z]').hasMatch(name)) return true;
  if (name.contains(' ')) return false;
  return name.length <= 8 && RegExp(r'^[A-Za-z0-9]+$').hasMatch(name) &&
      RegExp(r'\d').hasMatch(name);
}

/// The name to show for a file, best first:
///
/// 1. the title the library already holds for it ([libraryTitle]),
/// 2. the cleaned file name,
/// 3. the title the cartridge's own header carries ([headerTitle]), only
///    when the cleaned file name is no title at all (empty, a code).
///
/// A header is twelve capitals without spaces and reads worse than a good
/// file name, so it is the last resort, never the first choice.
String gameTitle({
  required String filePath,
  String libraryTitle = '',
  String headerTitle = '',
}) {
  final known = libraryTitle.trim();
  if (known.isNotEmpty) return known;
  final cleaned = cleanFileName(filePath);
  final header = headerTitle.trim();
  if (header.isNotEmpty && (cleaned.isEmpty || _isCode(cleaned))) {
    return titleCase(header);
  }
  return cleaned.isEmpty ? _stem(filePath) : cleaned;
}
