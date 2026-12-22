# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Behavioural tests for the desktop bundle guard in cmake/ezcore_bundle.cmake.

A throwaway project includes the script with the runtime headers absent, the
condition a fresh checkout hits. A Debug build must still configure and only
warn; a Profile or Release build must stop with the reason. A multi-config
generator, such as Visual Studio, names its configuration only at install
time, so there the same missing input has to fail the Release install.

Each case asserts the whole reason, because a guard that reports only the
first fragment of a multi-line reason tells the reader nothing about the fix.
"""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GUARD = ROOT / "cmake" / "ezcore_bundle.cmake"
COMMON = ROOT / "cmake" / "ezcore_libretro_common.cmake"
PROJECT = """\
cmake_minimum_required(VERSION 3.14)
project(ezcore_bundle_guard NONE)

set(EZCORE_BUNDLE_ROOT "${CMAKE_INSTALL_PREFIX}")
include("${CMAKE_CURRENT_SOURCE_DIR}/cmake/ezcore_bundle.cmake")
"""
LIB = "libezcore_runtime.dll" if os.name == "nt" else "libezcore_runtime.so"
MISSING_RUNTIME = (
    "the runtime headers are unavailable (libretro.h is not vendored "
    "(runtime/external/libretro-common) and EZCORE_FETCH_HEADERS is OFF. "
    "Run scripts/build_core.sh --fetch-headers, or configure with "
    "-DEZCORE_FETCH_HEADERS=ON to let the build fetch the pinned commit.), "
    f"so the bundle gets no {LIB}."
)


def flatten(text: str) -> str:
    """CMake wraps messages to the terminal width, so compare words."""
    return " ".join(text.split())


class BundleGuardTest(unittest.TestCase):
    def setUp(self):
        for tool in ("cmake", "ninja"):
            if shutil.which(tool) is None:
                self.skipTest(f"{tool} is not available")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "cmake").mkdir()
        shutil.copy(GUARD, self.root / "cmake" / GUARD.name)
        shutil.copy(COMMON, self.root / "cmake" / COMMON.name)
        (self.root / "CMakeLists.txt").write_text(PROJECT)

    def configure(self, build_dir, generator="Ninja", *args):
        # No network here: the header is refused rather than fetched, which is
        # the case the guard is about (what a build without it does).
        return subprocess.run(
            ["cmake", "-S", str(self.root), "-B", str(self.root / build_dir),
             "-G", generator, "-DEZCORE_FETCH_HEADERS=OFF", *args],
            capture_output=True, text=True,
        )

    def install(self, build_dir, config):
        return subprocess.run(
            ["cmake", "--install", str(self.root / build_dir),
             "--config", config, "--component", "Runtime"],
            capture_output=True, text=True,
        )

    def test_debug_configures_and_warns_with_the_whole_reason(self):
        result = self.configure("debug", "Ninja", "-DCMAKE_BUILD_TYPE=Debug")
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("CMake Warning", output)
        self.assertIn(flatten(MISSING_RUNTIME), flatten(output))

    def test_release_configuration_stops_with_the_whole_reason(self):
        result = self.configure("release", "Ninja", "-DCMAKE_BUILD_TYPE=Release")
        output = result.stdout + result.stderr
        self.assertNotEqual(result.returncode, 0, output)
        self.assertIn("CMake Error", output)
        self.assertIn(flatten(MISSING_RUNTIME), flatten(output))

    def test_multi_config_fails_the_release_install(self):
        result = self.configure("multi", "Ninja Multi-Config")
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)

        debug = self.install("multi", "Debug")
        self.assertEqual(debug.returncode, 0, debug.stdout + debug.stderr)

        release = self.install("multi", "Release")
        output = release.stdout + release.stderr
        self.assertNotEqual(release.returncode, 0, output)
        self.assertIn(flatten(MISSING_RUNTIME), flatten(output))


if __name__ == "__main__":
    unittest.main()
