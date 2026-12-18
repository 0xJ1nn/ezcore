# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Behavioural tests for scripts/core_sweep.py.

A stand-in ezview (a short Python program speaking the same line protocol)
plays the part of the player, so the sweep's discovery, session script,
grading and reports are checked without a built core or any game content.
"""
import json
import struct
import sys
import tempfile
import textwrap
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import core_sweep  # noqa: E402


def write_png(path: Path, rows: list[list[tuple[int, int, int, int]]], filter_type: int = 0) -> None:
    height, width = len(rows), len(rows[0])
    raw = bytearray()
    prev = bytes(width * 4)
    for row in rows:
        line = bytes(c for px in row for c in px)
        raw.append(filter_type)
        if filter_type == 2:  # up
            raw += bytes((a - b) & 0xFF for a, b in zip(line, prev))
        else:
            raw += line
        prev = line

    def chunk(kind: bytes, body: bytes) -> bytes:
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    path.write_bytes(b"\x89PNG\r\n\x1a\n"
                     + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(bytes(raw)))
                     + chunk(b"IEND", b""))


FAKE_EZVIEW = textwrap.dedent('''
    import json, os, struct, sys, zlib
    args = sys.argv[1:]
    out = args[args.index("--out") + 1]
    content = args[args.index("--content") + 1]
    os.makedirs(out, exist_ok=True)
    flat = "flat" in os.path.basename(content)
    silent = "silent" in os.path.basename(content)
    frames = 0
    shots = []
    def png(path, varied):
        pixel = lambda x: bytes([(x * 40 if varied else 7) & 255, 0, 0, 255])
        rows = b"".join(b"\\0" + b"".join(pixel(x) for x in range(4)) for _ in range(2))
        def chunk(k, b):
            return struct.pack(">I", len(b)) + k + b + struct.pack(">I", zlib.crc32(k + b))
        open(path, "wb").write(b"\\x89PNG\\r\\n\\x1a\\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 4, 2, 8, 6, 0, 0, 0))
                               + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    for line in sys.stdin:
        cmd = line.split()
        if silent:
            continue
        if cmd[0] == "run":
            frames += int(cmd[1])
            print(json.dumps({"ok": True, "frames": int(cmd[1]), "total": frames}), flush=True)
        elif cmd[0] == "screenshot":
            path = os.path.join(out, cmd[1] + ".png")
            png(path, not flat)
            shots.append(cmd[1])
            print(json.dumps({"ok": True, "path": path}), flush=True)
        elif cmd[0] == "save":
            print(json.dumps({"ok": False, "error": "core has no save states"}), flush=True)
        elif cmd[0] == "stats":
            print(json.dumps({"ok": True, "frames": frames}), flush=True)
        elif cmd[0] == "quit":
            print(json.dumps({"ok": True}), flush=True)
            break
        else:
            print(json.dumps({"ok": True}), flush=True)
    open(os.path.join(out, "run.json"), "w").write(json.dumps({"frames": frames, "errors": []}))
    open(os.path.join(out, "log.txt"), "w").write("1 info ready\\n2 error a core complaint\\n")
''')


class CoreSweepTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def make_core(self, core_id: str, systems: list[str], extensions: list[str], built: bool = True) -> None:
        folder = self.root / "cores" / core_id
        folder.mkdir(parents=True)
        (folder / "manifest.json").write_text(json.dumps(
            {"id": core_id, "systems": systems, "extensions": extensions}))
        if built:
            lib = self.root / "built" / core_id
            lib.mkdir(parents=True)
            (lib / f"{core_id}_libretro.dll").write_bytes(b"MZ")

    def content(self, rel: str) -> Path:
        path = self.root / "content" / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"\0" * 16)
        return path

    def test_flat_and_varied_screenshots(self):
        flat, varied = self.root / "flat.png", self.root / "varied.png"
        write_png(flat, [[(1, 2, 3, 255)] * 3] * 2)
        write_png(varied, [[(1, 2, 3, 255), (9, 9, 9, 255), (1, 2, 3, 255)]] * 2, filter_type=2)
        self.assertTrue(core_sweep.is_flat(flat))
        self.assertFalse(core_sweep.is_flat(varied))
        self.assertEqual(core_sweep.png_pixels(varied)[3][4:7], bytes([9, 9, 9]))

    def test_content_prefers_homebrew_and_skips_listed_tracks(self):
        self.content("psx/zeta/demo.cue")
        self.content("psx/zeta/demo.bin")
        self.content("psx/homebrew/alpha.cue")
        manifest = {"systems": ["psx"], "extensions": ["cue", "bin"]}
        found = core_sweep.find_content(self.root / "content", manifest, 5)
        self.assertEqual([p.name for p in found], ["alpha.cue", "demo.cue"])

    def test_best_grade(self):
        self.assertEqual(core_sweep.best(["BLANK", "RENDERS", "CRASH"]), "RENDERS")
        self.assertEqual(core_sweep.best([]), "NO_CONTENT")

    def test_sweep_grades_and_reports(self):
        self.make_core("alpha", ["sysa"], ["aa"])
        self.make_core("beta", ["sysb"], ["bb"])
        self.make_core("gamma", ["sysc"], ["cc"], built=False)
        self.make_core("delta", ["sysd"], ["dd"])
        self.content("sysa/homebrew/one.aa")
        self.content("sysb/homebrew/flat.bb")
        fake = self.root / "fake_ezview.py"
        fake.write_text(FAKE_EZVIEW)
        out = self.root / "out"
        args = core_sweep.parse_args([
            "--ezview", str(fake), "--content", str(self.root / "content"), "--out", str(out),
            "--cores-root", str(self.root / "cores"), "--built", str(self.root / "built"),
            "--headless"])
        results = {r.core: r for r in core_sweep.sweep(args)}
        self.assertEqual(results["alpha"].grade, "RENDERS")
        self.assertEqual(results["alpha"].runs[0].save_state, "none")
        self.assertEqual(results["alpha"].runs[0].log_errors, 1)
        self.assertEqual(results["beta"].grade, "BLANK")
        self.assertEqual(results["gamma"].grade, "NO_CORE")
        self.assertEqual(results["delta"].grade, "NO_CONTENT")
        report = json.loads((out / "report.json").read_text())
        self.assertEqual(len(report["cores"]), 4)
        self.assertIn("| alpha | RENDERS |", (out / "report.md").read_text())

    def test_silent_viewer_is_a_crash(self):
        self.make_core("alpha", ["sysa"], ["aa"])
        self.content("sysa/silent.aa")
        fake = self.root / "fake_ezview.py"
        fake.write_text(FAKE_EZVIEW)
        args = core_sweep.parse_args([
            "--ezview", str(fake), "--content", str(self.root / "content"),
            "--out", str(self.root / "out"), "--cores-root", str(self.root / "cores"),
            "--built", str(self.root / "built"), "--headless", "--timeout-scale", "0.02"])
        (result,) = core_sweep.sweep(args)
        self.assertEqual(result.grade, "CRASH")


if __name__ == "__main__":
    unittest.main()
