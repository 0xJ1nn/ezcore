#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception
"""Run every built core against local test content in ezview and grade it.

For each core in `cores/`, the sweep looks for content whose extension the
manifest accepts under `<content>/<system>/` (the system ids are the
manifest's), opens it in ezview with the log pane, plays a short scripted
session through the control channel, takes screenshots, round-trips a save
state and grades what it saw:

    RENDERS    frames advanced and at least one screenshot is not one flat colour
    BLANK      frames advanced but every screenshot is one flat colour
    NO_FRAMES  the core loaded but no frame ran
    LOAD_FAIL  the core or the content did not load
    CRASH      ezview stopped answering or exited with an error mid-run
    NO_CONTENT no content for the core's systems was found
    NO_CORE    the core library has not been built for this host

A core's grade is the best grade of its runs. The report goes to
`<out>/report.json` and `<out>/report.md`; each run keeps its screenshots,
log and run.json in `<out>/<core>/<n>/`.

    python3 scripts/core_sweep.py --ezview build/ev/tools/ezview/ezview.exe \\
        --content <test content folder> --out <report folder>

Test content never lives in this repository: point `--content` (or
`EZCORE_ROMS`) at a folder outside it. Only the stdlib is used.
"""

from __future__ import annotations

import argparse
import json
import os
import queue
import struct
import subprocess
import sys
import threading
import time
import zlib
from dataclasses import asdict, dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

GRADE_ORDER = ["RENDERS", "BLANK", "NO_FRAMES", "CRASH", "LOAD_FAIL", "NO_CONTENT", "NO_CORE"]

# The scripted session: wait for boot, then press through a title screen.
SESSION = [
    ("run 90", 60),
    ("screenshot boot", 15),
    ("press start 6", 15),
    ("run 240", 60),
    ("screenshot title", 15),
    ("press a 6", 15),
    ("run 60", 30),
    ("press start 6", 15),
    ("run 480", 90),
    ("screenshot play", 15),
]

LIB_SUFFIXES = (".dll", ".so", ".dylib")


@dataclass
class Run:
    content: str
    grade: str
    frames: int = 0
    screenshots: list[str] = field(default_factory=list)
    distinct_shots: int = 0
    save_state: str = "untested"
    log_errors: int = 0
    seconds: float = 0.0
    detail: str = ""
    out_dir: str = ""


@dataclass
class CoreResult:
    core: str
    systems: list[str]
    grade: str
    library: str = ""
    bios_required: bool = False
    runs: list[Run] = field(default_factory=list)
    detail: str = ""


