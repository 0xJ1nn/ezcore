#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""windows_toolchain selects llvm-mingw on a Linux host, and nothing else.

The platform layer is sourced by build_core.sh, so its Windows branch is run
here in a bash subshell with a fake PATH instead of a core build. The point is
the decision, not the compiler: a Linux host with the cross compiler present
cross-compiles, a Windows shell keeps its MinGW-w64 GCC, and an explicit
REAL_CC always wins.
"""
from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLATFORM_SH = ROOT / "scripts" / "core_platform.sh"

# Sourced function, then the variables the decision sets.
PROBE = """
windows_toolchain
printf 'cross=%s\\n' "${EZCORE_WINDOWS_CROSS:-0}"
printf 'real_cc=%s\\n' "$REAL_CC"
printf 'cc=%s\\n' "$CC"
"""


class WindowsToolchainTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        for name in ("bash", "uname", "gcc", "g++", "ar", "ranlib", "strip"):
            self.fake(name)

    def fake(self, name, body=None):
        path = self.bin / name
        path.write_text(body or f"#!/bin/sh\nexec /usr/bin/{name} \"$@\"\n")
        path.chmod(0o755)
        return path

    def fake_cross(self):
        for name in ("x86_64-w64-mingw32-gcc", "x86_64-w64-mingw32-g++",
                     "x86_64-w64-mingw32-ar", "x86_64-w64-mingw32-ranlib"):
            self.fake(name)

    def run_probe(self, path=None, env=None):
        full_env = {"PATH": f"{path or self.bin}:/usr/bin:/bin",
                    "ROOT": str(ROOT), "EZCORE_PLATFORM": "windows"}
        full_env.update(env or {})
        result = __import__("subprocess").run(
            ["bash", "-c", f"PLATFORM=windows; ROOT=$ROOT; . {PLATFORM_SH}; {PROBE}"],
            capture_output=True, text=True, env=full_env, cwd=str(self.dir))
        self.assertEqual(result.returncode, 0, result.stderr)
        return dict(line.split("=", 1) for line in result.stdout.splitlines()
                    if "=" in line)

    def test_linux_host_with_the_cross_compiler_cross_builds(self):
        self.fake("uname", "#!/bin/sh\necho Linux\n")
        self.fake_cross()
        out = self.run_probe()
        self.assertEqual(out["cross"], "1")
        self.assertEqual(out["real_cc"], str(self.bin / "x86_64-w64-mingw32-gcc"))

    def test_mingw_host_keeps_its_native_compiler(self):
        self.fake("uname", "#!/bin/sh\necho MINGW64_NT-10.0\n")
        self.fake_cross()
        out = self.run_probe()
        self.assertEqual(out["cross"], "0")
        self.assertEqual(out["real_cc"], str(self.bin / "gcc"))

    def test_linux_host_without_the_cross_compiler_does_not_cross_build(self):
        self.fake("uname", "#!/bin/sh\necho Linux\n")
        out = self.run_probe()
        self.assertEqual(out["cross"], "0")

    def test_explicit_real_cc_wins(self):
        self.fake("uname", "#!/bin/sh\necho Linux\n")
        self.fake_cross()
        out = self.run_probe(env={"REAL_CC": "/opt/toolchain/bin/gcc"})
        self.assertEqual(out["cross"], "0")
        self.assertEqual(out["real_cc"], "/opt/toolchain/bin/gcc")


if __name__ == "__main__":
    unittest.main()
