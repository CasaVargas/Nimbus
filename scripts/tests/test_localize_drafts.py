"""Tests for scripts/localize/drafts.py: which translations are the script's own."""
import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from localize.drafts import Drafts  # noqa: E402

CAT, KEY = "A.xcstrings", "Save"
EN, ES = {"stringUnit": {"value": "Save"}}, {"stringUnit": {"value": "Guardar — ñ"}}


def h(content):
    text = json.dumps(content, sort_keys=True)
    return hashlib.sha256(text.encode()).hexdigest()[:16]


class DraftsTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "drafts.json"
        self.drafts = Drafts.load(self.path)

    def test_the_file_layout(self):
        self.drafts.record(CAT, KEY, "es", EN, ES)
        self.drafts.hold(CAT, "Delete", "es", EN)
        self.drafts.save()
        self.assertEqual(
            json.loads(self.path.read_text(encoding="utf-8")),
            {CAT: {KEY: {"es": {"en": h(EN), "value": h(ES)}}, "Delete": {"es": {"en": h(EN), "held": True}}}},
        )
        self.assertEqual([p.name for p in self.path.parent.iterdir()], ["drafts.json"])

    def test_the_hash_ignores_key_order(self):
        self.drafts.record(CAT, KEY, "es", EN, {"a": {"x": 1, "y": 2}, "b": 3})
        self.assertTrue(self.drafts.is_draft(CAT, KEY, "es", {"b": 3, "a": {"y": 2, "x": 1}}))

    def test_a_draft_is_one_only_while_its_value_matches(self):
        self.assertFalse(self.drafts.is_draft(CAT, KEY, "es", ES))
        self.drafts.record(CAT, KEY, "es", EN, ES)
        self.assertTrue(self.drafts.is_draft(CAT, KEY, "es", ES))
        self.assertFalse(self.drafts.is_draft(CAT, KEY, "es", {"stringUnit": {"value": "Salvar"}}))
        self.assertFalse(self.drafts.is_draft(CAT, KEY, "fr", ES))
        self.assertFalse(self.drafts.is_draft("B.xcstrings", KEY, "es", ES))

    def test_source_changed_needs_a_record(self):
        self.assertFalse(self.drafts.source_changed(CAT, KEY, "es", EN))
        self.drafts.record(CAT, KEY, "es", EN, ES)
        self.assertFalse(self.drafts.source_changed(CAT, KEY, "es", EN))
        self.assertTrue(self.drafts.source_changed(CAT, KEY, "es", {"stringUnit": {"value": "Save it"}}))

    def test_held_until_the_english_changes(self):
        self.drafts.hold(CAT, KEY, "es", EN)
        self.assertTrue(self.drafts.is_held(CAT, KEY, "es", EN))
        self.assertFalse(self.drafts.is_held(CAT, KEY, "es", ES))
        self.assertFalse(self.drafts.is_draft(CAT, KEY, "es", ES))
        self.drafts.record(CAT, KEY, "es", EN, ES)
        self.assertFalse(self.drafts.is_held(CAT, KEY, "es", EN))

    def test_seen(self):
        mine, again = {"stringUnit": {"value": "Mío"}}, {"stringUnit": {"value": "Mío 2"}}
        changed = {"stringUnit": {"value": "Save it"}}
        self.drafts.see(CAT, KEY, "es", EN, mine)
        self.assertEqual(self.drafts.records, {CAT: {KEY: {"es": {"en": h(EN), "seen": h(mine)}}}})
        self.assertFalse(self.drafts.is_draft(CAT, KEY, "es", mine))
        self.drafts.see(CAT, KEY, "es", changed, mine)
        self.assertTrue(self.drafts.source_changed(CAT, KEY, "es", changed))
        self.drafts.see(CAT, KEY, "es", changed, again)
        self.assertEqual(self.drafts.records[CAT][KEY]["es"], {"en": h(changed), "seen": h(again)})
        self.drafts.record(CAT, KEY, "es", EN, ES)
        self.drafts.see(CAT, KEY, "es", changed, mine)
        self.assertEqual(self.drafts.records[CAT][KEY]["es"], {"en": h(EN), "seen": h(mine)})

    def test_saves_and_loads(self):
        self.drafts.record(CAT, KEY, "es", EN, ES)
        self.drafts.save()
        first = self.path.read_bytes()
        again = Drafts.load(self.path)
        self.assertTrue(again.is_draft(CAT, KEY, "es", ES))
        again.save()
        self.assertEqual(self.path.read_bytes(), first)

    def test_a_broken_file_is_an_error_not_an_empty_one(self):
        self.path.write_text("<<<<<<< HEAD")
        with self.assertRaises(ValueError):
            Drafts.load(self.path)


if __name__ == "__main__":
    unittest.main()
