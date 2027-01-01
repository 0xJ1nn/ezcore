// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/// Human-readable labels for system IDs.
///
/// Sourced from core manifest `systems` entries and common shorthand.
/// Purely a display concern — never used for core matching logic.
const systemLabels = <String, String>{
  'gb': 'Game Boy',
  'gbc': 'Game Boy Color',
  'gba': 'Game Boy Advance',
  'snes': 'Super Nintendo',
  'nds': 'Nintendo DS',
  'psx': 'PlayStation',
  'psp': 'PlayStation Portable',
  'gc': 'GameCube',
  'dos': 'DOS',
  'nes': 'Nintendo Entertainment System',
  'genesis': 'Genesis / Mega Drive',
  'n64': 'Nintendo 64',
  'dc': 'Dreamcast',
  'atari2600': 'Atari 2600',
  'pce': 'PC Engine / TurboGrafx-16',
  'tg16': 'TurboGrafx-16',
  'pcecd': 'PC Engine CD',
  'saturn': 'Saturn',
  'arcade': 'Arcade',
  'neogeo': 'Neo Geo',
  'sms': 'Master System',
  'gg': 'Game Gear',
  'sg1000': 'SG-1000',
  'scd': 'Mega CD',
  'segacd': 'Mega CD',
  'scumm': 'SCUMM',
  '3ds': 'Nintendo 3DS',
  'switch': 'Nintendo Switch',
  'ps2': 'PlayStation 2',
  'wii': 'Wii',
  'naomi': 'NAOMI',
  'fds': 'Famicom Disk System',
  'lcdhandheld': 'LCD Handheld',
  'watara': 'Supervision',
  'msx': 'MSX',
  'windows': 'Windows PC',
  'pc': 'PC',
};

/// Short labels for compact surfaces (pickers, chip rows, tile corners).
/// Long labels stay for headers where the full name reads better.
const systemShortLabels = <String, String>{
  'gb': 'Game Boy',
  'gbc': 'Game Boy Color',
  'gba': 'Game Boy Advance',
  'snes': 'SNES',
  'nds': 'Nintendo DS',
  'psx': 'PlayStation',
  'psp': 'PSP',
  'gc': 'GameCube',
  'dos': 'DOS',
  'nes': 'NES',
  'genesis': 'Genesis',
  'n64': 'Nintendo 64',
  'dc': 'Dreamcast',
  'atari2600': 'Atari 2600',
  'pce': 'PC Engine',
  'tg16': 'TurboGrafx-16',
  'pcecd': 'PC Engine CD',
  'saturn': 'Saturn',
  'arcade': 'Arcade',
  'neogeo': 'Neo Geo',
  'sms': 'Master System',
  'gg': 'Game Gear',
  'sg1000': 'SG-1000',
  'scd': 'Mega CD',
  'segacd': 'Mega CD',
  'scumm': 'SCUMM',
  '3ds': 'Nintendo 3DS',
  'switch': 'Nintendo Switch',
  'ps2': 'PlayStation 2',
  'wii': 'Wii',
  'naomi': 'NAOMI',
  'fds': 'Famicom Disk',
  'lcdhandheld': 'LCD Handheld',
  'watara': 'Supervision',
  'msx': 'MSX',
  'windows': 'Windows PC',
  'pc': 'PC',
};

/// Manufacturer grouping, so the system picker can show the plate's
/// Nintendo / Sega / Other sections.
const systemMakers = <String, String>{
  'gb': 'Nintendo',
  'gbc': 'Nintendo',
  'gba': 'Nintendo',
  'snes': 'Nintendo',
  'nds': 'Nintendo',
  'n64': 'Nintendo',
  'nes': 'Nintendo',
  'fds': 'Nintendo',
  'sg1000': 'Sega',
  'genesis': 'Sega',
  'sms': 'Sega',
  'gg': 'Sega',
  'scd': 'Sega',
  'saturn': 'Sega',
  'dc': 'Sega',
  'naomi': 'Sega',
  'psx': 'Sony',
  'psp': 'Sony',
  'ps2': 'Sony',
  'atari2600': 'Atari',
  'pce': 'NEC',
  'tg16': 'NEC',
  'pcecd': 'NEC',
  'gc': 'Nintendo',
  'wii': 'Nintendo',
};

/// Section order for the picker; unknown makers land in `Other`.
const systemMakerOrder = <String>[
  'Nintendo',
  'Sega',
  'Sony',
  'Atari',
  'NEC',
  'PC',
  'Other',
];

/// Manufacturer for [system], defaulting to `Other`.
String makerFor(String system) => systemMakers[system] ?? 'Other';

/// Compact label for [system].
String shortSystemLabel(String system) =>
    systemShortLabels[system] ?? systemLabels[system] ?? system;

/// Full, human label for [system] ("Game Boy Advance"), never a core name.
String systemLabel(String system) => systemLabels[system] ?? system;

/// The compact codes the design puts on covers and filter chips
/// ('NES', 'NDS', 'PS1', …). Additive: [shortSystemLabel] keeps its longer
/// labels for pickers and rows.
const systemCodes = <String, String>{
  'nes': 'NES',
  'snes': 'SNES',
  'n64': 'N64',
  'gb': 'GB',
  'gbc': 'GBC',
  'gba': 'GBA',
  'nds': 'NDS',
  'psx': 'PS1',
  'dc': 'DC',
  'psp': 'PSP',
  'lcdhandheld': 'LCD',
  'watara': 'SV',
  'msx': 'MSX',
  'windows': 'PC',
  'pc': 'PC',
};

/// The design's compact code for [system], falling back to the short label.
String systemCode(String system) =>
    systemCodes[system] ?? shortSystemLabel(system);

/// The system name on a generated cover's bottom line. The design's PSP
/// cover reads 'PSP' — its code — not the full label.
String systemCoverName(String system) =>
    system == 'psp' ? 'PSP' : systemLabel(system);
