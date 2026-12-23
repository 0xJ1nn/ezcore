#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Feeds damaged game files to the cores: each must be refused or run on.

    python3 scripts/check_bad_files.py --cores native/cores-linux-x64 \
        --good gb=~/games/homebrew.gb --good nes=~/games/homebrew.nes

The files are made up from a fixed seed in a temporary folder. A program
given with --good is also tried cut in half and with random bytes changed.
A crash, a hang or more than 512 MB of memory is a failure. Linux only.
"""

import argparse
import json
import os
import random
import re
import signal
import subprocess
import sys
import tempfile
import time

# Ending: system, core, size of a normal cartridge, and the place and bytes
# that make a file look like that system.
SYSTEMS = {
    'gb': ('gb', 'pocketbit', 32768, 0x104, 'CEED6666CC0D000B'),
    'gbc': ('gbc', 'pocketbit', 32768, 0x104, 'CEED6666CC0D000B'),
    'gba': ('gba', 'advancebit', 262144, 4, '24FFAE51699AA221'),
    'nes': ('nes', 'nesbyte', 40976, 0, '4E45531A0201'),
    'sms': ('sms', 'zigzag', 32768, 0x7FF0, '544D522053454741'),
    'gg': ('gg', 'zigzag', 32768, 0x7FF0, '544D522053454741'),
    'a26': ('atari2600', 'joystick', 4096, 0, ''),
}
MEMORY_MB = 512


def looks_like(ending, data):
    _, _, _, at, mark = SYSTEMS[ending]
    mark = bytes.fromhex(mark)
    return data[:at] + mark + data[at + len(mark):] if len(data) > at else data


def damaged(ending, good):
    size = SYSTEMS[ending][2]
    rng = random.Random(1234)
    yield 'one byte', b'\0'
    yield 'header only', looks_like(ending, bytes(0x8000 if size > 0x8000 else 512))
    for fill in (0x00, 0xFF):
        yield f'all {fill:02X}', bytes([fill]) * size
        # 0xFF in every size field of the header.
        yield f'marked, all {fill:02X}', looks_like(ending, bytes([fill]) * size)
    for n in (512, 3000, size + 1, size * 4, size * 16):
        yield f'random, {n} bytes', rng.randbytes(n)
        yield f'marked random, {n} bytes', looks_like(ending, rng.randbytes(n))
    other = 'gb' if ending != 'gb' else 'nes'
    yield f'a {other} file', looks_like(other, bytes(SYSTEMS[other][2]))
    if good:
        yield 'cut in half', good[:len(good) // 2]
        for share in (1000, 50):
            hurt = bytearray(good)
            for _ in range(max(1, len(good) // share)):
                hurt[rng.randrange(len(good))] = rng.randrange(256)
            yield f'1 byte in {share} changed', bytes(hurt)


def memory_mb(session):
    """Memory in use by every process of a session; the core has its own."""
    total = 0
    for pid in filter(str.isdigit, os.listdir('/proc')):
        try:
            if os.getsid(int(pid)) == session:
                with open(f'/proc/{pid}/status', encoding='ascii', errors='replace') as f:
                    found = re.search(r'VmRSS:\s+(\d+)', f.read())
                total += int(found[1]) if found else 0
        except OSError:
            pass
    return total // 1024


def play(command, log, seconds):
    """Runs one file and returns (failed, what happened)."""
    with open(log, 'wb') as out:
        run = subprocess.Popen(command, stdout=out, stderr=out, start_new_session=True)
        end, peak = time.monotonic() + seconds, 0
        while run.poll() is None and time.monotonic() < end and peak <= MEMORY_MB:
            peak = max(peak, memory_mb(run.pid))
            time.sleep(0.05)
        stopped = run.poll() is None
        try:
            os.killpg(run.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        run.wait()
    with open(log, encoding='utf-8', errors='replace') as f:
        text = f.read()
    if peak > MEMORY_MB:
        return True, f'used {peak} MB'
    if stopped:
        return True, f'no answer in {seconds} s'
    if run.returncode < 0:
        return True, f'ezplay died of signal {-run.returncode}'
    if 'core crashed' in text:
        return True, 'the core crashed'
    if run.returncode == 0:
        return False, f'ran ({peak} MB)'
    why = re.search(r'"error":\s*"([^"]+)"', text)
    return False, f'refused: {why[1] if why else f"exit {run.returncode}"}'


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--runtime', default='runtime/build-linux')
    ap.add_argument('--cores', default='native/cores-linux-x64')
    ap.add_argument('--good', action='append', default=[], metavar='ENDING=FILE')
    ap.add_argument('--only', choices=SYSTEMS, action='append')
    ap.add_argument('--seconds', type=int, default=20)
    args = ap.parse_args()
    good = {}
    for item in args.good:
        ending, _, path = item.partition('=')
        with open(os.path.expanduser(path), 'rb') as f:
            good[ending] = f.read()
    runs = failures = 0
    with tempfile.TemporaryDirectory() as work:
        for ending in args.only or SYSTEMS:
            system, core, *_ = SYSTEMS[ending]
            library = os.path.join(args.cores, core, f'{core}_libretro.so')
            spec = os.path.join(work, 'spec.json')
            with open(spec, 'w', encoding='ascii') as f:
                json.dump({'system': system, 'core': core, 'frames': 600}, f)
            for name, data in damaged(ending, good.get(ending)):
                content = os.path.join(work, f'game.{ending}')
                with open(content, 'wb') as f:
                    f.write(data)
                failed, what = play(
                    [os.path.join(args.runtime, 'ezplay'), '--core', library,
                     '--content', content, '--system-dir', work,
                     '--save-dir', work, '--spec', spec],
                    os.path.join(work, 'log'), args.seconds)
                runs += 1
                failures += failed
                print(f'{"FAIL" if failed else "ok":5}{ending:4} {name:32} {what}', flush=True)
    print(f'{runs} files, {failures} failures')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
