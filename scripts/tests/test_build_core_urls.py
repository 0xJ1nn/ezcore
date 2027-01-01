#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception
"""Checks for the upstream sources named by the core build script."""
from __future__ import annotations

import importlib.util
import json
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "build_core.sh"

_spec = importlib.util.spec_from_file_location(
    "corebuild", ROOT / "scripts" / "corebuild.py")
corebuild = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(corebuild)


def script_text() -> str:
    return SCRIPT.read_text(encoding="utf-8")


def clone_urls(text: str) -> list[str]:
    return re.findall(r"^\s*clone\s+(\S+)", text, re.MULTILINE)


def function_body(text: str, name: str) -> str:
    """One top-level shell function, from its definition to the next `^}`.

    The recipes embed Python heredocs whose braces would defeat a brace
    counter, so this keys on the layout the file actually uses: every
    multi-line function closes with `}` at column 0, and a one-line function
    closes on its own line.
    """
    start = re.search(rf"^{re.escape(name)}\(\)\s*\{{\s*", text, re.MULTILINE)
    if start is None:
        return ""
    first_line_end = text.find("\n", start.end())
    inline = text.find("}", start.end(),
                       first_line_end if first_line_end >= 0 else len(text))
    if inline >= 0:
        return text[start.start():inline + 1]
    end = re.search(r"^\}$", text[start.end():], re.MULTILINE)
    if end is None:
        return ""
    return text[start.start():start.end() + end.start() + 1]


