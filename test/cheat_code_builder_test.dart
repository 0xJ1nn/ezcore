// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import 'package:ezcore/cores/cheat_code_builder.dart';
import 'package:ezcore/cores/cheat_validators.dart';
import 'package:ezcore/services/memory_search.dart';
import 'package:flutter_test/flutter_test.dart';

String? build(String family, int address, int value, MemoryWidth width) =>
    buildCheatCode(
      family: family,
      address: address,
      value: value,
      width: width,
    );

void main() {
  group('nds_actionreplay', () {
    test('32-bit write is the bare address and value', () {
      final code = build(
        'nds_actionreplay',
        0x0212F1B0,
        0x63,
        MemoryWidth.dword,
      )!;
      expect(code, '0212F1B0 00000063');
      expect(CheatValidators.validate('nds_actionreplay', code), isNull);
    });

    test('16-bit and 8-bit writes use their opcodes', () {
      final word = build(
        'nds_actionreplay',
        0x0212F1B0,
        0x63,
        MemoryWidth.word,
      )!;
      expect(word, '1212F1B0 00000063');
      expect(CheatValidators.validate('nds_actionreplay', word), isNull);
      final byte = build(
        'nds_actionreplay',
        0x0212F1B0,
        0x63,
        MemoryWidth.byte,
      )!;
      expect(byte, '2212F1B0 00000063');
      expect(CheatValidators.validate('nds_actionreplay', byte), isNull);
    });
  });

  group('gc_gecko', () {
    test('every width maps to its Gecko write opcode', () {
      final dword = build('gc_gecko', 0x8012F1B0, 0x63, MemoryWidth.dword)!;
      expect(dword, '0412F1B0 00000063');
      expect(CheatValidators.validate('gc_gecko', dword), isNull);
      final word = build('gc_gecko', 0x8012F1B0, 0x63, MemoryWidth.word)!;
      expect(word, '0212F1B0 00000063');
      expect(CheatValidators.validate('gc_gecko', word), isNull);
      final byte = build('gc_gecko', 0x8012F1B0, 0x63, MemoryWidth.byte)!;
      expect(byte, '0012F1B0 00000063');
      expect(CheatValidators.validate('gc_gecko', byte), isNull);
    });
  });

  group('gba_codebreaker', () {
    test('16-bit write is the documented pair', () {
      final code = build(
        'gba_codebreaker',
        0x02000000,
        0x63,
        MemoryWidth.word,
      )!;
      expect(code, '02000000 0063');
      expect(CheatValidators.validate('gba_codebreaker', code), isNull);
    });

    test('a width the format cannot write builds nothing', () {
      expect(
        build('gba_codebreaker', 0x02000000, 1, MemoryWidth.dword),
        isNull,
      );
      expect(build('gba_codebreaker', 0x02000000, 1, MemoryWidth.byte), isNull);
    });
  });

  test('psp_cwcheat writes 32 bits with _L', () {
    final code = build('psp_cwcheat', 0x02000000, 0x63, MemoryWidth.dword)!;
    expect(code, '_L 0x02000000 0x00000063');
    expect(CheatValidators.validate('psp_cwcheat', code), isNull);
    expect(build('psp_cwcheat', 0x02000000, 0x63, MemoryWidth.word), isNull);
  });

  test('an encrypted family builds nothing', () {
    expect(build('snes_gamegenie', 0x7E0000, 1, MemoryWidth.byte), isNull);
    expect(build('nes_gamegenie', 0x8000, 1, MemoryWidth.byte), isNull);
  });

  test('an address outside the 32-bit space builds nothing', () {
    expect(
      build('nds_actionreplay', 0x100000000, 1, MemoryWidth.dword),
      isNull,
    );
  });

  test('the first buildable family of a core wins', () {
    expect(
      buildableFamilyFor(['snes_gamegenie', 'gba_codebreaker']),
      'gba_codebreaker',
    );
    expect(buildableFamilyFor(['nes_gamegenie', 'gb_gamegenie']), isNull);
  });
}
