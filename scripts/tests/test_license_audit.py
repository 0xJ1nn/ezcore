# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

"""Licence classification for the core audit.

The audit decides whether a core may ship by the class of its licence, so a
licence it does not recognise is the dangerous case: an unrecognised copyleft
licence could be shipped as if it were permissive. Each family the project
actually ships is checked here, and an AGPL core must be classed as GPL-3
family (the AGPL's network clause is an obligation to record, not a reason to
refuse it): the AGPL is compatible with a GPL-3 application, and the Sega
Mega Drive core is AGPL-licensed, so it is held: its licence obliges a source
offer the first release does not carry.
"""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "license_audit", ROOT / "scripts" / "license_audit.py")
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class LicenseClassTest(unittest.TestCase):
    def test_agpl_is_gpl3_compatible_not_unknown(self):
        # AGPL-3.0 is a GPL-3-compatible copyleft: shipping it beside the
        # GPL-3.0 app is allowed, provided its source offer is kept. Classing
        # it as CUSTOM made the audit print "review manually" and decide
        # nothing, which is how an unshippable licence could slip through.
        for licence in ("AGPL-3.0-or-later", "AGPL-3.0-only", "AGPLv3"):
            with self.subTest(licence=licence):
                self.assertEqual(audit.license_class(licence), "GPL-3")

    def test_known_families_keep_their_class(self):
        cases = {
            "GPL-3.0-only": "GPL-3",
            "GPL-2.0-or-later": "GPL-2-OR-LATER",
            "GPL-2.0-only": "GPL-2-ONLY",
            "GPL-2.0": "GPL-2-AMBIG",
            "MPL-2.0": "MPL-2",
            "MIT": "MIT",
            "Unlicense": "CUSTOM?",
            "CC BY-NC-SA 4.0": "NON-COMMERCIAL",
        }
        for licence, expected in cases.items():
            with self.subTest(licence=licence):
                self.assertEqual(audit.license_class(licence), expected)


if __name__ == "__main__":
    unittest.main()
