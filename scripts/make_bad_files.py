#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Makes broken game files for one system, for the "a broken file never crashes" check.

Every file is invented at run time and written to a temporary folder: no game
content is stored in the repository. The one exception is the "cut in half"
case, which needs a real homebrew dump and takes its path on the command line.

    python3 scripts/make_bad_files.py --out /tmp/bad --extension gb
    python3 scripts/make_bad_files.py --out /tmp/bad --extension sms \
        --valid ~/roms-test/sms/waternet.sms

Cases written (fixed random seed, so two runs give the same bytes):

    empty           0 bytes
    one_byte        a single byte
    header_only     just the format's header, no body
    cut_in_half     the first half of --valid (skipped without one)
    absurd_sizes    a header whose size fields claim the maximum
    random_bytes    seeded random bytes at a normal cartridge size
    other_system    a valid file of another system, under this system's ending

check_bad_files.py runs the result through ezplay against each core.
"""

import argparse
import os
import random
import sys

SEED = 1234

# Header length per extension: the bytes a file of this format must have
# before anything else can be read out of it.
HEADER_LEN = {
    'nes': 16,
    'gb': 0x150,
    'gbc': 0x150,
    'gba': 0xC0,
    'sms': 0x8010,
    'gg': 0x8010,
    'a26': 16,
    'bin': 16,
    'md': 0x200,
}

# A cartridge-sized file for the format, small enough to copy around.
NORMAL_SIZE = {
    'nes': 40 * 1024,
    'gb': 32 * 1024,
    'gbc': 32 * 1024,
    'gba': 512 * 1024,
    'sms': 128 * 1024,
    'gg': 128 * 1024,
    'a26': 4096,
    'bin': 4096,
    'md': 512 * 1024,
}

GB_LOGO = [0xCE, 0xED, 0x66, 0x66, 0xCC, 0x0D, 0x00, 0x0B]
GBA_LOGO = [0x24, 0xFF, 0xAE, 0x51, 0x69, 0x9A, 0xA2, 0x21]
TMR_SEGA = [0x54, 0x4D, 0x52, 0x20, 0x53, 0x45, 0x47, 0x41]


def _put(buf, offset, values):
    for i, value in enumerate(values):
        if offset + i < len(buf):
            buf[offset + i] = value


def nes_rom():
    """A minimal valid iNES image: header, one PRG bank, one CHR bank."""
    header = [0x4E, 0x45, 0x53, 0x1A, 1, 1, 1, 0]
    return bytes(header) + bytes([0] * 16) + bytes([0xEA] * 16384) + bytes(8192)


def gb_rom():
    """A minimal valid GB image: Nintendo logo, title, zero CGB flag."""
    buf = bytearray(32 * 1024)
    _put(buf, 0x100, [0x00, 0xC3, 0x50, 0x01])  # entry point
    _put(buf, 0x104, GB_LOGO)
    _put(buf, 0x134, b'INVENTED')
    buf[0x143] = 0
    return bytes(buf)


def gba_rom():
    """A minimal valid GBA image: ARM branch, Nintendo logo, title."""
    buf = bytearray(32 * 1024)
    _put(buf, 0, [0x02, 0x00, 0x00, 0xEA])  # ARM branch at the entry point
    _put(buf, 0x04, GBA_LOGO)
    _put(buf, 0xA0, b'INVENTED')
    return bytes(buf)


def sms_rom():
    """A minimal valid Sega 8-bit image: code, TMR SEGA header at 0x7FF0."""
    buf = bytearray(32 * 1024)
    _put(buf, 0, [0xF3, 0xC3, 0x00, 0x00])  # di; jp 0
    _put(buf, 0x7FF0, TMR_SEGA)
    _put(buf, 0x7FFC, [0x00, 0x00, 0x00, 0x00])  # checksum, version, size, region
    return bytes(buf)


# The valid file written under another system's ending. The donor is a
# different system from the extension's, so a validator that only looks at
# the extension has to notice the mismatch.
_DONORS = {'nes', 'gb', 'gba', 'sms'}


def donor_rom(extension):
    """A valid image of a system other than [extension]'s."""
    own = {
        'nes': 'nes', 'gb': 'gb', 'gbc': 'gb', 'gba': 'gba',
        'sms': 'sms', 'gg': 'sms', 'a26': 'a26', 'bin': 'a26', 'md': 'md',
    }.get(extension, '')
    order = [('nes', nes_rom), ('gb', gb_rom), ('gba', gba_rom), ('sms', sms_rom)]
    for system, build in order:
        if system != own:
            return build()
    return nes_rom()


def absurd_sizes(extension):
    """A header-only file whose size fields claim the maximum."""
    header = bytearray(HEADER_LEN.get(extension, 16))
    # A real header first, so the fields below sit where a reader looks.
    for offset, values in (
        (0, [0x4E, 0x45, 0x53, 0x1A]),  # iNES
        (0x104, GB_LOGO),
        (0x04, GBA_LOGO),
        (0x7FF0, TMR_SEGA),
    ):
        _put(header, offset, values)
    if extension == 'nes':
        header[4] = 0xFF  # PRG banks
        header[5] = 0xFF  # CHR banks
    elif extension in ('gb', 'gbc'):
        header[0x148] = 0xFF  # ROM size code
        header[0x149] = 0xFF  # RAM size code
    elif extension in ('sms', 'gg'):
        header[0x7FFF] = 0xFF  # size and region nibbles
    else:
        # No size field in the header: claim everything with 0xFF.
        header = bytearray([0xFF] * len(header))
    return bytes(header)


def build_cases(extension, valid_path=None):
    """Returns {case name: bytes}, in a fixed order."""
    ext = extension.lower()
    rng = random.Random(SEED)
    cases = {
        'empty': b'',
        'one_byte': b'\x00',
        'header_only': bytes(HEADER_LEN.get(ext, 16)),
        'absurd_sizes': absurd_sizes(ext),
        'random_bytes': bytes(rng.randrange(256) for _ in range(NORMAL_SIZE.get(ext, 32 * 1024))),
        'other_system': donor_rom(ext),
    }
    if valid_path:
        with open(valid_path, 'rb') as handle:
            data = handle.read()
        cases['cut_in_half'] = data[: len(data) // 2]
    return cases


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--out', required=True, help='folder to write the files into')
    parser.add_argument('--extension', required=True,
                        help='the file ending of the system under test (gb, nes, ...)')
    parser.add_argument('--valid', help='a homebrew dump for the "cut in half" case')
    args = parser.parse_args(argv)

    os.makedirs(args.out, exist_ok=True)
    ext = args.extension.lower()
    written = []
    for name, data in build_cases(ext, args.valid).items():
        path = os.path.join(args.out, f'{name}.{ext}')
        with open(path, 'wb') as handle:
            handle.write(data)
        written.append((name, path, len(data)))
    for name, path, size in written:
        print(f'{name:14} {size:9} {path}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
