"""Tests for scripts/localize/coverage.py."""
import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from localize import catalog, coverage, project  # noqa: E402
from localize.drafts import Drafts  # noqa: E402

MAIN = project.CATALOGS[0]


def es(value, state="needs_review"):
    return {"localizations": {"es": {"stringUnit": {"state": state, "value": value}}}}


class CoverageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        for rel in project.CATALOGS:
            (self.repo / rel).parent.mkdir(parents=True, exist_ok=True)
            self.put(rel, {})

    def put(self, rel, strings):
        catalog.save(self.repo / rel, {"sourceLanguage": "en", "strings": strings, "version": "1.0"})

    def hold(self, key, english):
        path = self.repo / project.DRAFTS
        path.parent.mkdir(parents=True, exist_ok=True)
        drafts = Drafts.load(path)
        drafts.hold(MAIN, key, "es", {"stringUnit": {"value": english}})
        drafts.save()

    def run_main(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = coverage.main(["--repo", str(self.repo), *args])
        return code, out.getvalue()

    def test_missing_fails_only_when_required(self):
        self.put(MAIN, {"Save": {}, "Open": es("Abrir")})
        self.assertEqual(self.run_main()[0], 0)
        code, out = self.run_main("--require", "es")
        self.assertEqual(code, 1)
        self.assertIn("Save", out)

    def test_complete_passes(self):
        self.put(MAIN, {"Open": es("Abrir"), "Old": {"extractionState": "stale"}, "N": {"shouldTranslate": False}})
        self.assertEqual(self.run_main("--require", "es")[0], 0)
        self.assertEqual(self.run_main("--require", "es", "--require", "fr")[0], 1)

    def test_held_passes_until_its_english_changes(self):
        self.put(MAIN, {"Delete": {}})
        self.hold("Delete", "Delete")
        self.assertEqual(self.run_main("--require", "es")[0], 0)
        self.hold("Delete", "Remove")
        self.assertEqual(self.run_main("--require", "es")[0], 1)

    def test_an_incomplete_plural_is_missing(self):
        forms = {c: {"stringUnit": {"state": "translated", "value": "%lld"}} for c in ("one", "other")}
        self.put(MAIN, {"%lld items": {"localizations": {
            "en": {"variations": {"plural": forms}}, "es": {"variations": {"plural": forms}}}}})
        self.assertEqual(self.run_main("--require", "es")[0], 1)
        forms["many"] = forms["other"]
        self.put(MAIN, {"%lld items": {"localizations": {
            "en": {"variations": {"plural": forms}}, "es": {"variations": {"plural": forms}}}}})
        self.assertEqual(self.run_main("--require", "es")[0], 0)

    def test_a_draft_of_older_english_is_missing(self):
        en = {"localizations": {"en": {"stringUnit": {"state": "new", "value": "Keep"}}}}
        for state in ("needs_review", "translated"):
            entry = es("Conservar", state)
            entry["localizations"].update(en["localizations"])
            self.put(MAIN, {"Delete": entry})
            path = self.repo / project.DRAFTS
            path.parent.mkdir(parents=True, exist_ok=True)
            for english, value, code in (("Delete", "Conservar", 1), ("Keep", "Conservar", 0), ("Delete", "Mío", 0)):
                drafts = Drafts(path, {})
                drafts.record(MAIN, "Delete", "es", {"stringUnit": {"value": english}}, {"stringUnit": {"value": value}})
                drafts.save()
                with self.subTest(state=state, english=english, value=value):
                    # The last is a person's value: the record isn't of it.
                    self.assertEqual(self.run_main("--require", "es")[0], code)

    def test_german_needs_its_own_plural_forms(self):
        self.assertEqual(project.required_categories("de"), ["one", "other"])

    def test_counts(self):
        self.put(MAIN, {"A": {}, "B": es("b"), "C": es("c", "translated"), "D": es("d", "translated"), "E": {}})
        self.hold("E", "E")
        counts = coverage.report(self.repo)["es"]
        self.assertEqual({k: len(v) for k, v in counts.items()},
                         {"missing": 1, "held": 1, "needs_review": 1, "translated": 2})

    def test_german_is_reported_when_a_catalog_has_it(self):
        self.assertNotIn("de", coverage.report(self.repo))
        self.put(MAIN, {"A": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "a"}}}}})
        self.assertIn("de", coverage.report(self.repo))


if __name__ == "__main__":
    unittest.main()
