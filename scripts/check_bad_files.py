#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Runs broken game files through ezplay against each release core.

Writes the files with make_bad_files.py (fixed seed, a temporary folder) and
runs each one through the play harness, one at a time, at most ten seconds
each. The outcome must be a refusal with a reason or a run that ends
normally; a signal, a hang, or a peak memory above 512 MB is a failure.

    python3 scripts/check_bad_files.py --ezplay runtime/build-linux/ezplay
    python3 scripts/check_bad_files.py --system gb --valid ~/roms-test/gb/Cobalt.gb

Prints one row per core and case, then a verdict. Exits 1 on any failure.
Native cores and ezplay are built artifacts, so this runs where they exist
(Linux here) and says which piece is missing otherwise.
"""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_bad_files  # noqa: E402  (same folder, standard library only)

MEMORY_LIMIT_MB = 512
RUN_SECONDS = 10

# The release systems this job covers, with the core that plays each and the
# extension the harness accepts for it (ezplay's own content gate).
SYSTEMS = {
    'gb': ('pocketbit', 'gb'),
    'gba': ('advancebit', 'gba'),
    'nes': ('nesbyte', 'nes'),
    'sms': ('zigzag', 'sms'),
    'atari2600': ('joystick', 'a26'),
}


def _peak_kb(pid):
    try:
        with open(f'/proc/{pid}/status') as handle:
            for line in handle:
                if line.startswith('VmHWM:'):
                    return int(line.split()[1])
    except OSError:
        pass
    return 0


def run_one(command, seconds, log_path):
    """Runs [command]; returns (exit code, stderr, peak MB, timed out).

    Output goes to a file, not a pipe: a core that logs every frame would
    fill a pipe buffer and block forever, which looks exactly like a hang.
    """
    with open(log_path, 'wb') as log:
        proc = subprocess.Popen(
            command,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        peak = 0
        deadline = time.monotonic() + seconds
        while proc.poll() is None and time.monotonic() < deadline:
            peak = max(peak, _peak_kb(proc.pid))
            time.sleep(0.02)
        timed_out = proc.poll() is None
        if timed_out:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass
        proc.wait()
    with open(log_path, 'rb') as log:
        text = log.read().decode('utf-8', 'replace')
    return proc.returncode, text, peak // 1024, timed_out


def _reason(exit_code, log, content):
    """The sentence a refusal gives, or why the run failed."""
    if exit_code is not None and exit_code < 0:
        return f'FAIL: killed by signal {-exit_code}'
    for line in log.splitlines():
        line = line.strip()
        if line.startswith('"error"'):
            message = line.split(':', 1)[1].strip().strip('",')
            if message:
                return f'refused: {message}'
    for line in reversed(log.strip().splitlines()):
        if line.strip() and not line.strip().startswith('['):
            return f'refused: {line.strip()}'
    return f'refused (exit {exit_code})'


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--ezplay', default='runtime/build-linux/ezplay')
    parser.add_argument('--runtime-dir', default='runtime/build-linux',
                        help='folder holding libezcore_runtime.so')
    parser.add_argument('--cores-dir', default=os.path.expanduser('~/.cache/ezcore-work/cores'))
    parser.add_argument('--system', action='append', choices=sorted(SYSTEMS),
                        help='limit to one system (repeatable)')
    parser.add_argument('--valid', action='append', default=[],
                        metavar='EXT=PATH',
                        help='homebrew dump for the "cut in half" case, e.g. gb=~/roms-test/gb/Cobalt.gb')
    parser.add_argument('--seconds', type=int, default=RUN_SECONDS)
    args = parser.parse_args(argv)

    if not os.path.isfile(args.ezplay):
        print(f'ezplay is not built at {args.ezplay}: build the runtime first '
              '(scripts/build_runtime.sh linux)', file=sys.stderr)
        return 2
    ezplay = os.path.abspath(args.ezplay)
    runtime_dir = os.path.abspath(args.runtime_dir)
    valid = {}
    for item in args.valid:
        ext, _, path = item.partition('=')
        valid[ext] = os.path.expanduser(path)

    systems = args.system or list(SYSTEMS)
    work = tempfile.mkdtemp(prefix='ezcore-bad-files-')
    rows = []
    failures = 0
    try:
        for system in systems:
            core_id, extension = SYSTEMS[system]
            core = os.path.join(args.cores_dir, core_id, f'{core_id}_libretro.so')
            if not os.path.isfile(core):
                print(f'{core_id}: no core at {core} (skipped)')
                continue
            spec = os.path.join(work, f'spec_{system}.json')
            with open(spec, 'w') as handle:
                json.dump({'system': system, 'core': core_id, 'frames': 600}, handle)
            content_dir = os.path.join(work, system)
            make_bad_files.main(['--out', content_dir, '--extension', extension]
                                + (['--valid', valid[system]] if system in valid else []))
            system_dir = os.path.join(work, f'system_{system}')
            save_dir = os.path.join(work, f'save_{system}')
            os.makedirs(system_dir, exist_ok=True)
            os.makedirs(save_dir, exist_ok=True)
            env = dict(os.environ, LD_LIBRARY_PATH=runtime_dir)
            for name in sorted(os.listdir(content_dir)):
                content = os.path.join(content_dir, name)
                case = name.rsplit('.', 1)[0]
                command = ['nice', '-n', '15', ezplay,
                           '--core', core, '--content', content,
                           '--system-dir', system_dir, '--save-dir', save_dir,
                           '--spec', spec]
                started = time.monotonic()
                log_path = os.path.join(work, f'{system}_{case}.log')
                code, log, peak_mb, timed_out = run_one(command, args.seconds, log_path)
                took = time.monotonic() - started
                if timed_out:
                    outcome = f'FAIL: no answer in {args.seconds}s'
                elif peak_mb > MEMORY_LIMIT_MB:
                    outcome = f'FAIL: peak memory {peak_mb} MB'
                elif code == 0:
                    outcome = 'ok: ran and ended normally'
                else:
                    outcome = _reason(code, log, content)
                    if outcome.startswith('FAIL'):
                        pass
                if outcome.startswith('FAIL'):
                    failures += 1
                rows.append((core_id, case, outcome, took, peak_mb))
    finally:
        shutil.rmtree(work, ignore_errors=True)

    width = max([len(r[0]) for r in rows] + [4])
    case_width = max([len(r[1]) for r in rows] + [4])
    for core_id, case, outcome, took, peak_mb in rows:
        print(f'{core_id:<{width}}  {case:<{case_width}}  {outcome}  '
              f'({took:.1f}s, {peak_mb} MB)')
    print(f'{len(rows)} runs, {failures} failed')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
