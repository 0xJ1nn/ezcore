#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Records built core hashes into manifests as platform-arch pins.

Usage: python3 scripts/pin_artifacts.py <platform-arch> [--out <dir>]
       python3 scripts/pin_artifacts.py <platform-arch> [--out <dir>] --check
       python3 scripts/pin_artifacts.py <platform-arch> [--out <dir>] --drift-only

Hashes the staged artifact bytes directly — the SHA256SUMS sidecar is
regenerated as a byproduct and never trusted (a stale sidecar once hid
signed cores whose bytes no longer matched their pins).

Write mode: pins the staged bytes into cores/<id>/manifest.json, refreshes
each SHA256SUMS, and regenerates cores/catalog.json.
--check: verifies staged bytes against committed pins without writing
(release gate: the bundle must match the reviewed pins exactly).
--drift-only: verifies staged bytes against committed pins and requires only
the download-delivery cores to be staged, without writing. Use it when
checking manifests rather than building a package; use --check on a release
host, where the full staged set must be present.

Pins are build evidence, never aspirational: only run this after a real
platform build + boot matrix pass (docs/MATRIX.md). Review the manifest
diff before committing.

macOS note: staged artifacts are ad-hoc signed at stage time (build_core.sh)
and the pins describe the signed bytes — exactly what ships. Signing rewrites
bytes, so never sign after pinning.
"""
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def fail(msg: str) -> "NoReturn":
    print(f"pin_artifacts: ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def find_artifact(core_dir: Path) -> "Path | None":
    """The staged artifact: <id>_libretro.<ext> preferred, else <id>.<ext>."""
    cid = core_dir.name
    candidates = sorted(core_dir.glob(f"{cid}_libretro.*")) + sorted(
        core_dir.glob(f"{cid}.*")
    )
    candidates = [c for c in candidates if c.is_file() and c.suffix != ".ezpin"]
    return candidates[0] if candidates else None


def load_waivers(plat: str) -> set[str]:
    """Audited core ids that may be absent from the staged tree on this host.

    This is read only by the reverse check (is a pinned core staged?). A
    waiver can excuse a missing artifact, but it can never hide forward
    drift: staged bytes that disagree with a committed pin always fail.
    """
    waiver = ROOT / "native" / "pin-waivers" / f"{plat}.txt"
    if not waiver.is_file():
        return set()
    return {
        line.split("#", 1)[0].strip()
        for line in waiver.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.strip().startswith("#")
    }


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--out")]
    check_only = "--check" in sys.argv
    drift_only = "--drift-only" in sys.argv
    args = [a for a in args if a not in ("--check", "--drift-only")]
    out_idx = next(
        (i for i, a in enumerate(sys.argv) if a == "--out"), None
    )
    if not args:
        fail("usage: pin_artifacts.py <platform-arch> [--out <dir>] "
             "[--check | --drift-only]")
    plat = args[0]
    if not re.fullmatch(r"[a-z]+-[a-z0-9-]+", plat):
        fail(f"bad platform-arch key: {plat!r}")
    out = (
        Path(sys.argv[out_idx + 1])
        if out_idx is not None
        else ROOT / "native" / f"cores-{plat}"
    )
    if not out.is_dir():
        fail(f"no staged output at {out}")
    checking = check_only or drift_only
    updated: list[str] = []
    drifted: list[str] = []
    omitted: list[str] = []
    for core_dir in sorted(out.iterdir()):
        if not core_dir.is_dir():
            continue
        artifact = find_artifact(core_dir)
        if artifact is None:
            print(f"pin_artifacts: skip {core_dir.name} (no artifact)")
            continue
        sha = sha256_file(artifact)
        manifest_path = ROOT / "cores" / core_dir.name / "manifest.json"
        if not manifest_path.is_file():
            fail(f"no manifest for staged core {core_dir.name}")
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        if data.get("blocked_reason"):
            fail(f"refusing to pin blocked core {core_dir.name}")
        current = data.get("artifacts", {}).get(plat)
        if checking:
            if current != sha:
                drifted.append(
                    f"{core_dir.name} (staged {sha[:12]} != pinned "
                    f"{(current or 'absent')[:12]})"
                )
            continue
        # Refresh the sidecar from real bytes, always (it must never lie).
        with (core_dir / "SHA256SUMS").open(
            "w", encoding="utf-8", newline="\n"
        ) as fh:
            fh.write(f"{sha}  {artifact.name}\n")
        if current == sha:
            continue
        data.setdefault("artifacts", {})[plat] = sha
        with manifest_path.open("w", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
        updated.append(f"{core_dir.name}={sha[:12]}")
    if checking:
        if drifted:
            fail("pin drift: " + ", ".join(drifted))
        # Reverse direction: does the staged tree hold what the release
        # promises? Forward drift is reported above and never folded in here.
        os_name = plat.split("-")[0]
        staged_ids = {p.name for p in out.iterdir() if p.is_dir()}
        waived = load_waivers(plat)
        for path in sorted((ROOT / "cores").glob("*/manifest.json")):
            data = json.loads(path.read_text(encoding="utf-8"))
            if data.get("blocked_reason"):
                continue
            delivery = data.get("delivery", {}).get(os_name)
            if data["id"] in staged_ids:
                continue
            if drift_only:
                if delivery == "download" and data["id"] not in waived:
                    omitted.append(
                        f"{data['id']}: download delivery but not staged"
                    )
                continue
            if data.get("artifacts", {}).get(plat):
                omitted.append(f"{data['id']}: pinned but not staged")
            if delivery == "bundled" and data["id"] not in waived:
                omitted.append(
                    f"{data['id']}: delivery promises {os_name} but not staged"
                )
        if omitted:
            fail("incomplete staged set: " + ", ".join(omitted))
        if drift_only:
            print(f"pin_artifacts: {plat}: staged bytes match pins; "
                  "download cores staged (drift-only)")
        else:
            print(f"pin_artifacts: {plat}: staged tree matches committed pins")
        return
    if updated:
        import subprocess

        subprocess.run(
            [sys.executable, str(ROOT / "scripts" / "build_catalog.py")],
            check=True,
        )
    print(f"pin_artifacts: {plat}: pinned {len(updated)}: "
          f"{', '.join(updated) or 'already current'}")


if __name__ == "__main__":
    from typing import NoReturn

    main()
