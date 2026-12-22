#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception
"""End-to-end checks for the ezplay harness.

Runs ezplay against the deterministic synthetic core: no ROM, BIOS or game
content is involved. The harness must emit a JSON result with every check the
play spec defines, and must fail loudly on arguments it cannot honour.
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
APP = RUNTIME.parent


def build_dir() -> Path:
    return Path(os.environ.get("EZPLAY_BUILD_DIR", RUNTIME / "build-linux"))


def ezplay_bin() -> Path:
    # The build drops a bare `ezplay` on POSIX and `ezplay.exe` on Windows.
    return build_dir() / ("ezplay.exe" if os.name == "nt" else "ezplay")


def lib_suffix() -> str:
    """Shared-library suffix for the host, matching CMake's naming."""
    return {"darwin": ".dylib", "win32": ".dll"}.get(sys.platform, ".so")


def synth_core() -> Path:
    candidates = [
        Path(os.environ.get("EZPLAY_CORE",
                            build_dir() / f"libsynth_libretro{lib_suffix()}")),
        APP / "native" / "cores-linux-x64" / "synth" / "synth_libretro.so",
    ]
    for c in candidates:
        if c.exists():
            return c
    return candidates[0]


def joystick_core() -> Path:
    override = os.environ.get("EZCORE_JOYSTICK_CORE")
    if override:
        return Path(override)
    return APP / "native" / "cores-linux-x64" / "joystick" / "joystick_libretro.so"