# ---------------------------------------------------------------- PNG reading
def png_pixels(path: Path) -> tuple[int, int, int, bytes]:
    """Decode an 8-bit PNG into (width, height, channels, raw rows)."""
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path.name} is not a PNG")
    pos, idat, width, height, channels = 8, bytearray(), 0, 0, 0
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos:pos + 4])
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            width, height, depth, colour = struct.unpack(">IIBB", body[:10])
            if depth != 8 or colour not in (2, 6):
                raise ValueError(f"{path.name}: unsupported PNG format")
            channels = 4 if colour == 6 else 3
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
        pos += 12 + length
    raw = zlib.decompress(bytes(idat))
    stride = width * channels
    out = bytearray(height * stride)
    prev = bytearray(stride)
    for y in range(height):
        kind = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            a = line[x - channels] if x >= channels else 0
            b = prev[x]
            c = prev[x - channels] if x >= channels else 0
            if kind == 1:
                line[x] = (line[x] + a) & 0xFF
            elif kind == 2:
                line[x] = (line[x] + b) & 0xFF
            elif kind == 3:
                line[x] = (line[x] + (a + b) // 2) & 0xFF
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[x] = (line[x] + pred) & 0xFF
        out[y * stride:(y + 1) * stride] = line
        prev = line
    return width, height, channels, bytes(out)


def is_flat(path: Path) -> bool:
    """True when every pixel of the screenshot has the same colour."""
    _, _, channels, pixels = png_pixels(path)
    first = pixels[:3]
    for i in range(0, len(pixels), channels):
        if pixels[i:i + 3] != first:
            return False
    return True


# ------------------------------------------------------------- core discovery
def load_manifests(cores_root: Path) -> list[dict]:
    manifests = []
    for path in sorted(cores_root.glob("*/manifest.json")):
        data = json.loads(path.read_text(encoding="utf-8"))
        if path.parent.name.endswith("_hold") or not data.get("extensions"):
            continue
        data.setdefault("id", path.parent.name)
        manifests.append(data)
    return manifests


def find_library(built: Path, core_id: str) -> Path | None:
    folder = built / core_id
    if not folder.is_dir():
        return None
    libs = sorted(p for p in folder.iterdir() if p.suffix in LIB_SUFFIXES)
    return libs[0] if libs else None


def find_content(content_root: Path, manifest: dict, limit: int) -> list[Path]:
    """Content for the core's systems, homebrew folders first, then by name."""
    extensions = {"." + e.lower() for e in manifest.get("extensions", [])}
    # A disc image listed by a cue sheet is opened through the sheet.
    sheet_listed = {".bin", ".img"} if ".cue" in extensions else set()
    found: list[Path] = []
    for system in manifest.get("systems", []):
        folder = content_root / system
        if not folder.is_dir():
            continue
        files = [p for p in folder.rglob("*")
                 if p.is_file() and p.suffix.lower() in extensions
                 and p.suffix.lower() not in sheet_listed]
        files.sort(key=lambda p: ("homebrew" not in p.parts, str(p).lower()))
        found.extend(files)
    unique, seen = [], set()
    for path in found:
        if path not in seen:
            seen.add(path)
            unique.append(path)
    return unique[:limit]


# ------------------------------------------------------------------ one run
class Viewer:
    """An ezview process driven over its line-based control channel."""

    def __init__(self, argv: list[str]):
        self.proc = subprocess.Popen(
            argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, text=True, encoding="utf-8", errors="replace")
        self.replies: queue.Queue[str | None] = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self) -> None:
        assert self.proc.stdout is not None
        for line in self.proc.stdout:
            line = line.strip()
            if line.startswith("{"):
                self.replies.put(line)
        self.replies.put(None)

    def send(self, command: str, timeout: float) -> dict | None:
        """Send one command; the reply, or None when ezview stopped answering."""
        try:
            assert self.proc.stdin is not None
            self.proc.stdin.write(command + "\n")
            self.proc.stdin.flush()
        except OSError:
            return None
        try:
            line = self.replies.get(timeout=timeout)
        except queue.Empty:
            return None
        if line is None:
            return None
        try:
            return json.loads(line)
        except json.JSONDecodeError:
            return {"ok": False, "error": line}

    def finish(self, timeout: float = 15) -> int | None:
        try:
            assert self.proc.stdin is not None
            self.proc.stdin.close()   # end of commands: ezview quits at EOF
        except OSError:
            pass
        try:
            return self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            return None


def count_log_errors(log: Path) -> int:
    if not log.is_file():
        return 0
    return sum(1 for line in log.read_text(encoding="utf-8", errors="replace").splitlines()
               if " error " in line)


