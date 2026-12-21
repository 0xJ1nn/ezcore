#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception
"""The ezview control channel drives every controller port.

A four-pad session needs the scripted control channel to press a button for
player 2, 3 or 4, not only player 1: `press`/`hold` take an optional port and
`release` takes the same one, or a button released on the wrong player stays
held forever.

Checking the reply text alone would not prove the port was honoured. The
synthetic all-ports core reads buttons 0 and 9 on all four ports and packs
them into its button state: bit N = button 0 of player N+1. That state is part of its save state, so ezview's `save` command writes it
to slotN.state and this test reads the bits back: a hold on port 3 must show
up on port 3 and not on port 1, and a release on port 3 must clear it.

Runs only when an ezview build exists (EZVIEW_BIN or the runtime build tree);
the CI gate builds it with -DEZCORE_BUILD_EZVIEW=ON. No game content is
involved.
"""
from __future__ import annotations

import json
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RUNTIME = Path(__file__).resolve().parent.parent.parent

# The synthetic core's state is {frame_counter, button_state,
# audio_sample_counter, magic}; magic is its "SYNT" sentinel.
STATE_MAGIC = 0x53594E54
BUTTON_PORT_MASK = 0x0F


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

    def state(self, slot: int) -> dict:
        data = (self.root / "out" / f"slot{slot}.state").read_bytes()
        frame, buttons, audio, magic = struct.unpack("4I", data)
        self.assertEqual(magic, STATE_MAGIC, "not the synthetic core's state")
        return {"frame": frame, "buttons": buttons, "audio": audio}

    def test_a_hold_on_port_three_and_its_release_reach_the_core(self):
        replies = self.drive("hold b 6 3", "save 1",
                             "release b 3", "run 2", "save 2")
        self.assertTrue(all(r["ok"] for r in replies), replies)
        held = self.state(1)["buttons"] & BUTTON_PORT_MASK
        self.assertEqual(held, 1 << 2, "only player three holds the button")
        self.assertEqual(self.state(2)["buttons"] & BUTTON_PORT_MASK, 0,
                         "the release on port 3 cleared it")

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

    def test_port_selects_a_device(self):
        """`port <n> <device>` sets a port's device from the ids the core
        publishes, and a port the runtime does not keep is refused."""
        core = build_dir() / f"libsynth_controller_info_libretro{lib_suffix()}"
        if not core.is_file():
            self.skipTest(f"build the controller-info core first: {core}")
        self.core = core
        replies = self.drive("port 1 261", "port 5 1")
        self.assertTrue(replies[0]["ok"], replies[0])
        self.assertEqual((replies[0]["port"], replies[0]["device"]), (1, 261))
        self.assertFalse(replies[1]["ok"])
        self.assertIn("port", replies[1]["error"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
