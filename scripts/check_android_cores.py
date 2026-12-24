#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Checks the cores inside a finished APK or AAB as the app will on a phone.

Usage: python3 scripts/check_android_cores.py <app.apk | app.aab>

The app refuses a core whose bytes differ from the SHA-256 in the catalog it
carries, so a build step that changes a library ships an app that plays
nothing. Exit: 0 every bundled core is there and matches, 1 otherwise.
"""
import hashlib
import json
import sys
import zipfile

KEY = "android-arm64"


def problems(path):
    with zipfile.ZipFile(path) as z:
        names = z.namelist()

        def only(suffix):
            return next((n for n in names if n.endswith(suffix)), None)

        catalog_name = only("flutter_assets/cores/catalog.json")
        if catalog_name is None:
            return ["no core catalog"]
        found = []
        for core, entry in sorted(json.loads(z.read(catalog_name)).items()):
            if (entry.get("delivery") or {}).get("android") != "bundled":
                continue
            name = only(f"lib/arm64-v8a/{core}_libretro.so")
            pin = (entry.get("artifacts") or {}).get(KEY)
            if name is None:
                found.append(f"{core}: not in the app")
            elif hashlib.sha256(z.read(name)).hexdigest() != pin:
                found.append(f"{core}: differs from the SHA-256 in the catalog")
        return found


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    found = problems(sys.argv[1])
    for line in found:
        print(f"check_android_cores: {line}", file=sys.stderr)
    if not found:
        print("check_android_cores: every bundled core matches its SHA-256")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
