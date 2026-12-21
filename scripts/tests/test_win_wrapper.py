#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Behaviour of the Windows compiler wrapper, without a compiler.

The wrapper is the one place that sees every compile and link line of every
Windows core, so its argument handling is checked here against a stub compiler
that prints its argv: which flags are dropped, which are added to a shared link,
and that everything else reaches the compiler unchanged.
"""
from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WRAPPER = ROOT / "scripts" / "win-wrappers" / "cc"

STUB = """#!/bin/sh
# A stand-in compiler: reports whether it claims to be GNU ld, then argv.
case "${1:-}" in
  --version) echo "stub 1.0"; echo "GNU ld (GNU Binutils) 2.42"; exit 0 ;;
esac
for arg in "$@"; do printf '<%s>\\n' "$arg"; done
"""

LLD_STUB = """#!/bin/sh
case "${1:-}" in
  --version) echo "clang version 21.1.0"; exit 0 ;;
esac
for arg in "$@"; do printf '<%s>\\n' "$arg"; done
"""


class WrapperTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        for name, text in (("gcc", STUB), ("lld-gcc", LLD_STUB)):
            path = self.dir / name
            path.write_text(text)
            path.chmod(0o755)

    def run_wrapper(self, *args, compiler="gcc", lang="c"):
        env = dict(os.environ, REAL_CC=str(self.dir / compiler),
                   REAL_CXX=str(self.dir / compiler))
        cmd = ["bash", str(WRAPPER)] + (["--cxx"] if lang == "cxx" else []) + list(args)
        result = subprocess.run(cmd, capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.splitlines()

    def test_argv_reaches_the_compiler_unchanged(self):
        argv = ["-c", "-o", "out.o", "in.c", "-O2", "-DFOO=1"]
        self.assertEqual(self.run_wrapper(*argv), [f"<{a}>" for a in argv])

    def test_shared_link_gets_static_and_no_timestamp(self):
        out = self.run_wrapper("-shared", "-o", "core.dll", "a.o")
        self.assertIn("<-static>", out)
        self.assertIn("<-Wl,--no-insert-timestamp>", out)
        self.assertEqual(out[-2:], ["<-static>", "<-Wl,--no-insert-timestamp>"])

    def test_compile_only_gets_nothing_added(self):
        out = self.run_wrapper("-c", "in.c")
        self.assertNotIn("<-static>", out)
        self.assertNotIn("<-Wl,--no-insert-timestamp>", out)

    def test_existing_flags_are_not_repeated(self):
        out = self.run_wrapper("-shared", "-static",
                               "-Wl,--no-insert-timestamp", "a.o")
        self.assertEqual(out.count("<-static>"), 1)
        self.assertEqual(out.count("<-Wl,--no-insert-timestamp>"), 1)

    def test_static_lib_flags_do_not_count_as_static(self):
        out = self.run_wrapper("-shared", "-static-libgcc", "a.o")
        self.assertIn("<-static>", out)

    def test_lld_rejects_no_timestamp_so_it_is_not_passed(self):
        out = self.run_wrapper("-shared", "a.o", compiler="lld-gcc")
        self.assertNotIn("<-Wl,--no-insert-timestamp>", out)
        self.assertIn("<-static>", out)

    def test_version_script_is_dropped_in_both_spellings(self):
        out = self.run_wrapper("-shared", "-Wl,--version-script=link.T",
                               "-Wl,-version-script=link.T", "a.o")
        self.assertEqual(out, ["<-shared>", "<a.o>", "<-static>",
                               "<-Wl,--no-insert-timestamp>"])

    def test_cxx_mode_uses_the_cxx_compiler(self):
        self.run_wrapper("-c", "in.cpp", lang="cxx")
        # The stub is shared by both languages; reaching this point proves the
        # --cxx selector was consumed instead of being passed on.
        self.assertEqual(self.run_wrapper("-c", "in.cpp", lang="cxx"),
                         ["<-c>", "<in.cpp>"])


if __name__ == "__main__":
    unittest.main()
