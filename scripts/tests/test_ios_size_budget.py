# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Behavioural tests for scripts/ios_size_budget.py.

Each case builds a throwaway staging tree (the folder a Mac's core build
leaves behind), so the report, the per-core listing and the budget verdict
are checked without a Mach-O file or an Apple toolchain.
"""
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ios_size_budget  # noqa: E402

MIB = 1024 * 1024


def stage(root: Path, core: str, size: int) -> None:
    d = root / core
    d.mkdir(parents=True)
    (d / f"{core}_libretro.dylib").write_bytes(b"\0" * size)


class BudgetTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.staged = self.root / "cores-ios-arm64"
        self.staged.mkdir()
        self.budget_file = self.root / "ios-budget.json"
        self.budget_file.write_text(json.dumps({"schema": 1, "total_mib": 50}))

    def run_main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            rc = ios_size_budget.main([str(a) for a in argv])
        return rc, out.getvalue(), err.getvalue()

    def test_reports_each_core_and_the_total_under_budget(self):
        stage(self.staged, "alpha", 8 * MIB)
        stage(self.staged, "beta", 4 * MIB)
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 0, err)
        self.assertIn("alpha", out)
        self.assertIn("8.0 MiB", out)
        self.assertIn("beta", out)
        self.assertIn("4.0 MiB", out)
        self.assertIn("12.0 MiB", out)
        self.assertIn("50 MiB", out)
        self.assertIn("under budget", out)

    def test_the_total_over_budget_fails(self):
        stage(self.staged, "alpha", 30 * MIB)
        stage(self.staged, "beta", 30 * MIB)
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 1)
        self.assertIn("over budget", err)
        self.assertIn("60.0 MiB", err)

    def test_exactly_at_the_budget_passes(self):
        stage(self.staged, "alpha", 50 * MIB)
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 0, err)

    def test_counts_every_file_a_core_directory_ships(self):
        d = self.staged / "alpha"
        d.mkdir()
        (d / "alpha_libretro.dylib").write_bytes(b"\0" * (6 * MIB))
        (d / "system").mkdir()
        (d / "system" / "font.bin").write_bytes(b"\0" * (2 * MIB))
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 0, err)
        self.assertIn("8.0 MiB", out)

    def test_an_empty_core_directory_is_reported_not_counted(self):
        stage(self.staged, "alpha", 1 * MIB)
        (self.staged / "beta").mkdir()
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 0, err)
        self.assertIn("beta", out)
        self.assertIn("no artifact", out)

    def test_a_required_core_missing_from_the_staging_fails(self):
        stage(self.staged, "alpha", 1 * MIB)
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file,
                                     "--require", "alpha", "--require", "beta")
        self.assertEqual(rc, 1)
        self.assertIn("beta", err)

    def test_a_staging_directory_without_a_core_artifact_fails(self):
        (self.staged / "empty").mkdir()
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 1)
        self.assertIn("no core artifact", err)

    def test_a_missing_staging_directory_fails(self):
        rc, out, err = self.run_main(self.root / "nothing-here",
                                     "--budget", self.budget_file)
        self.assertEqual(rc, 1)
        self.assertIn("no staging directory", err)

    def test_an_unreadable_budget_is_an_error(self):
        self.budget_file.write_text("{not json")
        with self.assertRaises(SystemExit) as caught:
            ios_size_budget.load_budget(self.budget_file)
        self.assertIn("cannot read budget", str(caught.exception))

    def test_a_budget_without_a_total_is_an_error(self):
        self.budget_file.write_text(json.dumps({"schema": 1}))
        with self.assertRaises(SystemExit) as caught:
            ios_size_budget.load_budget(self.budget_file)
        self.assertIn("total_mib", str(caught.exception))

    def test_json_output_names_each_core_and_the_verdict(self):
        stage(self.staged, "alpha", 3 * MIB)
        stage(self.staged, "beta", 2 * MIB)
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file,
                                     "--json")
        self.assertEqual(rc, 0, err)
        report = json.loads(out)
        self.assertEqual(report["total_bytes"], 5 * MIB)
        self.assertEqual(report["budget_bytes"], 50 * MIB)
        self.assertEqual(report["verdict"], "under")
        self.assertEqual({c["id"]: c["bytes"] for c in report["cores"]},
                         {"alpha": 3 * MIB, "beta": 2 * MIB})

    def test_a_core_over_its_per_core_cap_fails(self):
        self.budget_file.write_text(json.dumps({
            "schema": 1,
            "total_mib": 50,
            "cores": {"alpha": 5, "beta": 10},
        }))
        stage(self.staged, "alpha", 6 * MIB)
        stage(self.staged, "beta", 4 * MIB)
        rc, out, err = self.run_main(self.staged, "--budget", self.budget_file)
        self.assertEqual(rc, 1)
        self.assertIn("alpha", err)
        self.assertIn("cap", err)

    def test_the_committed_budget_is_the_install_ceiling(self):
        """The real file exists, parses and stays within the store-friendly cap."""
        data = json.loads(ios_size_budget.DEFAULT_BUDGET.read_text())
        self.assertEqual(data["schema"], 1)
        self.assertLessEqual(data["total_mib"], 150)
        self.assertIsInstance(data.get("cores"), dict)
        self.assertGreater(len(data["cores"]), 0)
        self.assertLessEqual(sum(data["cores"].values()), data["total_mib"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
