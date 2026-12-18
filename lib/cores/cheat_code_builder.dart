// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import '../services/memory_search.dart';

/// Builds a cheat code for an address a memory search found.
///
/// Only formats whose code is a plain address and value are built here:
/// Action Replay DS, Gecko (GameCube/Wii), GBA CodeBreaker and CWCheat for
/// PSP. Encrypted families (GameShark, Game Genie, CodeBreaker for
/// Dreamcast, ...) scramble the address, so there the panel shows the
/// address and value and the player types the code in the core's format.
///
/// Returns null when [family] is not buildable or [width] does not fit the
/// family's write sizes.
String? buildCheatCode({
  required String family,
  required int address,
  required int value,
  required MemoryWidth width,
}) {
  if (address < 0 || address > 0xFFFFFFFF) return null;
  final addr8 = _hex(address, 8);
  switch (family) {
    // Action Replay DS: 32-bit write at the bare address, 16-bit and 8-bit
    // writes use the 1/2 opcodes with the value in the low half.
    case 'nds_actionreplay':
      switch (width) {
        case MemoryWidth.dword:
          return '$addr8 ${_hex(value, 8)}';
        case MemoryWidth.word:
          return '1${addr8.substring(1)} 0000${_hex(value, 4)}';
        case MemoryWidth.byte:
          return '2${addr8.substring(1)} 000000${_hex(value, 2)}';
      }
    // Gecko: 00 = 8-bit write, 02 = 16-bit write, 04 = 32-bit write, with a
    // six-digit address in the first word.
    case 'gc_gecko':
      final addr6 = addr8.substring(2);
      switch (width) {
        case MemoryWidth.dword:
          return '04$addr6 ${_hex(value, 8)}';
        case MemoryWidth.word:
          return '02$addr6 0000${_hex(value, 4)}';
        case MemoryWidth.byte:
          return '00$addr6 000000${_hex(value, 2)}';
      }
    // GBA CodeBreaker writes 16 bits at an eight-digit address.
    case 'gba_codebreaker':
      if (width != MemoryWidth.word) return null;
      return '$addr8 ${_hex(value, 4)}';
    // CWCheat's _L writes 32 bits at an eight-digit address.
    case 'psp_cwcheat':
      if (width != MemoryWidth.dword) return null;
      return '_L 0x$addr8 0x${_hex(value, 8)}';
    default:
      return null;
  }
}

/// The families [buildCheatCode] can build, in the order a panel offers them.
const List<String> buildableCheatFamilies = [
  'nds_actionreplay',
  'gc_gecko',
  'gba_codebreaker',
  'psp_cwcheat',
];

/// First buildable family among the core's declared [families], or null when
/// every family is encrypted and a found address cannot become a code.
String? buildableFamilyFor(List<String> families) {
  for (final family in buildableCheatFamilies) {
    if (families.contains(family)) return family;
  }
  return null;
}

/// Uppercase hex of [value] padded to [digits]; wider values are masked.
String _hex(int value, int digits) => (value & ((1 << (digits * 4)) - 1))
    .toRadixString(16)
    .toUpperCase()
    .padLeft(digits, '0');
