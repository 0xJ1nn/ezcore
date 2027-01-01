#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Report what an iOS core set weighs against the committed size budget.

  python3 scripts/ios_size_budget.py [STAGED] [--budget FILE]
                                     [--require ID ...] [--json]

STAGED is the staging root a Mac's core build leaves behind
(native/cores-ios-arm64 by default): one directory per core, holding the
staged dylib and any core-owned system data. Every regular file in a core's
directory counts, because all of it ships inside the app.

The budget is install size, so the report is what a person pays to download:
each core's size, then the total against the budget. Exit 0 when the set is
under budget, 1 when it is over or nothing is staged, 2 when the inputs
cannot be read. --json prints the same report as machine-readable data.

--require names a core the set must contain (the iOS bundled set), so a
staged tree that silently lost a core fails instead of reporting a smaller
total.

scripts/ios_frameworks.sh and scripts/ios_copy_cores.sh run this before
writing frameworks, so a Mac build stops when the archive would be over
budget.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BUDGET = ROOT / "cores" / "ios-budget.json"
DEFAULT_STAGED = ROOT / "native" / "cores-ios-arm64"

MIB = 1024 * 1024


def core_bytes(directory: Path) -> int:
    """Every regular file below one core's staging directory."""
    return sum(path.stat().st_size for path in directory.rglob("*")
               if path.is_file())


def load_budget(path: Path) -> dict:
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise SystemExit(f"ios_size_budget: cannot read budget {path}: {exc}")
    if data.get("schema") != 1:
        raise SystemExit(f"ios_size_budget: {path}: schema must be 1")
    if (not isinstance(data.get("total_mib"), (int, float))
            or data["total_mib"] <= 0):
        raise SystemExit(f"ios_size_budget: {path}: total_mib must be positive")
    raw_cores = data.get("cores", {})
    if not isinstance(raw_cores, dict):
        raise SystemExit(f"ios_size_budget: {path}: cores must be an object")
    for cid, cap in raw_cores.items():
        if not isinstance(cap, (int, float)) or cap <= 0:
            raise SystemExit(
                f"ios_size_budget: {path}: cores.{cid} must be positive")
    return data


def survey(staged: Path, budget: dict) -> dict:
    if not staged.is_dir():
        raise SystemExit(f"ios_size_budget: no staging directory at {staged}")
    core_caps = budget.get("cores", {})
    entries = []
    over_caps = []
    for directory in sorted(staged.iterdir()):
        if not directory.is_dir():
            continue
        size = core_bytes(directory)
        entry = {"id": directory.name, "bytes": size, "artifact": size > 0}
        if directory.name in core_caps:
            cap_bytes = int(core_caps[directory.name] * MIB)
            entry["cap_bytes"] = cap_bytes
            if size > cap_bytes:
                over_caps.append(entry)
        entries.append(entry)
    if not any(entry["artifact"] for entry in entries):
        raise SystemExit(f"ios_size_budget: {staged} holds no core artifact")
    total = sum(entry["bytes"] for entry in entries)
    budget_total = int(budget["total_mib"] * MIB)
    return {
        "staged": str(staged),
        "cores": entries,
        "total_bytes": total,
        "budget_bytes": budget_total,
        "over_caps": [entry["id"] for entry in over_caps],
        "verdict": "under" if total <= budget_total and not over_caps else "over",
    }


def missing(report: dict, required: list[str]) -> list[str]:
    present = {entry["id"] for entry in report["cores"] if entry["artifact"]}
    return [cid for cid in required if cid not in present]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("staged", nargs="?", type=Path, default=DEFAULT_STAGED,
                        help="staging root (default: native/cores-ios-arm64)")
    parser.add_argument("--budget", type=Path, default=DEFAULT_BUDGET,
                        help="budget file (default: cores/ios-budget.json)")
    parser.add_argument("--require", action="append", default=[], metavar="ID",
                        help="core the set must contain; repeatable")
    parser.add_argument("--json", action="store_true",
                        help="print the report as JSON")
    args = parser.parse_args(argv)

    budget = load_budget(args.budget)
    try:
        report = survey(args.staged, budget)
    except SystemExit as exc:
        print(exc, file=sys.stderr)
        return 1
    absent = missing(report, args.require)
    report["missing"] = absent

    if args.json:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        print(f"iOS core set at {report['staged']}")
        for entry in report["cores"]:
            if entry["artifact"]:
                print(f"  {entry['id']:<14} {entry['bytes'] / MIB:8.1f} MiB")
            else:
                print(f"  {entry['id']:<14} no artifact staged")
        print(f"  {'total':<14} {report['total_bytes'] / MIB:8.1f} MiB"
              f" / {report['budget_bytes'] / MIB:.0f} MiB "
              f"({report['verdict']} budget)")
    failed = False
    if report["total_bytes"] > report["budget_bytes"]:
        print(f"ios_size_budget: total is over budget: "
              f"{report['total_bytes'] / MIB:.1f} MiB > "
              f"{report['budget_bytes'] / MIB:.0f} MiB", file=sys.stderr)
        failed = True
    for entry in report["cores"]:
        if "cap_bytes" in entry and entry["bytes"] > entry["cap_bytes"]:
            print(f"ios_size_budget: {entry['id']} is over its per-core cap: "
                  f"{entry['bytes'] / MIB:.1f} MiB > "
                  f"{entry['cap_bytes'] / MIB:.0f} MiB", file=sys.stderr)
            failed = True
    if absent:
        print("ios_size_budget: required core(s) missing from the set: "
              + ", ".join(absent), file=sys.stderr)
        failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
