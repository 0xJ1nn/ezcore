#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Fetch the pinned libretro-common headers into a directory.

Every build path that compiles the runtime calls this one script instead of
carrying its own clone: the Linux, macOS, Windows and Android CMake builds
(through runtime/CMakeLists.txt), scripts/build_runtime.sh and
scripts/setup_test_prerequisites.sh. The pin lives in
runtime/libretro-common.json, so the header is one commit everywhere, and a
directory that already holds it is left untouched (no network).

  python3 scripts/fetch_headers.py                 # runtime/external/libretro-common
  python3 scripts/fetch_headers.py --dest DIR      # somewhere else (a build tree)
  python3 scripts/fetch_headers.py --check         # verify only, no network

The commit is checked out, then the header's SHA-256 is compared with the pin:
a repository that answers with another revision, or a checkout whose header
is not the pinned bytes, is refused rather than silently compiled against.
Exit 0 when the pinned header is in place, 1 when it is not, 2 on bad usage.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PIN = ROOT / "runtime" / "libretro-common.json"
DEFAULT_DEST = ROOT / "runtime" / "external" / "libretro-common"


class PinError(Exception):
    """The header is absent, or is not the pinned one, and cannot be trusted."""


def load_pin(path: Path = PIN) -> dict[str, str]:
    with open(path, encoding="utf-8") as f:
        pin = json.load(f)["libretro_common"]
    for key in ("repository", "commit", "header", "sha256"):
        if not pin.get(key):
            raise PinError(f"{path} does not name {key} for libretro_common")
    if len(pin["commit"]) != 40 or any(c not in "0123456789abcdef" for c in pin["commit"]):
        raise PinError(f"{path}: commit {pin['commit']!r} is not a full SHA-1")
    return pin


def header_path(dest: Path, pin: dict[str, str]) -> Path:
    return dest / pin["header"]


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify(dest: Path, pin: dict[str, str]) -> None:
    """Raise unless dest holds the pinned header at the pinned commit."""
    header = header_path(dest, pin)
    if not header.is_file():
        raise PinError(f"{header} is missing")
    got = sha256(header)
    if got != pin["sha256"]:
        raise PinError(
            f"{header} is not the pinned header: expected SHA-256 "
            f"{pin['sha256']} (libretro-common {pin['commit']}), got {got}")
    if (dest / ".git").is_dir():
        head = subprocess.run(
            ["git", "-C", str(dest), "rev-parse", "HEAD"],
            capture_output=True, text=True)
        if head.returncode != 0 or head.stdout.strip() != pin["commit"]:
            raise PinError(
                f"{dest} is at {head.stdout.strip() or 'no commit'}, "
                f"not the pinned {pin['commit']}")


def replaceable(dest: Path, pin: dict[str, str]) -> bool:
    """Whether dest may be deleted: empty, or a tree an earlier fetch made."""
    if not dest.is_dir():
        return False
    entries = {entry.name for entry in dest.iterdir()}
    return entries <= {".git"} or header_path(dest, pin).is_file()


def fetch(dest: Path, pin: dict[str, str], repository: str | None = None) -> bool:
    """Check out the pinned commit into dest. Returns False when it was there.

    The checkout is made in a scratch repository and moved into place only
    after the header verified, so a failed fetch never leaves a half tree that
    the next build would accept.
    """
    dest = dest.resolve()
    if header_path(dest, pin).is_file():
        try:
            verify(dest, pin)
            print(f"OK: libretro-common {pin['commit'][:7]} already at {dest}")
            return False
        except PinError as err:
            print(f"fetch_headers: replacing {dest}: {err}", file=sys.stderr)
    if dest.exists() and not replaceable(dest, pin):
        raise PinError(
            f"{dest} exists and is not a libretro-common tree; it is left "
            f"untouched. Name an empty or new directory")
    if shutil.which("git") is None:
        raise PinError("git is required to fetch the pinned libretro-common")
    url = repository or pin["repository"]
    dest.parent.mkdir(parents=True, exist_ok=True)
    scratch = Path(tempfile.mkdtemp(prefix=".libretro-common-", dir=dest.parent))
    try:
        def git(*args: str) -> subprocess.CompletedProcess[str]:
            return subprocess.run(["git", "-C", str(scratch), *args],
                                  capture_output=True, text=True)

        run = git("init", "-q")
        if run.returncode != 0:
            raise PinError(f"git init failed: {run.stderr.strip()}")
        # Only the pinned commit is named: fetching a branch or HEAD would let
        # the repository decide which header the build uses.
        run = git("fetch", "-q", "--depth", "1", url, pin["commit"])
        if run.returncode != 0:
            raise PinError(
                f"could not fetch libretro-common {pin['commit']} from {url}: "
                f"{run.stderr.strip()}")
        run = git("checkout", "-q", "--detach", "FETCH_HEAD")
        if run.returncode != 0:
            raise PinError(f"git checkout failed: {run.stderr.strip()}")
        got = git("rev-parse", "HEAD").stdout.strip()
        if got != pin["commit"]:
            raise PinError(
                f"{url} gave {got or 'no commit'}, expected {pin['commit']}")
        verify(scratch, pin)
        if dest.exists():
            shutil.rmtree(dest)
        scratch.rename(dest)
    except Exception:
        shutil.rmtree(scratch, ignore_errors=True)
        raise
    print(f"OK: libretro-common {pin['commit'][:7]} fetched into {dest}")
    return True


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dest", default=str(DEFAULT_DEST),
                        help="directory to hold the pinned tree")
    parser.add_argument("--repository",
                        help="git URL to fetch from instead of the pin's")
    parser.add_argument("--check", action="store_true",
                        help="verify the pinned header only; no network")
    args = parser.parse_args(argv)
    try:
        pin = load_pin()
        dest = Path(args.dest)
        if args.check:
            verify(dest, pin)
            print(f"OK: libretro-common {pin['commit'][:7]} at {dest}")
        else:
            fetch(dest, pin, args.repository)
    except PinError as err:
        print(f"fetch_headers: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
