# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""The one libretro-common fetch: pinned commit, verified header, offline when present.

A clean checkout has no runtime/external/libretro-common, so every build path
that compiles the runtime runs scripts/fetch_headers.py. These cases run the
real script against a throwaway tree that has the script and a pin but no
headers, with a local file:// mirror standing in for the upstream repository:
no network is used, and the mirror is built here, so the test does not depend
on any machine's checkout.
"""
from __future__ import annotations

import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FETCH = ROOT / "scripts" / "fetch_headers.py"
REAL_PIN = ROOT / "runtime" / "libretro-common.json"


def git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo), "-c", "user.name=test",
         "-c", "user.email=test@example.invalid", *args],
        capture_output=True, text=True, check=True)
    return result.stdout.strip()


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class FetchHeadersTest(unittest.TestCase):
    def setUp(self):
        if shutil.which("git") is None:
            self.skipTest("git is not available")
        if not FETCH.is_file():
            self.fail("scripts/fetch_headers.py is missing: no build path "
                      "can fetch the pinned libretro-common")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        # A tree shaped like the repository, without runtime/external.
        (self.root / "scripts").mkdir()
        (self.root / "runtime").mkdir()
        shutil.copy(FETCH, self.root / "scripts" / FETCH.name)
        self.script = self.root / "scripts" / FETCH.name
        self.dest = self.root / "runtime" / "external" / "libretro-common"

        # The upstream repository, as a local mirror with two commits.
        self.mirror = self.root / "mirror"
        self.mirror.mkdir()
        git(self.mirror, "init", "-q", "-b", "main")
        header = self.mirror / "include" / "libretro.h"
        header.parent.mkdir()
        header.write_text("#define RETRO_ENVIRONMENT_TEST 1\n", encoding="utf-8")
        git(self.mirror, "add", "-A")
        git(self.mirror, "commit", "-qm", "first")
        self.pinned = git(self.mirror, "rev-parse", "HEAD")
        self.pinned_header = sha256(header)
        header.write_text(header.read_text(encoding="utf-8")
                          + "#define RETRO_ENVIRONMENT_TEST 2\n",
                          encoding="utf-8")
        git(self.mirror, "commit", "-qam", "second")
        self.newer = git(self.mirror, "rev-parse", "HEAD")

    def write_pin(self, commit: str, header_sha: str | None = None) -> None:
        pin = {
            "libretro_common": {
                "repository": "https://github.com/libretro/libretro-common.git",
                "commit": commit,
                "header": "include/libretro.h",
                "sha256": header_sha or self.pinned_header,
            }
        }
        (self.root / "runtime" / "libretro-common.json").write_text(
            json.dumps(pin), encoding="utf-8")

    def run_fetch(self, *args: str, mirror: bool = True):
        cmd = [sys.executable, str(self.script), "--dest", str(self.dest)]
        if mirror:
            cmd += ["--repository", self.mirror.as_uri()]
        return subprocess.run(cmd, capture_output=True, text=True)

    def test_fetch_restores_the_pinned_commit(self):
        self.write_pin(self.pinned)
        result = self.run_fetch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(git(self.dest, "rev-parse", "HEAD"), self.pinned)
        header = self.dest / "include" / "libretro.h"
        self.assertTrue(header.is_file())
        self.assertEqual(sha256(header), self.pinned_header)

    def test_a_wrong_commit_is_refused(self):
        # A commit the repository does not have: the fetch fails and nothing
        # is left behind that a later build could accept.
        self.write_pin("f" * 40)
        result = self.run_fetch()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("could not fetch", result.stderr)
        self.assertFalse(self.dest.exists(), "a failed fetch left a tree behind")

    def test_a_header_that_is_not_the_pin_is_refused(self):
        # The commit exists, but its header is not the pinned bytes: the pin
        # is both the commit and the file, and either mismatch is an error.
        self.write_pin(self.pinned, "0" * 64)
        result = self.run_fetch()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("not the pinned header", result.stderr)
        self.assertFalse(self.dest.exists(), "a failed fetch left a tree behind")

    def test_a_present_tree_is_used_without_network(self):
        self.write_pin(self.pinned)
        self.assertEqual(self.run_fetch().returncode, 0)
        # No mirror reachable: a second run must not need one.
        result = self.run_fetch(mirror=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("already", result.stdout)
        self.assertEqual(git(self.dest, "rev-parse", "HEAD"), self.pinned)

    def test_a_tampered_header_is_replaced(self):
        self.write_pin(self.pinned)
        self.assertEqual(self.run_fetch().returncode, 0)
        header = self.dest / "include" / "libretro.h"
        header.write_text("#define RETRO_ENVIRONMENT_TEST 99\n", encoding="utf-8")
        result = self.run_fetch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(sha256(header), self.pinned_header)

    def test_a_folder_with_other_files_is_never_erased(self):
        self.write_pin(self.pinned)
        self.dest.mkdir(parents=True)
        keep = self.dest / "notes.txt"
        keep.write_text("mine", encoding="utf-8")
        result = self.run_fetch()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("left untouched", result.stderr)
        self.assertEqual(keep.read_text(encoding="utf-8"), "mine")

    def test_the_real_pin_names_one_full_commit(self):
        pin = json.loads(REAL_PIN.read_text(encoding="utf-8"))["libretro_common"]
        self.assertRegex(pin["commit"], r"^[0-9a-f]{40}$")
        self.assertTrue(pin["repository"].startswith("https://"))
        self.assertEqual(pin["header"], "include/libretro.h")
        self.assertRegex(pin["sha256"], r"^[0-9a-f]{64}$")


if __name__ == "__main__":
    unittest.main()
