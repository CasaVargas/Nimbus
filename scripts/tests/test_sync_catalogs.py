"""Tests for scripts/sync-catalogs.sh (needs macOS: it drives xcrun xcstringstool)."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "sync-catalogs.sh"

# (target, catalog path under the catalog root)
CATALOGS = [
    ("Nimbus", "Nimbus/Resources/Localizable.xcstrings"),
    ("Nimbus", "Nimbus/Resources/AppShortcuts.xcstrings"),
    ("FileProviderExtension", "FileProviderExtension/Localizable.xcstrings"),
    ("ShareExtension", "ShareExtension/Localizable.xcstrings"),
]


def catalog(strings=None):
    return {"sourceLanguage": "en", "strings": strings or {}, "version": "1.0"}


def write_json(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, indent=2, ensure_ascii=False) + "\n")


class SyncCatalogsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        tmp = Path(self._tmp.name)
        self.root = tmp / "Nimbus"
        self.derived = tmp / "DerivedData"
        self.sources = tmp / "src"
        self.sources.mkdir()
        for _, rel in CATALOGS:
            write_json(self.root / rel, catalog())
        for target, _ in CATALOGS:
            self.write_stringsdata(target, "Base", [])

    def write_stringsdata(self, target, name, keys, source_exists=True, table="Localizable"):
        source = self.sources / f"{target}-{name}.swift"
        if source_exists:
            source.write_text("// fixture\n")
        objs = self.derived / "Build/Intermediates.noindex/Nimbus.build/Debug" / f"{target}.build/Objects-normal/arm64"
        objs.mkdir(parents=True, exist_ok=True)
        data = {
            "source": str(source),
            "version": 1,
            "tables": {
                table: [
                    {"key": k, "comment": "", "location": {"startingColumn": 1, "startingLine": 1}}
                    for k in keys
                ]
            },
        }
        (objs / f"{name}.stringsdata").write_text(json.dumps(data))

    def run_script(self, *args):
        env = dict(os.environ, NIMBUS_CATALOG_ROOT=str(self.root))
        return subprocess.run(
            [str(SCRIPT), *args, str(self.derived)],
            capture_output=True, text=True, env=env,
        )

    def main_catalog(self):
        return self.root / "Nimbus/Resources/Localizable.xcstrings"

    def snapshot(self):
        return {rel: (self.root / rel).read_bytes() for _, rel in CATALOGS}

    def test_adds_missing_key(self):
        self.write_stringsdata("Nimbus", "View", ["New text"])
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        strings = json.loads(self.main_catalog().read_text())["strings"]
        self.assertIn("New text", strings)

    def test_second_run_changes_nothing(self):
        self.write_stringsdata("Nimbus", "View", ["New text"])
        self.assertEqual(self.run_script().returncode, 0)
        first = self.snapshot()
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(first, self.snapshot())

    def test_check_reports_and_does_not_write(self):
        self.write_stringsdata("Nimbus", "View", ["New text"])
        before = self.snapshot()
        result = self.run_script("--check")
        self.assertEqual(result.returncode, 1)
        self.assertIn("New text", result.stdout)
        self.assertIn("Run: scripts/sync-catalogs.sh <DerivedData> after a build, and commit the catalogs.", result.stdout)
        self.assertEqual(before, self.snapshot())

    def test_check_passes_when_in_sync(self):
        self.write_stringsdata("Nimbus", "View", ["New text"])
        self.assertEqual(self.run_script().returncode, 0)
        self.assertEqual(self.run_script("--check").returncode, 0)

    def test_missing_stringsdata_exits_2(self):
        for f in (self.derived / "Build/Intermediates.noindex/Nimbus.build/Debug/ShareExtension.build").rglob("*.stringsdata"):
            f.unlink()
        self.write_stringsdata("Nimbus", "View", ["New text"])
        before = self.snapshot()
        result = self.run_script()
        self.assertEqual(result.returncode, 2)
        self.assertIn("ShareExtension", result.stderr + result.stdout)
        self.assertEqual(before, self.snapshot())

    def test_ignores_stringsdata_of_deleted_source(self):
        self.write_stringsdata("Nimbus", "Gone", ["Ghost text"], source_exists=False)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        strings = json.loads(self.main_catalog().read_text())["strings"]
        self.assertNotIn("Ghost text", strings)

    def test_keeps_translation_and_marks_stale(self):
        write_json(self.main_catalog(), catalog({
            "Old text": {
                "localizations": {"es": {"stringUnit": {"state": "translated", "value": "Texto viejo"}}}
            }
        }))
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        entry = json.loads(self.main_catalog().read_text())["strings"]["Old text"]
        self.assertEqual(entry["extractionState"], "stale")
        self.assertEqual(entry["localizations"]["es"]["stringUnit"]["value"], "Texto viejo")


if __name__ == "__main__":
    unittest.main()
