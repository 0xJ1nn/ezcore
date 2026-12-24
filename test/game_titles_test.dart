// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:flutter_test/flutter_test.dart';

import 'package:ezcore/services/game_titles.dart';

/// What a file is called for a player, and which of the names the app knows
/// for a game it picks.
void main() {
  group('cleanFileName', () {
    test('a written name keeps its hyphens, dots and capitals', () {
      expect(cleanFileName('Lanterns of Vell (Europe).gba'),
          'Lanterns of Vell');
      expect(cleanFileName('Star Quest VII (USA) (Rev 1).sfc'),
          'Star Quest VII');
      expect(cleanFileName('Vell-Man 2 - The Long Night (Japan).gb'),
          'Vell-Man 2 - The Long Night');
      expect(cleanFileName('Dr. Vell.nes'), 'Dr. Vell');
      expect(cleanFileName('Vell-Run_2.5.nes'), 'Vell Run 2.5');
      expect(cleanFileName('vell.run.nes'), 'Vell Run');
      expect(cleanFileName('R.C. Pro Vell.nes'), 'R.C. Pro Vell');
      expect(cleanFileName('Vell 3-D.nes'), 'Vell 3-D');
      // Mixed case is a written name: an acronym inside it stays as it is.
      expect(cleanFileName('NBA Vell 98 (USA).sfc'), 'NBA Vell 98');
    });

    test('a name in all capitals gets new capitals, Roman numerals stay', () {
      expect(cleanFileName('LANTERNS OF VELL II.md'), 'Lanterns of Vell II');
      // The space inside a tag does not make the name a written one.
      expect(cleanFileName('VELL_III_(Side B).fds'), 'Vell III (Side B)');
      for (var n = 2; n <= 20; n++) {
        final roman = _roman(n);
        expect(cleanFileName('VELL $roman.nes'), 'Vell $roman');
      }
    });

    test('a name with no spaces becomes words', () {
      expect(cleanFileName('lanterns_of_vell_v1.2_(Europe).gba'),
          'Lanterns of Vell');
      expect(cleanFileName('ember-circuit.gba'), 'Ember Circuit');
      expect(cleanFileName('LANTERNS_OF_VELL.gba'), 'Lanterns of Vell');
    });

    test('a trailing article moves to the front', () {
      expect(cleanFileName('Vell, The (Europe) (En,Fr,De).gba'), 'The Vell');
      expect(cleanFileName('Vell, The - Long Night (USA).gba'),
          'The Vell - Long Night');
    });

    test('a disc, side or tape tag stays, so two discs never share a name', () {
      expect(cleanFileName('Vell (Disc 2).cue'), 'Vell (Disc 2)');
      expect(cleanFileName('Vell (Disk 2).cue'), 'Vell (Disk 2)');
      expect(cleanFileName('Vell (Side B).cue'), 'Vell (Side B)');
      expect(cleanFileName('Vell (Tape 2).tap'), 'Vell (Tape 2)');
      expect(cleanFileName('Vell (Disc 1).cue'),
          isNot(cleanFileName('Vell (Disc 2).cue')));
    });

    test('a name it cannot improve is left alone', () {
      expect(cleanFileName('1942.nes'), '1942');
      expect(cleanFileName('ベルの伝説 (Japan).gba'), 'ベルの伝説');
      expect(cleanFileName('Élan.nes'), 'Élan');
      // Nothing left after the tag would be a worse name than the tag.
      expect(cleanFileName('(Beta).gba'), '(Beta)');
    });
  });

  group('gameTitle', () {
    test('a library title someone chose wins', () {
      expect(
        gameTitle(filePath: 'Games/invented_code.gba', libraryTitle: 'Paper Lunar'),
        'Paper Lunar',
      );
    });

    test('a library title that is only the file name is cleaned', () {
      // Libraries made before clean names hold the bare file name.
      expect(
        gameTitle(
          filePath: 'Games/lanterns_of_vell.gba',
          libraryTitle: 'lanterns_of_vell.gba',
        ),
        'Lanterns of Vell',
      );
      expect(
        gameTitle(
          filePath: 'Games/lanterns_of_vell.gba',
          libraryTitle: 'lanterns_of_vell',
        ),
        'Lanterns of Vell',
      );
    });

    test('the header is the last choice, and only for a name that is a code',
        () {
      expect(
        gameTitle(
          filePath: 'Games/invented_quest.gba',
          headerTitle: 'INVENTEDQUEST',
        ),
        'Invented Quest',
      );
      expect(
        gameTitle(filePath: 'Games/AE7J.gba', headerTitle: 'EMBER RUN'),
        'Ember Run',
      );
    });
  });
}

/// 2 -> II, 4 -> IV, 14 -> XIV, 20 -> XX.
String _roman(int n) {
  const values = [
    (10, 'X'),
    (9, 'IX'),
    (5, 'V'),
    (4, 'IV'),
    (1, 'I'),
  ];
  final out = StringBuffer();
  var rest = n;
  for (final (value, symbol) in values) {
    while (rest >= value) {
      out.write(symbol);
      rest -= value;
    }
  }
  return out.toString();
}
