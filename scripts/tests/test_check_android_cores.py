# SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

import hashlib
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_android_cores import problems  # noqa: E402


class CheckAndroidCores(unittest.TestCase):
    def app(self, cores, catalog):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        path = Path(folder.name) / "app.apk"
        with zipfile.ZipFile(path, "w") as z:
            z.writestr("assets/flutter_assets/cores/catalog.json", json.dumps(catalog))
            for name, data in cores.items():
                z.writestr(f"lib/arm64-v8a/{name}_libretro.so", data)
        return path

    def entry(self, data, delivery="bundled"):
        return {
            "delivery": {"android": delivery},
            "artifacts": {"android-arm64": hashlib.sha256(data).hexdigest()},
        }

    def test_untouched_cores_pass(self):
        path = self.app({"one": b"core"}, {"one": self.entry(b"core")})
        self.assertEqual(problems(path), [])

    def test_a_stripped_core_is_named(self):
        path = self.app({"one": b"cor"}, {"one": self.entry(b"core")})
        self.assertIn("one: differs", problems(path)[0])

    def test_a_missing_core_is_named_and_a_download_is_not(self):
        path = self.app({}, {"one": self.entry(b"a"), "two": self.entry(b"b", "download")})
        self.assertEqual(problems(path), ["one: not in the app"])


if __name__ == "__main__":
    unittest.main()