class EzplayTest(unittest.TestCase):
    def test_source_exists(self):
        self.assertTrue((RUNTIME / "test" / "ezplay.c").is_file(),
                        "runtime/test/ezplay.c has not been added")

    def test_harness_runs_synth_spec(self):
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        self.assertTrue(synth_core().is_file(), f"build the synthetic core: {synth_core()}")
        spec = RUNTIME / "test" / "ezplay_spec_synth.json"
        self.assertTrue(spec.is_file(), "the synthetic spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec),
                 "--cheat", "0101ABCD"],
                capture_output=True, text=True, timeout=600)
        self.assertEqual(proc.returncode, 0,
                         f"ezplay failed: {proc.stdout[-2000:]}\n{proc.stderr[-2000:]}")
        result = json.loads(proc.stdout)
        self.assertEqual(result["schema"], 1)
        self.assertEqual(result["system"], "synth")
        self.assertIn("frame_checkpoints", result)
        self.assertTrue(result["frame_checkpoints"])
        for cp in result["frame_checkpoints"]:
            self.assertEqual(len(cp["sha256"]), 64)
            self.assertGreaterEqual(cp["colours"], 1)
        self.assertGreater(result["audio"]["total_samples"], 0)
        self.assertGreater(result["audio"]["rms"], 0.0)
        # A core cannot fast-forward faster than it runs flat out.
        self.assertGreater(result["speed"]["unpaced_fps"],
                           result["fast_forward"]["4x"] * 60)
        self.assertGreater(result["speed"]["realtime_ratio"], 0.0)
        self.assertEqual(result["save_state"]["verdict"], "PASS")
        self.assertEqual(result["save_state"]["mismatches"], 0)
        # The synthetic core has no SRAM, so the battery save is skipped.
        self.assertEqual(result["battery_save"]["verdict"], "SKIP")
        # The synthetic core exposes both cheat hooks and marks the frame.
        self.assertEqual(result["cheat"]["verdict"], "PASS")
        self.assertTrue(result["cheat"]["frame_changed"])
        self.assertGreaterEqual(result["fast_forward"]["2x"], 1.0)
        self.assertGreaterEqual(result["fast_forward"]["4x"], 1.0)
        self.assertEqual(result["verdict"], "PASS")

    def test_serialize_failure_keeps_frame_and_audio_evidence(self):
        """A failed snapshot is one check, not a reason to discard the session."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_save_fail_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the save-failing core: {core}")
        spec = {
            "system": "synth",
            "frames": 120,
            "input": [{"at": 20, "press": ["a"], "hold": 6},
                      {"at": 40, "press": ["start"], "hold": 6}],
            "checks": {"video_changes_after_input": False, "min_colours": 1,
                       "audio_rms_min": 0.005, "speed_min": 0,
                       "save_state_roundtrip": True,
                       "battery_save_roundtrip": "n/a",
                       "fast_forward": {}, "cheat": False},
        }
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=120)
        result = json.loads(proc.stdout)
        self.assertIn("retro_serialize() failed", result["save_state"]["reason"])
        self.assertEqual(result["save_state"]["verdict"], "FAIL")
        self.assertEqual(result["checks"]["save_state_roundtrip"], "FAIL")
        # The rest of the session still produced real evidence.
        self.assertTrue(result["frame_checkpoints"])
        self.assertGreater(result["audio"]["total_samples"], 0)
        self.assertGreater(result["audio"]["rms"], 0.0)
        self.assertEqual(result["checks"]["min_colours"], "PASS")
        self.assertEqual(result["verdict"], "FAIL")

    def _gate_result(self, core_name, checks, spec_frames=120, extra=None):
        """Run ezplay with one gate enabled and return its JSON result."""
        core = build_dir() / f"lib{core_name}_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the {core_name} core: {core}")
        base = {"video_changes_after_input": False, "min_colours": 1,
                "audio_rms_min": 0.005, "speed_min": 0,
                "save_state_roundtrip": "n/a",
                "battery_save_roundtrip": "n/a",
                "fast_forward": {}, "cheat": False}
        base.update(checks)
        spec = {
            "system": "synth",
            "frames": spec_frames,
            "input": [{"at": 20, "press": ["a"], "hold": 6},
                      {"at": 40, "press": ["start"], "hold": 6}],
            "checks": base,
        }
        if extra:
            spec.update(extra)
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=600)
        return proc, json.loads(proc.stdout)

    def test_reset_gate_passes_on_a_core_that_restarts(self):
        """A soft reset must return the core to the frame a fresh session shows."""
        _, result = self._gate_result("synth", {"reset": True})
        self.assertEqual(result["reset"]["verdict"], "PASS",
                         result["reset"]["reason"])
        self.assertEqual(result["checks"]["reset"], "PASS")

    def test_reset_gate_fails_on_a_core_that_ignores_it(self):
        """A core that accepts retro_reset and does nothing must not pass."""
        _, result = self._gate_result("synth_reset_ignored", {"reset": True})
        self.assertEqual(result["reset"]["verdict"], "FAIL")
        self.assertEqual(result["checks"]["reset"], "FAIL")
        self.assertEqual(result["verdict"], "FAIL")

    def test_option_change_gate_sees_a_mid_session_change(self):
        """Half the frames run with one value, then the other: the picture must move."""
        _, result = self._gate_result(
            "synth_option_tint",
            {"option_change": {"key": "tint", "from": "off", "to": "on"}})
        self.assertEqual(result["option_change"]["verdict"], "PASS",
                         result["option_change"]["reason"])
        self.assertEqual(result["checks"]["option_change"], "PASS")

    def test_option_change_gate_fails_when_the_core_caches_the_value(self):
        """A core that reads its option once at load time never sees the change."""
        _, result = self._gate_result(
            "synth_option_cached",
            {"option_change": {"key": "tint", "from": "off", "to": "on"}})
        self.assertEqual(result["option_change"]["verdict"], "FAIL")
        self.assertEqual(result["checks"]["option_change"], "FAIL")

    def test_option_change_gate_refuses_a_core_that_varies_between_runs(self):
        """Two identical runs must agree, or the option's effect cannot be told
        from the core's own noise."""
        _, result = self._gate_result(
            "synth_nondeterministic",
            {"option_change": {"key": "tint", "from": "off", "to": "on"}})
        self.assertEqual(result["option_change"]["verdict"], "FAIL")
        self.assertIn("does not run the same way twice",
                      result["option_change"]["reason"])
        self.assertEqual(result["checks"]["option_change"], "FAIL")

    def test_save_cycles_gate_passes_when_state_survives(self):
        """A hundred save/load round trips must replay every frame identically."""
        _, result = self._gate_result("synth", {"save_cycles": True})
        self.assertEqual(result["save_cycles"]["verdict"], "PASS",
                         result["save_cycles"]["reason"])
        self.assertEqual(result["save_cycles"]["cycles"], 100)
        self.assertEqual(result["save_cycles"]["mismatches"], 0)
        self.assertEqual(result["checks"]["save_cycles"], "PASS")

    def test_save_cycles_gate_fails_when_state_does_not_survive(self):
        """A snapshot that restores the wrong state must be caught."""
        _, result = self._gate_result("synth_save_diverge", {"save_cycles": True})
        self.assertEqual(result["save_cycles"]["verdict"], "FAIL")
        self.assertGreater(result["save_cycles"]["mismatches"], 0)
        self.assertEqual(result["checks"]["save_cycles"], "FAIL")

    def test_controller_devices_reach_the_core(self):
        """A spec's device per port must be what the core runs that port as."""
        paddle = (1 + 1) << 8 | 5  # RETRO_DEVICE_SUBCLASS(RETRO_DEVICE_ANALOG, 1)
        joypad_result = self._gate_result(
            "synth_controller_info", {},
            extra={"controller_devices": [1, 1, 1, 1]})[1]
        other_result = self._gate_result(
            "synth_controller_info", {},
            extra={"controller_devices": {"0": paddle, "1": 2}})[1]
        self.assertEqual(joypad_result["verdict"], "PASS")
        self.assertEqual(other_result["verdict"], "PASS")
        # The frame is what the core rendered, and it differs once the ports
        # run as different devices (the fixture marks every frame with them).
        self.assertNotEqual(joypad_result["frame_checkpoints"][0]["sha256"],
                            other_result["frame_checkpoints"][0]["sha256"])

    def test_controller_device_the_core_does_not_export_is_reported(self):
        """A spec asking a device of a core without the setter must not pass."""
        core = build_dir() / f"libsynth_no_port_device_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the core: {core}")
        spec = {"system": "synth", "frames": 30,
                "controller_devices": [2, 0, 0, 0],
                "checks": {"min_colours": 1}}
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 11)
        self.assertIn("did not take device", proc.stderr)

    def test_unknown_check_key_is_refused(self):
        """A typo used to turn a gate into a silent PASS; it must be an error."""
        core = build_dir() / f"libsynth_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the synthetic core: {core}")
        spec = {"system": "synth", "frames": 120,
                "checks": {"min_colours": 1, "save_cycle": True}}
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 10)
        self.assertIn("unknown check 'save_cycle'", proc.stderr)

    def _save_state_result(self, core_name, spec_frames=120):
        core = build_dir() / f"lib{core_name}_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the {core_name} core: {core}")
        spec = {
            "system": "synth",
            "frames": spec_frames,
            "input": [{"at": 20, "press": ["a"], "hold": 6},
                      {"at": 40, "press": ["start"], "hold": 6}],
            "checks": {"video_changes_after_input": False, "min_colours": 1,
                       "audio_rms_min": 0.005, "speed_min": 0,
                       "save_state_roundtrip": True,
                       "battery_save_roundtrip": "n/a",
                       "fast_forward": {}, "cheat": False},
        }
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=120)
        return json.loads(proc.stdout)

    def test_save_size_is_available_after_the_first_frame(self):
        """A core that starts its engine on frame one still has save states."""
        result = self._save_state_result("synth_lazy_save")
        self.assertEqual(result["save_state"]["verdict"], "PASS",
                         result["save_state"]["reason"])
        self.assertGreater(result["save_state"]["size"], 0)
        self.assertEqual(result["save_state"]["mismatches"], 0)
        self.assertGreaterEqual(result["save_state"]["frames_compared"], 60)
        self.assertEqual(result["checks"]["save_state_roundtrip"], "PASS")

    def test_save_size_is_re_read_at_the_save_point(self):
        """A snapshot that grows after boot must still be taken, not refused.

        DOSBox-pure reports a small size at boot and a larger one once content
        is mounted; reusing the boot size makes retro_serialize refuse a state
        the core can produce.
        """
        result = self._save_state_result("synth_growing_save")
        self.assertEqual(result["save_state"]["verdict"], "PASS",
                         result["save_state"]["reason"])
        self.assertEqual(result["save_state"]["mismatches"], 0)
        self.assertGreaterEqual(result["save_state"]["frames_compared"], 60)
        self.assertEqual(result["checks"]["save_state_roundtrip"], "PASS")

    def test_core_without_serialization_still_fails(self):
        """Asking later must not turn a core with no save states into a pass."""
        result = self._save_state_result("synth_no_save")
        self.assertEqual(result["save_state"]["verdict"], "FAIL")
        self.assertIn("returned 0", result["save_state"]["reason"])
        self.assertEqual(result["save_state"]["size"], 0)

    def test_first_frame_after_snapshot_load_may_settle(self):
        """A render surface outside the snapshot may differ on one frame."""
        result = self._save_state_result("synth_volatile_frame")
        self.assertEqual(result["save_state"]["verdict"], "PASS",
                         result["save_state"]["reason"])
        self.assertEqual(result["save_state"]["mismatches"], 0)
        self.assertGreaterEqual(result["save_state"]["frames_compared"], 60)

    def test_settling_window_handles_two_volatile_frames(self):
        """A bounded settling window covers more than one transient frame."""
        result = self._save_state_result("synth_volatile_frames2")
        self.assertEqual(result["save_state"]["verdict"], "PASS",
                         result["save_state"]["reason"])
        self.assertEqual(result["save_state"]["mismatches"], 0)
        self.assertGreaterEqual(result["save_state"]["frames_compared"], 60)

    def test_settling_frame_does_not_hide_a_wrong_state(self):
        """Sixty compared frames must still catch a genuinely wrong snapshot."""
        result = self._save_state_result("synth_save_diverge")
        self.assertEqual(result["save_state"]["verdict"], "FAIL")
        self.assertGreater(result["save_state"]["mismatches"], 0)

    def test_audio_rms_uses_the_release_frame_window(self):
        """The spec measures RMS from the last event's release, not boot audio."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_audio_head_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the audio-window core: {core}")
        spec = {
            "system": "synth",
            "frames": 120,
            "input": [{"at": 20, "press": ["a"], "hold": 6},
                      {"at": 40, "press": ["start"], "hold": 6}],
            "checks": {"video_changes_after_input": False, "min_colours": 1,
                       "audio_rms_min": 0.005, "speed_min": 0,
                       "save_state_roundtrip": "n/a",
                       "battery_save_roundtrip": "n/a",
                       "fast_forward": {}, "cheat": False},
        }
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 11, proc.stdout[-1000:] + proc.stderr[-500:])
        result = json.loads(proc.stdout)
        self.assertEqual(result["audio"]["rms"], 0.0)
        self.assertEqual(result["checks"]["audio_rms"], "FAIL")

    def _spec_result(self, core_name, checks=None, input_events=None,
                     spec_frames=240):
        """Run ezplay on one fixture core with a spec built here.

        The default route presses one button for six frames at frame 20 and
        another at frame 120, so an event's reaction window ends well before
        the route does.
        """
        core = build_dir() / f"lib{core_name}_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the {core_name} core: {core}")
        base = {"video_changes_after_input": False, "min_colours": 1,
                "audio_rms_min": "n/a", "speed_min": 0,
                "save_state_roundtrip": "n/a",
                "battery_save_roundtrip": "n/a",
                "fast_forward": {}, "cheat": False}
        base.update(checks or {})
        spec = {
            "system": "synth",
            "frames": spec_frames,
            "input": input_events if input_events is not None else [
                {"at": 20, "press": ["a"], "hold": 6},
                {"at": 120, "press": ["start"], "hold": 6}],
            "checks": base,
        }
        with tempfile.TemporaryDirectory() as d:
            spec_path = Path(d) / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            content = Path(d) / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", d, "--save-dir", d, "--spec", str(spec_path)],
                capture_output=True, text=True, timeout=600)
        return proc, json.loads(proc.stdout)

    def test_an_animated_picture_that_ignores_input_does_not_react(self):
        """Every frame differs from the last, so "changed" alone proves nothing."""
        _, result = self._spec_result(
            "synth_play_animated_ignores_input",
            {"video_changes_after_input": True})
        for event in result["input_events"]:
            self.assertFalse(event["reacted"], event)
            self.assertEqual(event["first_difference_frame"], -1)
            self.assertEqual(event["control"], "PASS")
        self.assertEqual(result["checks"]["video_changes_after_input"], "FAIL")
        self.assertEqual(result["verdict"], "FAIL")

    def test_a_reaction_five_frames_after_the_release_passes(self):
        """The reaction window covers frames after the release, not just one."""
        _, result = self._spec_result(
            "synth_play_reacts_late", {"video_changes_after_input": True})
        first = result["input_events"][0]
        self.assertTrue(first["reacted"], first)
        # Five frames after the release at frame 26, which is past the one
        # frame the old check looked at.
        self.assertEqual(first["first_difference_frame"], 20 + 6 + 5)
        self.assertGreater(first["first_difference_frame"], 20 + 6)
        self.assertEqual(first["control"], "PASS")
        self.assertEqual(result["checks"]["video_changes_after_input"], "PASS")

    def test_a_still_picture_that_reacts_at_once_passes(self):
        _, result = self._spec_result(
            "synth_play_reacts_at_once", {"video_changes_after_input": True})
        first = result["input_events"][0]
        self.assertTrue(first["reacted"], first)
        self.assertEqual(first["first_difference_frame"], 20)
        self.assertEqual(result["checks"]["video_changes_after_input"], "PASS")

    def test_a_core_that_differs_from_run_to_run_is_not_reproducible(self):
        """Two runs of the same input must agree before a reaction is judged."""
        _, result = self._spec_result(
            "synth_play_run_varies", {"video_changes_after_input": True})
        for event in result["input_events"]:
            self.assertEqual(event["control"], "not reproducible", event)
            self.assertFalse(event["reacted"], event)
            self.assertTrue(event["control_reason"])
        self.assertEqual(result["checks"]["video_changes_after_input"], "FAIL")
        self.assertEqual(result["verdict"], "FAIL")

    def test_a_pure_dc_output_fails_the_sound_check(self):
        """A constant offset is silence with a level, not sound."""
        _, result = self._spec_result(
            "synth_play_audio_dc", {"audio_rms_min": 0.005})
        self.assertLess(result["audio"]["rms"], 0.005)
        self.assertGreater(result["audio"]["dc_offset"], 0.4)
        self.assertEqual(result["checks"]["audio_rms"], "FAIL")

    def test_a_dc_output_with_a_real_tone_passes(self):
        _, result = self._spec_result(
            "synth_play_audio_dc_tone", {"audio_rms_min": 0.005})
        self.assertGreater(result["audio"]["rms"], 0.005)
        self.assertGreater(result["audio"]["dc_offset"], 0.4)
        self.assertEqual(result["checks"]["audio_rms"], "PASS")

    def test_a_slow_ramp_of_the_level_fails_the_sound_check(self):
        """A drift carries power but is not audible, so a mean-removed window
        is not enough: the offset moves inside every window."""
        _, result = self._spec_result(
            "synth_play_audio_ramp", {"audio_rms_min": 0.005})
        self.assertLess(result["audio"]["rms"], 0.005)
        self.assertEqual(result["checks"]["audio_rms"], "FAIL")

    def test_a_tone_on_top_of_the_ramp_passes(self):
        _, result = self._spec_result(
            "synth_play_audio_ramp_tone", {"audio_rms_min": 0.005})
        self.assertGreater(result["audio"]["rms"], 0.005)
        self.assertEqual(result["checks"]["audio_rms"], "PASS")

    def test_binary_finds_runtime_staged_beside_it(self):
        """The adb driver stages the runtime next to ezplay; no absolute path exists on device."""
        binary = ezplay_bin()
        self.assertTrue(binary.is_file(), f"build ezplay first: {binary}")
        if not sys.platform.startswith("linux"):
            self.skipTest("readelf check runs on the Linux build host")
        dynamic = subprocess.run(["readelf", "-d", str(binary)],
                                 capture_output=True, text=True, timeout=60)
        self.assertEqual(dynamic.returncode, 0, dynamic.stderr)
        self.assertIn("$ORIGIN", dynamic.stdout,
                      "ezplay must resolve libezcore_runtime.so beside itself")

    def test_foreign_content_is_rejected(self):
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_synth.json"
        with tempfile.TemporaryDirectory() as d:
            wrong = Path(d) / "foreign.nes"
            wrong.write_bytes(b"\x00" * 64)
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(wrong),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 12, proc.stdout[-1000:])
        result = json.loads(proc.stdout)
        self.assertEqual(result["verdict"], "FAIL")
        self.assertIn("content", result["error"].lower())

    def test_unsupported_content_names_the_accepted_formats(self):
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_psx_reject.json"
        self.assertTrue(spec.is_file(), "the disc-system spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            unsupported = Path(d) / "program.exe"
            unsupported.write_text("Synthetic harness fixture. Not game content.\n")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(unsupported),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 12,
                         f"ezplay output: {proc.stdout[-1000:]}\n{proc.stderr[-1000:]}")
        result = json.loads(proc.stdout)
        self.assertEqual(result["verdict"], "FAIL")
        diagnostic = result.get("error", "") + " " + proc.stderr
        self.assertIn("unsupported", diagnostic.lower())
        self.assertIn(".exe", diagnostic)
        self.assertIn("psx", diagnostic)
        for accepted in (".cue", ".bin", ".chd"):
            self.assertIn(accepted, diagnostic)

    def _legacy_core(self, zero: bool = False, erased: bool = False) -> Path:
        name = ("synth_legacy_sram_erased" if erased else
                "synth_legacy_sram_zero" if zero else "synth_legacy_sram")
        return build_dir() / f"lib{name}_libretro{lib_suffix()}"

    def _battery_spec(self, tmp: Path) -> Path:
        spec = json.loads((RUNTIME / "test" / "ezplay_spec_synth.json")
                          .read_text(encoding="utf-8"))
        spec["checks"]["battery_save_roundtrip"] = True
        path = tmp / "battery-spec.json"
        path.write_text(json.dumps(spec), encoding="utf-8")
        return path

    def _run_legacy(self, core: Path, spec: Path, tmp: Path):
        content = tmp / "fixture.synth"
        content.write_text("Synthetic harness fixture. Not game content.\n",
                           encoding="utf-8")
        return subprocess.run(
            [str(ezplay_bin()), "--core", str(core), "--content", str(content),
             "--system-dir", str(tmp), "--save-dir", str(tmp),
             "--spec", str(spec)],
            capture_output=True, text=True, timeout=600)

    def _run_battery(self, core: Path, spec: Path, save_dir: Path,
                     system_dir: Path):
        """One ezplay run whose save and system directories are separate."""
        content = save_dir / "fixture.synth"
        content.write_text("Synthetic harness fixture. Not game content.\n",
                           encoding="utf-8")
        return subprocess.run(
            [str(ezplay_bin()), "--core", str(core), "--content", str(content),
             "--system-dir", str(system_dir), "--save-dir", str(save_dir),
             "--spec", str(spec)],
            capture_output=True, text=True, timeout=600)

    def _no_input_spec(self, tmp: Path) -> Path:
        """A battery spec whose route presses nothing, so it writes no save."""
        spec = self._battery_spec(tmp)
        doc = json.loads(spec.read_text(encoding="utf-8"))
        doc["input"] = []
        doc["frames"] = 120
        spec.write_text(json.dumps(doc), encoding="utf-8")
        return spec

    def test_battery_check_leaves_the_caller_save_dir_alone(self):
        """The battery check must not delete or change other saves.

        It proves its evidence in a folder of its own, so an unrelated file
        and another game's save in --save-dir are still there, byte for
        byte, after a run that has a battery check.
        """
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = self._legacy_core()
        self.assertTrue(core.is_file(), f"build the legacy-SRAM core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            save_dir = tmp / "save"
            save_dir.mkdir()
            unrelated = save_dir / "notes.txt"
            unrelated.write_text("not a save\n", encoding="utf-8")
            other_game = save_dir / "other-game.srm"
            other_game.write_bytes(bytes(range(256)) * 4)
            before = {p.name: p.read_bytes() for p in (unrelated, other_game)}
            proc = self._run_battery(core, self._battery_spec(tmp), save_dir,
                                     tmp / "system")
            kept = {p.name: (p.read_bytes() if p.exists() else None)
                    for p in (unrelated, other_game)}
        self.assertIn('"battery_save"', proc.stdout,
                      f"ezplay: {proc.stdout[-1000:]}\n{proc.stderr[-1000:]}")
        self.assertEqual(before, kept,
                         "the battery check deleted or changed files it did not create")

    def test_battery_check_ignores_an_inherited_save(self):
        """A route that writes no save must FAIL, even with a valid .srm there.

        The runtime restores <game>.srm before the core's first frame. If the
        battery session inherited the caller's save directory, the round trip
        would pass on that restored save without the route ever saving.
        """
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        # This core's save region is erased until a save runs, so a pass can
        # only come from a save that was there before the route started.
        core = build_dir() / f"libsynth_late_sram_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the late-SRAM core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            save_dir = tmp / "save"
            save_dir.mkdir()
            # A save that a previous run of this very game left behind, at the
            # region's full size so the runtime restores it. Its bytes sit
            # where this route writes nothing, so the restored region stays
            # varied and looks like real battery evidence.
            inherited = bytearray(4096)
            inherited[2048] = 0x5A
            inherited[2049] = 0xA5
            (save_dir / "fixture.srm").write_bytes(bytes(inherited))
            proc = self._run_battery(core, self._no_input_spec(tmp), save_dir,
                                     tmp / "system")
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "FAIL",
                         "a restored save passed as battery evidence")
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "FAIL")

    def test_battery_check_ignores_inherited_file_saves(self):
        """The same for a core that keeps its save as files in a per-game folder."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_file_save_input_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the file-save core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            save_dir = tmp / "save"
            folder = save_dir / "fixture"
            folder.mkdir(parents=True)
            # What a previous run left behind: the file in the per-game folder
            # and the runtime's archive of it beside the folder.
            member = b"EZFS" + bytes(range(60))
            (folder / "fixture.synth.srm").write_bytes(member)
            (save_dir / "fixture.srm").write_bytes(
                len(b"fixture.synth.srm").to_bytes(4, "little") +
                b"fixture.synth.srm" + len(member).to_bytes(8, "little") + member)
            proc = self._run_battery(core, self._no_input_spec(tmp), save_dir,
                                     tmp / "system")
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "FAIL",
                         "an inherited per-game folder passed as battery evidence")
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "FAIL")

    def test_directory_load_location_reaches_the_core(self):
        """A container's expanded location must be handed to the core."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_dir_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the directory core first: {core}")
        spec = json.loads((RUNTIME / "test" / "ezplay_spec_synth.json")
                          .read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            content = tmp / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            location = tmp / "expanded"
            location.mkdir()
            (location / "SYNTH-DIR-MARKER").write_text("ready\n", encoding="utf-8")
            spec_path = tmp / "spec.json"
            spec_path.write_text(json.dumps(spec), encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", str(tmp), "--save-dir", str(tmp),
                 "--spec", str(spec_path), "--load-path", str(location)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0,
                         f"ezplay did not use the expanded location: {proc.stderr[-1500:]}")
        result = json.loads(proc.stdout)
        self.assertEqual(result["verdict"], "PASS")
        self.assertGreater(result["audio"]["total_samples"], 0)
        self.assertEqual(result["checks"]["min_colours"], "PASS")

    def test_battery_reads_legacy_sram(self):
        """SRAM exposed only via retro_get_memory_data must round-trip."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = self._legacy_core()
        self.assertTrue(core.is_file(), f"build the legacy-SRAM core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            proc = self._run_legacy(core, self._battery_spec(tmp), tmp)
        self.assertEqual(proc.returncode, 0,
                         f"ezplay: {proc.stdout[-1500:]}\n{proc.stderr[-1500:]}")
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "PASS", battery.get("reason"))
        self.assertGreater(battery["bytes"], 0)
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "PASS")

    def test_zero_filled_sram_is_not_battery_evidence(self):
        """A zero-filled legacy SRAM region must not pass the battery gate."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = self._legacy_core(zero=True)
        self.assertTrue(core.is_file(), f"build the zero-SRAM core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            proc = self._run_legacy(core, self._battery_spec(tmp), tmp)
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "FAIL")
        self.assertEqual(battery["bytes"], 0)
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "FAIL")

    def test_erased_flash_is_not_battery_evidence(self):
        """An all-0xFF save region is erased flash, not a gameplay write."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = self._legacy_core(erased=True)
        self.assertTrue(core.is_file(), f"build the erased-SRAM core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            proc = self._run_legacy(core, self._battery_spec(tmp), tmp)
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "FAIL")
        self.assertEqual(battery["bytes"], 0)
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "FAIL")

    def test_file_based_save_survives_a_restart(self):
        """A core that saves by file, with no battery memory, must pass.

        The SNES core is one: it writes <game>.srm into the save directory and
        returns no SAVE_RAM. The harness proves the save by writing it,
        unloading, wiping the folder and reloading, then comparing what the
        runtime's backup put back.
        """
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_file_save_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the file-save core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            proc = self._run_legacy(core, self._battery_spec(tmp), tmp)
        self.assertEqual(proc.returncode, 0,
                         f"ezplay: {proc.stdout[-1500:]}\n{proc.stderr[-1500:]}")
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "PASS", battery.get("reason"))
        self.assertGreater(battery["bytes"], 0)
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "PASS")

    def test_battery_session_runs_scripted_input(self):
        """Battery evidence must include the spec's scripted button presses.

        This fixture's save RAM stays erased until the scripted button press
        at frame 180. A battery check that stops at frame 120 cannot see it.
        """
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_input_sram_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the input-SRAM core first: {core}")
        spec = RUNTIME / "test" / "ezplay_spec_input_sram.json"
        self.assertTrue(spec.is_file(), "the input-SRAM spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            content = tmp / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", str(tmp), "--save-dir", str(tmp),
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=600)
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "PASS",
                         f"battery check skipped the scripted input: {battery.get('reason')}")
        self.assertGreater(battery["bytes"], 0)
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "PASS")

    def test_battery_session_runs_the_whole_route(self):
        """Battery evidence must read the save after the route, not at the release.

        This fixture's save copy starts a few frames after the button is
        released and takes longer still, so a session that stops at the
        release reads an erased region. The save file the runtime restores
        would hide that in a plain round trip, so the check is the region the
        saving session read: it must hold the finished save.
        """
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_late_sram_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the late-SRAM core first: {core}")
        spec = RUNTIME / "test" / "ezplay_spec_late_sram.json"
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            content = tmp / "fixture.synth"
            content.write_text("Synthetic harness fixture. Not game content.\n",
                               encoding="utf-8")
            proc = subprocess.run(
                [str(ezplay_bin()), "--core", str(core), "--content", str(content),
                 "--system-dir", str(tmp / "system"), "--save-dir", str(tmp / "save"),
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=600)
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "PASS",
                         f"the battery check did not see the finished save: {battery.get('reason')}")
        self.assertGreater(battery["bytes"], 0)
        self.assertEqual(result["checks"]["battery_save_roundtrip"], "PASS")

    def test_battery_failure_names_that_nothing_was_kept(self):
        """A route with no save must say so, and must not claim a mismatch.

        The empty save folder is the same whether the core never saved or
        saved where the frontend does not persist; the result names the
        first case instead of "save memory differs", which would send a
        reader looking for a restore bug that is not there.
        """
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libsynth_file_save_input_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the file-save core first: {core}")
        with tempfile.TemporaryDirectory() as d:
            tmp = Path(d)
            (tmp / "save").mkdir()
            proc = self._run_battery(core, self._no_input_spec(tmp), tmp / "save",
                                     tmp / "system")
        result = json.loads(proc.stdout)
        battery = result["battery_save"]
        self.assertEqual(battery["verdict"], "FAIL")
        self.assertEqual(battery["reason"],
                         "the core wrote no save file this route could keep")

    def test_watara_sv_content_is_accepted(self):
        """Supervision cartridges use .sv; the manifest lists it as supported."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_watara.json"
        self.assertTrue(spec.is_file(), "the watara spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "fixture.sv"
            content.write_text("Synthetic harness fixture. Not game content.\n")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=600)
        self.assertEqual(proc.returncode, 0,
                         f"ezplay refused a .sv cartridge: {proc.stdout[-1000:]}"
                         f"\n{proc.stderr[-1000:]}")
        result = json.loads(proc.stdout)
        self.assertEqual(result["system"], "watara")
        self.assertEqual(result["verdict"], "PASS")

    def test_watara_foreign_content_is_rejected(self):
        """Adding .sv must not open the gate to unrelated cartridges."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_watara.json"
        with tempfile.TemporaryDirectory() as d:
            wrong = Path(d) / "foreign.nes"
            wrong.write_bytes(b"\x00" * 64)
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(wrong),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 12, proc.stdout[-1000:])
        result = json.loads(proc.stdout)
        self.assertEqual(result["verdict"], "FAIL")
        self.assertIn("unsupported content", result["error"].lower())

    def test_snes_cartridge_suffix_is_accepted(self):
        """The harness must accept the widespread .smc cartridge suffix."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_snes_suffix.json"
        self.assertTrue(spec.is_file(), "the suffix spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "fixture.smc"
            content.write_text("Synthetic harness fixture. Not game content.\n")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120)
        self.assertNotEqual(proc.returncode, 12,
                            f"harness refused a .smc cartridge: {proc.stdout[-800:]}"
                            f"\n{proc.stderr[-800:]}")
        result = json.loads(proc.stdout)
        self.assertNotIn("unsupported content", (result.get("error") or "").lower())

    def test_indexed_filename_suffix_is_accepted(self):
        """A snapshot's trailing __N copy index is not part of the file type."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_atari_suffix.json"
        self.assertTrue(spec.is_file(), "the indexed-suffix spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "fixture.a26__0"
            content.write_text("Synthetic harness fixture. Not game content.\n")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120)
        self.assertNotEqual(proc.returncode, 12,
                            f"harness refused an indexed cartridge: {proc.stdout[-800:]}"
                            f"\n{proc.stderr[-800:]}")
        result = json.loads(proc.stdout)
        self.assertNotIn("unsupported content", (result.get("error") or "").lower())

    def test_joystick_core_accepts_indexed_snapshot_name(self):
        """A copy index after the file type must not stop the core loading."""
        core = joystick_core()
        if not core.is_file():
            self.skipTest(f"build the joystick core first: {core}")
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        spec = RUNTIME / "test" / "ezplay_spec_atari_load.json"
        self.assertTrue(spec.is_file(), "the core load spec fixture is missing")
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "fixture.a26__0"
            # Invented, silent image bytes: this checks filename handling,
            # not the quality of any particular game.
            content.write_bytes(bytes(4096))
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(core),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=180)
        self.assertNotEqual(proc.returncode, 12,
                            f"harness refused an indexed snapshot: {proc.stdout[-800:]}")
        self.assertNotIn("unrecognized",
                         (proc.stderr + (proc.stdout or "")).lower(),
                         "the core rejected the copy index as a file type")
        result = json.loads(proc.stdout)
        self.assertTrue(result["core"], "the core never identified itself")
        self.assertTrue(result["frame_checkpoints"],
                        "no play checkpoints were produced after loading")

    def test_bad_arguments_are_rejected(self):
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        proc = subprocess.run([str(ezplay_bin()), "--core", "x"],
                              capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 10)
        self.assertIn("missing", (proc.stderr + proc.stdout).lower())


    def test_empty_content_is_a_fail_verdict_with_json(self):
        """An empty file is refused with the same JSON shape as any other
        refusal: the app reads stdout, not just the exit code."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        self.assertTrue(synth_core().is_file(), f"build the synthetic core: {synth_core()}")
        spec = RUNTIME / "test" / "ezplay_spec_synth.json"
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "empty.synth"
            content.write_bytes(b"")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(synth_core()),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 2, proc.stderr[-800:])
        result = json.loads(proc.stdout)
        self.assertEqual(result["verdict"], "FAIL")
        self.assertEqual(result["exit_code"], 2)
        self.assertIn("is empty", result["error"])

    def test_crashing_core_is_a_crash_verdict_not_a_dead_harness(self):
        """A core that faults mid-frame is reported as exit 9 with JSON, so a
        caller survives it; only the core dies."""
        self.assertTrue(ezplay_bin().is_file(), f"build ezplay first: {ezplay_bin()}")
        core = build_dir() / f"libcrash_libretro{lib_suffix()}"
        self.assertTrue(core.is_file(), f"build the crash core first: {core}")
        # The crash core names .crash as its only extension, and the spec's
        # system decides which extensions the harness accepts, so the spec
        # here is the crash core's own minimal one.
        spec_data = {
            "system": "crash",
            "core": "crash",
            "frames": 30,
            "input": [],
            "checks": {
                "video_changes_after_input": False,
                "min_colours": 1,
                "audio_rms_min": "n/a",
                "speed_min": 0,
                "save_state_roundtrip": "n/a",
                "battery_save_roundtrip": "n/a",
                "fast_forward": {"2x": 0, "4x": 0},
                "cheat": False,
            },
        }
        with tempfile.TemporaryDirectory() as d:
            content = Path(d) / "fixture.crash"
            content.write_text("Synthetic harness fixture. Not game content.\n")
            spec = Path(d) / "spec.json"
            spec.write_text(json.dumps(spec_data))
            env = dict(os.environ, EZCORE_CRASH_AFTER="3")
            proc = subprocess.run(
                [str(ezplay_bin()),
                 "--core", str(core),
                 "--content", str(content),
                 "--system-dir", d,
                 "--save-dir", d,
                 "--spec", str(spec)],
                capture_output=True, text=True, timeout=120, env=env)
        self.assertEqual(proc.returncode, 9, proc.stderr[-800:])
        result = json.loads(proc.stdout)
        self.assertEqual(result["verdict"], "FAIL")
        self.assertIn("core crashed with signal", result["error"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