class BuildCoreRecipeTest(unittest.TestCase):
    """Offline checks that run with every Flutter test pass."""

    def test_recipe_sources_are_public_git_urls(self):
        urls = clone_urls(script_text())
        self.assertTrue(urls, "no build sources found")
        for url in urls:
            with self.subTest(url=url):
                self.assertTrue(url.startswith("https://github.com/"),
                                f"unexpected source host: {url}")
                self.assertTrue(url.endswith(".git"),
                                f"source is not a git repository: {url}")
                owner_repo = url[len("https://github.com/"):-len(".git")]
                self.assertEqual(len(owner_repo.split("/")), 2,
                                 f"unexpected repository path: {url}")

    def test_dead_nintendo_ds_source_is_absent(self):
        urls = clone_urls(script_text())
        self.assertFalse([url for url in urls if "melonDS-libretro" in url],
                         "the retired source repository is named in a recipe")

    def test_nintendo_ds_recipe_is_pinned(self):
        text = script_text()
        pin = re.search(r"^DUALSCREEN_SHA=([0-9a-f]{40})$", text, re.MULTILINE)
        self.assertIsNotNone(pin, "the dual-screen source has no commit pin")
        body = function_body(text, "build_dualscreen")
        self.assertIn("https://github.com/libretro/melonDS.git", body)
        self.assertIn('fetch --depth 1 origin "$DUALSCREEN_SHA"', body)
        self.assertIn(f'--detach "$DUALSCREEN_SHA"', body)

    def test_snes_recipe_builds_the_upstream_bsnes_at_a_pin(self):
        # The SNES recipe is bsnes (bsnes-emu/bsnes), not the retired
        # bsnes-mercury fork: only the upstream tree is maintained, and it is
        # the one with a libretro target that builds for every release target.
        text = script_text()
        pin = re.search(r"^BSNES_SHA=([0-9a-f]{40})$", text, re.MULTILINE)
        self.assertIsNotNone(pin, "the SNES source has no commit pin")
        body = function_body(text, "build_bsnes")
        self.assertIn("https://github.com/bsnes-emu/bsnes.git", body)
        self.assertIn('fetch --depth 1 origin "$BSNES_SHA"', body)
        self.assertIn('--detach "$BSNES_SHA"', body)
        self.assertIn("openmp=false", body)
        self.assertIn("-static-libstdc++", body)
        self.assertNotIn("bsnes-mercury", body)

    def test_held_cores_have_no_source(self):
        text = script_text()
        held = sorted(p.name for p in (ROOT / "cores").glob("*_hold"))
        self.assertTrue(held, "no held cores found")
        for core_id in held:
            with self.subTest(core=core_id):
                body = function_body(text, f"build_{core_id}")
                self.assertIn("hold ", body)
                self.assertNotIn("clone ", body)
                self.assertNotIn("core_make ", body)
        urls = clone_urls(text)
        self.assertFalse([url for url in urls if "_hold" in url],
                         "a held core has a build source")

    def test_every_ios_core_stages_a_dylib_with_its_strip(self):
        """A recipe's iOS output is what its build function actually stages."""
        text = script_text()
        recipes = ROOT / "cores"
        ios = 0
        for path in sorted(recipes.glob("*/recipe.json")):
            rec = json.loads(path.read_text(encoding="utf-8"))
            if "ios-arm64" not in rec.get("platforms", []):
                continue
            ios += 1
            cid = rec["id"]
            with self.subTest(core=cid):
                out = rec["outputs"]["ios-arm64"]
                self.assertTrue(out.endswith(".dylib"), out)
                self.assertEqual(rec["strip"]["ios-arm64"], "strip -x")
                body = function_body(text, f"build_{cid}")
                self.assertTrue(body, f"no build_{cid}()")
                self.assertNotIn("unverified ", body,
                                 "an iOS core must not be an unverified stub")
                self.assertIn(Path(out).stem, body,
                              "the recipe's iOS output is not what the "
                              "function stages")
        self.assertGreaterEqual(ios, 16)

    def test_ios_make_arguments_override_the_upstream_makefile(self):
        """The iOS compiler and floor are command-line assignments.

        Most libretro makefiles assign CC/CXX unconditionally in their iOS
        block, so only a command-line assignment wins without editing the
        upstream source. The same arguments carry the pinned deployment floor.
        """
        text = script_text()
        body = function_body(text, "core_make")
        self.assertTrue(body)
        self.assertIn('if [ "$PLATFORM" = ios ]; then', body)
        self.assertIn('CC="clang -arch $ARCH -isysroot $IOSSDK '
                      '-miphoneos-version-min=$IOS_MINOS"', body)
        self.assertIn('CXX="clang++ -arch $ARCH -isysroot $IOSSDK '
                      '-miphoneos-version-min=$IOS_MINOS"', body)
        self.assertIn('"$@" ${iosargs[@]+"${iosargs[@]}"}', body)

    def test_the_ios_floor_is_one_pin(self):
        """No build leg restates the deployment target as a literal."""
        floor = json.loads((ROOT / "toolchain.json").read_text(
            encoding="utf-8"))["ios_deployment_target"]
        self.assertRegex(floor, r"^\d+\.\d+$")
        literal = re.compile(rf"(iphoneos-version-min=|OSX_DEPLOYMENT_TARGET=)"
                             rf"{re.escape(floor)}")
        for path in [ROOT / "scripts" / "build_core.sh",
                     ROOT / "scripts" / "core_platform.sh",
                     ROOT / "scripts" / "ios_frameworks.sh",
                     ROOT / "scripts" / "build_runtime.sh"]:
            with self.subTest(path=path.name):
                self.assertIsNone(literal.search(path.read_text(encoding="utf-8")),
                                  "restates the pinned iOS floor")

    def test_every_core_bundled_on_ios_has_an_ios_build_path(self):
        """The catalog's iOS column is only honest if each core can be built."""
        catalog = json.loads((ROOT / "cores" / "catalog.json")
                             .read_text(encoding="utf-8"))
        lock = json.loads((ROOT / "cores" / "lock.json").read_text(encoding="utf-8"))
        toolchain = json.loads((ROOT / "toolchain.json").read_text(encoding="utf-8"))
        recipes = {json.loads(p.read_text(encoding="utf-8"))["id"]: p
                   for p in (ROOT / "cores").glob("*/recipe.json")}
        bundled = sorted(cid for cid, m in catalog.items()
                         if (m.get("delivery") or {}).get("ios") == "bundled")
        self.assertEqual(len(bundled), 10)
        for cid in bundled:
            with self.subTest(core=cid):
                self.assertIn(cid, recipes, "no recipe for a bundled iOS core")
                rec = json.loads(recipes[cid].read_text(encoding="utf-8"))
                reason = (rec.get("unavailable_targets") or {}).get("ios-arm64")
                if reason is not None:
                    # A recorded gap, not a hidden one: the reason is a
                    # sentence and the driver refuses the target loudly.
                    self.assertRegex(reason, r"^[a-z].*[a-z)]$")
                    self.assertNotIn("ios-arm64", rec.get("platforms", []))
                    problems = corebuild.validate_recipe(
                        rec, lock, catalog, toolchain, "ios-arm64")
                    self.assertTrue(
                        any(f"{cid}: ios-arm64 is not buildable: {reason}" == p
                            for p in problems),
                        f"the driver does not refuse it: {problems}")
                    continue
                self.assertIn("ios-arm64", rec.get("platforms", []))
                self.assertIn("ios-arm64", rec.get("outputs", {}))
                self.assertIn("ios-arm64", rec.get("strip", {}))


class BuildCoreRecipeResolutionTest(unittest.TestCase):
    """Resolves every recipe source against its upstream git service."""

    def test_every_recipe_source_resolves(self):
        urls = sorted(set(clone_urls(script_text())))
        self.assertTrue(urls, "no build sources found")
        for url in urls:
            with self.subTest(url=url):
                try:
                    proc = subprocess.run(
                        ["git", "ls-remote", "--exit-code", url, "HEAD"],
                        capture_output=True, text=True, timeout=30,
                    )
                except FileNotFoundError:
                    self.skipTest("git is not available")
                except subprocess.TimeoutExpired:
                    self.fail(f"source did not resolve in 30 seconds: {url}")
                self.assertEqual(proc.returncode, 0,
                                 f"{url}: {proc.stderr.strip()}")
                self.assertRegex(proc.stdout, r"^[0-9a-f]{40}\tHEAD$",
                                 f"{url}: no HEAD revision advertised")


if __name__ == "__main__":
    unittest.main(verbosity=2)
