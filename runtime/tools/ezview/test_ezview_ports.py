#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception
"""The ezview control channel drives every controller port.

A four-pad session needs the scripted control channel to press a button for
player 2, 3 or 4, not only player 1: `press`/`hold` take an optional port and
`release` takes the same one, or a button released on the wrong player stays
held forever.

Runs only when an ezview build exists (EZVIEW_BIN or the runtime build tree);
the CI gate builds it with -DEZCORE_BUILD_EZVIEW=ON. Uses the synthetic
all-ports core, which reports each port's button 0 through its audio sample.
No game content is involved.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RUNTIME = Path(__file__).resolve().parent.parent


def build_dir() -> Path:
    return Path(os.environ.get("EZPLAY_BUILD_DIR", RUNTIME / "build-linux"))


def ezview_bin() -> Path:
    override = os.environ.get("EZVIEW_BIN")
    if override:
        return Path(override)
    name = "ezview.exe" if os.name == "nt" else "ezview"
    return build_dir() / "tools" / "ezview" / name


def lib_suffix() -> str:
    return {"darwin": ".dylib", "win32": ".dll"}.get(sys.platform, ".so")


class EzviewPortsTest(unittest.TestCase):
    def setUp(self):
        if not ezview_bin().is_file():
            self.skipTest(f"build ezview first: {ezview_bin()}")
        self.core = build_dir() / f"libsynth_all_ports_libretro{lib_suffix()}"
        if not self.core.is_file():
            self.skipTest(f"build the all-ports core first: {self.core}")
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.content = self.root / "fixture.synth"
        self.content.write_text("Synthetic harness fixture. Not game content.\n")

    def tearDown(self):
        self.tmp.cleanup()

    def drive(self, *commands: str) -> list[dict]:
        script = "\n".join(commands) + "\nquit\n"
        proc = subprocess.run(
            [str(ezview_bin()), "--core", str(self.core),
             "--content", str(self.content), "--out", str(self.root / "out"),
             "--headless", "--control", "stdio"],
            input=script, capture_output=True, text=True, timeout=120)
        self.assertIn(proc.returncode, (0,), proc.stderr[-1500:])
        return [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]

    def test_a_press_names_the_port_it_drove(self):
        replies = self.drive("press a 4", "press a 4 3")
        self.assertEqual(replies[0]["port"], 1, "the default is player one")
        self.assertEqual(replies[1]["port"], 3)

    def test_a_port_outside_one_to_four_is_refused(self):
        replies = self.drive("press a 4 5")
        self.assertFalse(replies[0]["ok"])
        self.assertIn("port", replies[0]["error"])

    def test_release_takes_the_same_port(self):
        replies = self.drive("hold a 6 2", "release a 2")
        self.assertEqual(replies[0]["port"], 2)
        self.assertTrue(replies[1]["ok"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