def run_content(args: argparse.Namespace, library: Path, content: Path, out_dir: Path,
                label: str, system_dir: Path) -> Run:
    out_dir.mkdir(parents=True, exist_ok=True)
    # A Python stand-in for ezview (the tests use one) runs through this interpreter.
    launcher = [sys.executable] if args.ezview.suffix == ".py" else []
    argv = launcher + [str(args.ezview), "--core", str(library), "--content", str(content),
            "--system-dir", str(system_dir), "--save-dir", str(out_dir / "save"),
            "--out", str(out_dir), "--control", "stdio", "--label", label]
    if args.headless:
        argv.append("--headless")
    else:
        argv += ["--scale", str(args.scale), "--log-pane", str(args.log_lines)]
    if args.mute or args.headless:
        argv.append("--mute")
    if args.ff > 1:
        argv += ["--ff", str(args.ff)]

    started = time.monotonic()
    viewer = Viewer(argv)
    result = Run(content=content.name, grade="CRASH", out_dir=str(out_dir))
    shots: list[Path] = []
    answered = False
    for command, timeout in SESSION:
        reply = viewer.send(command, timeout * args.timeout_scale)
        if reply is None:
            result.detail = f"no reply to '{command}'"
            break
        answered = True
        if not reply.get("ok"):
            result.detail = f"'{command}': {reply.get('error', 'failed')}"
            if command.startswith("run"):
                break
            continue
        if command.startswith("screenshot") and reply.get("path"):
            shots.append(Path(reply["path"]))
    else:
        if not args.headless:
            # The whole debug window, log pane included, for a person to look at.
            viewer.send("capture debug-window", 15)
        save = viewer.send("save 1", 30)
        if save and save.get("ok"):
            load = viewer.send("load 1", 30)
            back = viewer.send("run 30", 30)
            result.save_state = "round-trip" if (load and load.get("ok") and back and back.get("ok")) \
                else "load failed"
        elif save:
            result.save_state = "none" if "size" in str(save.get("error", "")).lower() \
                or "no save" in str(save.get("error", "")).lower() else "save failed"
        stats = viewer.send("stats", 15)
        if stats and stats.get("ok"):
            result.frames = int(stats.get("frames", 0))
        viewer.send("quit", 15)
    exit_code = viewer.finish()
    result.seconds = round(time.monotonic() - started, 1)

    run_json = out_dir / "run.json"
    if run_json.is_file():
        try:
            data = json.loads(run_json.read_text(encoding="utf-8"))
            result.frames = max(result.frames, int(data.get("frames", 0)))
            errors = data.get("errors", [])
            if errors and not result.detail:
                result.detail = "; ".join(errors)[:300]
        except (json.JSONDecodeError, ValueError):
            pass
    result.log_errors = count_log_errors(out_dir / "log.txt")
    result.screenshots = [p.name for p in shots]

    if not answered:
        result.grade = "LOAD_FAIL" if exit_code not in (None, 0) and result.frames == 0 else "CRASH"
        if not result.detail:
            result.detail = f"ezview exited with {exit_code} before answering"
    elif result.detail.startswith("no reply"):
        result.grade = "CRASH"
    elif result.frames == 0:
        result.grade = "NO_FRAMES"
    else:
        flat, hashes = 0, set()
        for shot in shots:
            try:
                if is_flat(shot):
                    flat += 1
                hashes.add(zlib.crc32(png_pixels(shot)[3]))
            except (OSError, ValueError, zlib.error) as error:
                result.detail = f"unreadable screenshot {shot.name}: {error}"
        result.distinct_shots = len(hashes)
        result.grade = "RENDERS" if shots and flat < len(shots) else "BLANK"
    return result


# ------------------------------------------------------------------ the sweep
def best(grades: list[str]) -> str:
    return min(grades, key=GRADE_ORDER.index) if grades else "NO_CONTENT"


def sweep(args: argparse.Namespace) -> list[CoreResult]:
    manifests = load_manifests(args.cores_root)
    if args.only:
        wanted = set(args.only.split(","))
        manifests = [m for m in manifests if m["id"] in wanted]
    results: list[CoreResult] = []
    total = len(manifests)
    for index, manifest in enumerate(manifests, 1):
        core_id = manifest["id"]
        result = CoreResult(core=core_id, systems=manifest.get("systems", []), grade="NO_CORE",
                            bios_required=bool(manifest.get("bios_required")))
        library = find_library(args.built, core_id)
        if library is None:
            result.detail = f"no library under {args.built.name}/{core_id}"
            results.append(result)
            print(f"[{index}/{total}] {core_id}: NO_CORE", flush=True)
            continue
        result.library = library.name
        contents = find_content(args.content, manifest, args.per_core)
        if not contents:
            result.grade = "NO_CONTENT"
            result.detail = "no content under " + ", ".join(result.systems)
            results.append(result)
            print(f"[{index}/{total}] {core_id}: NO_CONTENT", flush=True)
            continue
        system_dir = args.system_dir or (args.out / "_system")
        system_dir.mkdir(parents=True, exist_ok=True)
        for n, content in enumerate(contents, 1):
            label = f"[{index}/{total}] {core_id}  {n}/{len(contents)}"
            run = run_content(args, library, content, args.out / core_id / str(n), label, system_dir)
            result.runs.append(run)
            print(f"[{index}/{total}] {core_id} {n}/{len(contents)}: {run.grade} "
                  f"frames={run.frames} save={run.save_state} {run.detail}", flush=True)
        result.grade = best([r.grade for r in result.runs])
        results.append(result)
        write_reports(args, results)
    write_reports(args, results)
    return results


