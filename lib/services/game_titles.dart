// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// Names a game for people, not for the filesystem.
///
/// A dump's file name carries metadata nobody wants to read: the extension,
/// region and revision tags, dump flags, version tags. [cleanFileName] drops
/// that noise; [gameTitle] picks between the three names the app can know
/// for a file.
library;

/// One bracketed tag: `(Europe)`, `[b]`, `(Rev 1)`, `[!]`.
final _tag = RegExp(r'[\(\[][^\)\]]*[\)\]]');

/// Tags that say which disc, side or tape this is: two parts of one game
/// must never share a name.
final _partTag = RegExp(
  r'^\((?:disc|disk|side|tape)\s*[\w\d]+\s*\)$',
  caseSensitive: false,
);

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

/// Words that stay small inside a title (`Lanterns of Vell`).
const _smallWords = {'of', 'the', 'and', 'a', 'an', 'in', 'to'};

/// The value of a Roman numeral, or 0 when the letters are not one.
int _romanValue(String word) {
  const values = {
    'I': 1,
    'V': 5,
    'X': 10,
    'L': 50,
    'C': 100,
    'D': 500,
    'M': 1000,
  };
  var total = 0;
  var previous = 0;
  for (final ch in word.split('').reversed) {
    final v = values[ch];
    if (v == null) return 0;
    if (v < previous) {
      total -= v;
    } else {
      total += v;
      previous = v;
    }
  }
  return total;
}

/// [n] as a Roman numeral, to check that a word really is one.
String _toRoman(int n) {
  const table = [
    (1000, 'M'),
    (900, 'CM'),
    (500, 'D'),
    (400, 'CD'),
    (100, 'C'),
    (90, 'XC'),
    (50, 'L'),
    (40, 'XL'),
    (10, 'X'),
    (9, 'IX'),
    (5, 'V'),
    (4, 'IV'),
    (1, 'I'),
  ];
  final out = StringBuffer();
  var rest = n;
  for (final (value, symbol) in table) {
    while (rest >= value) {
      out.write(symbol);
      rest -= value;
    }
  }
  return out.toString();
}

/// A Roman numeral of two or more (`II`, `VII`, `XIV`): a word that keeps its
/// capitals.
bool _isRoman(String word) {
  final upper = word.toUpperCase();
  if (!RegExp(r'^[IVXLCDM]+$').hasMatch(upper)) return false;
  final value = _romanValue(upper);
  return value >= 2 && _toRoman(value) == upper;
}

/// A name written for people: it already has a space in it.
bool _isWritten(String name) => name.trim().contains(' ');

/// Capitalises one word: `VELL` -> `Vell`, `vell` -> `Vell`, and each part of
/// a hyphenated word separately.
String _capitalizeWord(String word) => word
    .split('-')
    .map((p) => p.isEmpty ? p : '${p[0].toUpperCase()}${p.substring(1).toLowerCase()}')
    .join('-');

/// Decides the capitals of one name.
///
/// Only a name that is entirely capitals or entirely small letters gets new
/// ones; a mixed-case name is a written name and keeps its capitals. Roman
/// numerals stay capitals, and small words stay small except as the first
/// word.
String _capitals(String name) {
  final words = name.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return '';
  final allCaps = words.every((w) => w == w.toUpperCase());
  final allSmall = words.every((w) => w == w.toLowerCase());
  if (!allCaps && !allSmall) return words.join(' ');

  final out = <String>[];
  for (var i = 0; i < words.length; i++) {
    final w = words[i];
    final core = w.replaceAll(RegExp(r'^[^A-Za-z]+|[^A-Za-z]+$'), '');
    final first = i == 0;
    if (core.isEmpty) {
      out.add(w);
    } else if (!first && _isRoman(core)) {
      out.add(w.replaceFirst(core, core.toUpperCase()));
    } else if (!first && _smallWords.contains(core.toLowerCase())) {
      out.add(w.replaceFirst(core, core.toLowerCase()));
    } else {
      out.add(w.replaceFirst(core, _capitalizeWord(core)));
    }
  }
  return out.join(' ');
}

/// `Vell, The` -> `The Vell`: a trailing article belongs in front.
String _moveArticle(String name) {
  final match = RegExp(r'^(.+),\s*(The|A|An)(\s+.*)?$', caseSensitive: false)
      .firstMatch(name.trim());
  if (match == null) return name;
  final article = match.group(2)!;
  return '$article ${match.group(1)}${match.group(3) ?? ''}';
}

/// The file's own name with the dump noise gone.
///
/// The rule: a name that already has spaces is a written name, so only its
/// tags and extension go and hyphens, dots and capitals stay. A name without
/// any space gets its underscores, hyphens and dots turned into spaces.
/// Then a disc/side/tape tag is put back, a trailing article moves to the
/// front, and the capitals are decided by [_capitals].
String cleanFileName(String filePath) {
  final stem = _stem(filePath);
  // A space inside or beside a tag says nothing about the name itself.
  final written = _isWritten(stem.replaceAll(_tag, '').trim());
  final parts = <String>[];
  var rest = stem.replaceAllMapped(_tag, (m) {
    if (_partTag.hasMatch(m.group(0)!)) parts.add(m.group(0)!);
    return ' ';
  });
  rest = rest.replaceAll(_version, ' ');
  rest = rest.replaceAll(RegExp(r'\s+'), ' ').trim();
  // A dot between two digits is part of a number: `Game_2.5`.
  if (!written) {
    rest = rest.replaceAll(RegExp(r'[_\-]+|\.(?!\d)|(?<!\d)\.'), ' ');
  }
  rest = rest.replaceAll(RegExp(r'\s+'), ' ').trim();
  // Nothing left once the tags are gone: the tag was the whole name.
  if (rest.isEmpty) return stem.trim();
  rest = _capitals(_moveArticle(rest));
  if (parts.isNotEmpty) rest = '$rest ${parts.join(' ')}';
  return rest;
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

/// True when [title] is only the file's own name, with or without its
/// extension.
bool _isFileItself(String filePath, String title) {
  final name = filePath.split(RegExp(r'[\\/]')).last;
  final t = title.trim();
  return t == name || t == _stem(filePath);
}

/// The name to show for a file, best first:
///
/// 1. the title the library already holds for it ([libraryTitle]) when it is
///    a name someone chose,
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
  // A library made before clean names holds the bare file name as its title;
  // that is not a name anyone chose.
  if (known.isNotEmpty && !_isFileItself(filePath, known)) return known;
  final cleaned = cleanFileName(filePath);
  final header = headerTitle.trim();
  if (header.isNotEmpty && (cleaned.isEmpty || _isCode(cleaned))) {
    return _capitals(header);
  }
  return cleaned.isEmpty ? _stem(filePath) : cleaned;
}