def write_reports(args: argparse.Namespace, results: list[CoreResult]) -> None:
    args.out.mkdir(parents=True, exist_ok=True)
    payload = {
        "host": sys.platform,
        "finished": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "cores": [asdict(r) for r in results],
    }
    (args.out / "report.json").write_text(json.dumps(payload, indent=2), encoding="utf-8")
    lines = ["# Core sweep", "", f"Host `{sys.platform}`, {payload['finished']}.", "",
             "| Core | Grade | Runs | Best frames | Save state | Log errors | Note |",
             "|---|---|---|---|---|---|---|"]
    for r in results:
        frames = max((x.frames for x in r.runs), default=0)
        saves = sorted({x.save_state for x in r.runs}) or ["-"]
        errors = sum(x.log_errors for x in r.runs)
        note = r.detail or next((x.detail for x in r.runs if x.detail), "")
        if r.bios_required and r.grade != "RENDERS":
            note = ("needs system files; " + note).strip("; ")
        runs = " ".join(x.grade for x in r.runs) or "-"
        lines.append(f"| {r.core} | {r.grade} | {runs} | {frames} | {', '.join(saves)} | {errors} "
                     f"| {note.replace('|', '/')[:160]} |")
    counts = {g: sum(1 for r in results if r.grade == g) for g in GRADE_ORDER}
    lines += ["", "Totals: " + ", ".join(f"{g} {n}" for g, n in counts.items() if n)]
    (args.out / "report.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    host_dir = {"win32": "cores-windows-x64", "linux": "cores-linux-x64"}.get(sys.platform, "cores")
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--ezview", type=Path, required=True, help="the ezview executable")
    p.add_argument("--content", type=Path, default=Path(os.environ.get("EZCORE_ROMS", "")),
                   help="test content root, <root>/<system>/... (default $EZCORE_ROMS)")
    p.add_argument("--out", type=Path, required=True, help="report folder")
    p.add_argument("--cores-root", type=Path, default=ROOT / "cores", help="core manifests")
    p.add_argument("--built", type=Path, default=ROOT / "native" / host_dir,
                   help="built core libraries, <built>/<core>/<library>")
    p.add_argument("--system-dir", type=Path, help="system directory handed to cores")
    p.add_argument("--only", help="comma-separated core ids")
    p.add_argument("--per-core", type=int, default=3, help="content files per core (default 3)")
    p.add_argument("--headless", action="store_true", help="no window (CI and agents)")
    p.add_argument("--scale", type=int, default=2, help="window scale (default 2)")
    p.add_argument("--log-lines", type=int, default=16, help="log pane lines (default 16)")
    p.add_argument("--ff", type=int, default=1, help="fast-forward factor 1..8 (default 1)")
    p.add_argument("--mute", action="store_true", help="no sound")
    p.add_argument("--timeout-scale", type=float, default=1.0,
                   help="multiply every command timeout (slow hosts)")
    args = p.parse_args(argv)
    if not str(args.content) or not args.content.is_dir():
        p.error("--content (or EZCORE_ROMS) must name a folder of test content")
    if not args.ezview.is_file():
        p.error(f"ezview not found at {args.ezview}")
    return args


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    results = sweep(args)
    renders = sum(1 for r in results if r.grade == "RENDERS")
    print(f"{renders}/{len(results)} cores render; report: {args.out / 'report.md'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
