"""Tests for the high-risk gate: scripts/localize/risk.py and verify.py. No network."""
import contextlib
import copy
import io
import json
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))
sys.path.insert(0, str(REPO / "scripts/tests"))

from localize import catalog, coverage, drafts as drafts_module, engine, localize, project, risk, verify  # noqa: E402
from localize.drafts import Drafts  # noqa: E402
from test_localize_localize import MAIN, FakeEngine, RepoCase, plural, stated, unit  # noqa: E402

FINDER = "Nimbus/FileProviderExtension/Localizable.xcstrings"
SUBSTITUTED = {
    **unit("%#@removed@, %#@kept@"),
    "substitutions": {
        "removed": {"argNum": 1, "formatSpecifier": "lld", **plural(one="%arg gone", other="%arg gone")},
        "kept": {"argNum": 2, "formatSpecifier": "lld", **plural(one="%arg safe", other="%arg safe")},
    },
}


class Judge(FakeEngine):
    """Fails the texts in `bad`; `verdicts` and `backs` replace the whole answer."""

    def __init__(self, answers=None, bad=(), verdicts=None, backs=None, **more):
        super().__init__(answers, **more)
        self.bad, self.verdicts, self.backs = set(bad), verdicts, backs
        self.back_items, self.judge_items = [], []

    def back_translate(self, locale, items):
        self.back_items += copy.deepcopy(items)
        if self.backs is not None:
            return self.backs(items)
        return super().back_translate(locale, items)

    def judge(self, items):
        self.judge_items += copy.deepcopy(items)
        if self.verdicts is not None:
            return self.verdicts(items)
        return {i["key"]: not self.bad & set(catalog.texts(i["source"])) for i in items}


class MatchTests(unittest.TestCase):
    def test_the_words_and_their_endings(self):
        for text in (
            "Delete", "Deleting…", "deletion", "REMOVE", "Removal limit", "removed", "Erase it", "erasing",
            "Overwrite", "Overwritten", "overwrote", "Replace", "replacement", "replaced", "Trash", "trashed",
            "Free up space", "freed up", "Frees up", "free up", "Sync", "synced", "Syncing", "synchronize",
            "Password", "passwords", "Encrypt", "Encryption", "encrypted", "%lldremoved", "can’t be **deleted**",
            "auto_delete", "re-sync",
        ):
            with self.subTest(text):
                self.assertTrue(risk.matches(text, {}))

    def test_other_words(self):
        for text in ("asynchronous", "async", "Free", "Show up", "irreplaceable", "eras", "Save", "Free ups", "undeletedx"):
            with self.subTest(text):
                self.assertFalse(risk.matches(text, {}))

    def test_every_english_text_counts(self):
        def entry(content):
            return {"localizations": {"en": content}}

        forms = plural(one="%lld file", other="%lld files deleted")
        self.assertTrue(risk.matches("Key", entry(unit("Erase"))))
        self.assertTrue(risk.matches("Key", entry(forms)))
        self.assertTrue(risk.matches("Key", entry({"stringSet": {"values": ["Open", "Trash it"]}})))
        self.assertTrue(risk.matches("Key", entry({
            **unit("%#@a@"), "substitutions": {"a": {"argNum": 1, "formatSpecifier": "lld", **forms}}})))
        self.assertTrue(risk.matches("Delete button", entry(unit("Go"))))
        self.assertFalse(risk.matches("Key", {"localizations": {"es": unit("Delete")}}))


class ListTests(RepoCase):
    def refuse(self, **kwargs):
        with self.assertRaises(risk.ListsError) as caught:
            self.run_es(**kwargs)
        self.assertEqual(self.engine.items, [])
        return str(caught.exception)

    def test_an_unclassified_key_stops_the_run_and_is_named(self):
        for word in ("Delete", "Remove", "Erase", "Overwrite", "Replace", "Trash", "Free up", "Sync", "Password", "Encrypt"):
            with self.subTest(word):
                self.put(MAIN, {f"{word} it": {}, "Save": {}})
                before = self.snapshot()
                message = self.refuse()
                self.assertIn(f"{MAIN} '{word} it'", message)
                self.assertNotIn("Save", message)
                self.refuse(dry_run=True)
                self.assertEqual(risk.unclassified(self.repo), [f"{MAIN} '{word} it'"])
                self.assertEqual(self.snapshot(), before)

    def test_every_catalog_counts_and_each_on_its_own(self):
        self.put(MAIN, {"Delete": {}})
        self.put(FINDER, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        message = self.refuse()
        self.assertIn(f"{FINDER} 'Delete'", message)
        self.assertNotIn(f"{MAIN} 'Delete'", message)
        self.classify(high={MAIN: ["Delete"]}, reviewed={FINDER: ["Delete"]})
        self.run_es()
        self.assertTrue(risk.is_high("Delete", MAIN, self.repo))
        self.assertFalse(risk.is_high("Delete", FINDER, self.repo))
        self.assertTrue(risk.is_high("Delete", repo=self.repo))

    def test_untranslatable_keys_need_no_classification(self):
        self.put(MAIN, {"Delete": {"shouldTranslate": False}, "Remove": {"extractionState": "stale"}})
        self.assertEqual(risk.unclassified(self.repo), [])
        self.run_es()

    def test_a_listed_key_not_in_its_catalog_stops_the_run(self):
        self.put(MAIN, {"Delete": {}})
        for lists in ({"high": {MAIN: ["Delete", "Gone"]}}, {"high": {MAIN: ["Delete"]}, "reviewed": {MAIN: ["Gone"]}},
                      {"high": {MAIN: ["Delete"], FINDER: ["Gone"]}}):
            self.classify(**lists)
            self.assertIn("'Gone'", self.refuse())
        self.classify(high={MAIN: ["Delete"]}, reviewed={"Other.xcstrings": ["Save"]})
        self.assertIn("Other.xcstrings", self.refuse())

    def test_a_key_in_both_lists_stops_the_run(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]}, reviewed={MAIN: ["Delete"]})
        self.assertIn("both", self.refuse())

    def test_a_reviewed_key_is_reviewed_again_when_its_english_changes(self):
        self.put(MAIN, {"Sync": {}, "Quiet": {}})
        self.classify(reviewed={MAIN: ["Sync", "Quiet"]})
        self.run_es()
        for key in ("Sync", "Quiet"):  # also one without a risk word
            english = lambda e: e.setdefault("localizations", {}).update(en=stated("Delete all", "new"))  # noqa: E731
            self.edit(key, english)
            message = self.refuse()
            self.assertIn(f"{MAIN} '{key}'", message)
            self.assertIn("English changed", message)
            self.assertIn(drafts_module.digest(unit("Delete all")), message)
            self.refuse(dry_run=True)
            self.classify(reviewed={MAIN: ["Sync", "Quiet"]})
        self.run_es()

    def test_a_missing_or_broken_list_stops_the_run(self):
        self.put(MAIN, {"Save": {}})
        for text in ("<<<<<<<", "[]", '{"%s": "Save"}' % MAIN, '{"%s": [1]}' % MAIN, '{"%s": ["Save"], "%s": []}' % (MAIN, MAIN)):
            with self.subTest(text):
                (self.repo / risk.HIGH).write_text(text)
                self.refuse()
        (self.repo / risk.HIGH).unlink()
        self.refuse()
        self.classify()
        for text in ("[]", '{"%s": ["Save"]}' % MAIN, '{"%s": {"Save": 1}}' % MAIN, '{"%s": {"Save": "a", "Save": "b"}}' % MAIN):
            with self.subTest(text):
                (self.repo / risk.REVIEWED).write_text(text)
                self.refuse()

    def test_a_key_that_appears_during_the_run_stops_it(self):
        self.put(MAIN, {"Save": {}})
        self.put(FINDER, {"Open": {}})
        fake = FakeEngine()
        fake.before = lambda: self.put(FINDER, {"Open": {}, "Delete": {}})
        with self.assertRaises(risk.ListsError):
            self.run_es(fake)
        self.assertEqual([i["key"] for i in self.engine.items], ["Save"])

    def test_the_command_names_the_problem(self):
        self.put(MAIN, {"Delete": {}})
        for arguments in (["--dry-run"], []):
            err = io.StringIO()
            with contextlib.redirect_stderr(err), mock.patch.object(localize, "ClaudeEngine", lambda **_: FakeEngine()), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(localize.main(["--locale", "es", "--repo", str(self.repo), *arguments]), 1)
            self.assertIn("'Delete'", err.getvalue())

    def test_the_real_lists_are_sorted_and_disjoint(self):
        # Not whether they are complete: a contributor's new string needn't be
        # listed until a maintainer runs the script.
        read = {path: json.loads((REPO / path).read_text(encoding="utf-8")) for path in (risk.HIGH, risk.REVIEWED)}
        for lists in read.values():
            self.assertLessEqual(set(lists), set(project.CATALOGS))
            for keys in lists.values():
                self.assertEqual(list(keys), sorted(set(keys)))
        for rel in project.CATALOGS:
            self.assertEqual(set(read[risk.HIGH].get(rel, [])) & set(read[risk.REVIEWED].get(rel, [])), set())


class CheckTests(unittest.TestCase):
    def check(self, fake, *pairs):
        items = [{"key": k, "source": s, "translation": t} for k, s, t in pairs]
        return risk.check(fake, "es", items)

    def test_a_pass_and_a_failure(self):
        fake = Judge(bad=["Delete %@"])
        out = self.check(fake, ("a", unit("Delete %@"), unit("Guardar %@")), ("b", unit("Erase"), unit("Borrar")))
        self.assertEqual((out["a"].ok, out["a"].back_translation), (False, unit("Guardar %@")))
        self.assertEqual((out["b"].ok, out["b"].back_translation), (True, unit("Borrar")))

    def test_back_translation_items_hold_no_english(self):
        fake = Judge()
        self.check(
            fake, ("Delete forever", unit("Delete forever"), unit("Borrar")),
            ("Erase %lld", plural(one="Erase one", other="Erase %lld"), plural(one="Uno", many="%lld", other="%lld")),
            ("Subs", SUBSTITUTED, SUBSTITUTED),
        )
        sent = json.dumps(fake.back_items)
        for english in ("Delete", "Erase", "removed", "kept", "Subs"):
            self.assertNotIn(english, sent)
        self.assertEqual({k for item in fake.back_items for k in item}, {"key", "translation"})
        self.assertIn("%#@", sent)

    def test_the_judge_gets_every_form_of_both(self):
        forms = plural(one="Uno", many="%lld m", other="%lld")
        fake = Judge()
        out = self.check(fake, ("a", plural(one="One", other="%lld"), forms), ("b", SUBSTITUTED, SUBSTITUTED))
        self.assertEqual(fake.judge_items[0]["source"], plural(one="One", other="%lld"))
        self.assertEqual(fake.judge_items[0]["back_translation"], forms)
        self.assertEqual(fake.judge_items[1]["back_translation"], SUBSTITUTED)
        self.assertEqual(out["b"].back_translation, SUBSTITUTED)

    def test_only_true_passes(self):
        pair = ("Delete", unit("Delete"), unit("Borrar"))
        for verdict in (False, None, 1, "true", "yes", [True], {"same_meaning": True}):
            with self.subTest(verdict):
                result = self.check(Judge(verdicts=lambda i: {i[0]["key"]: verdict}), pair)["Delete"]
                # Only a real "no" is a lost meaning; the rest is no verdict.
                self.assertEqual((result.ok, result.lost), (False, verdict is False))
        for answer in ({}, None, [True], {"other": True}, True):
            with self.subTest(answer):
                result = self.check(Judge(verdicts=lambda _: answer), pair)["Delete"]
                self.assertEqual((result.ok, result.lost), (False, False))
        self.assertTrue(self.check(Judge(verdicts=lambda i: {i[0]["key"]: True}), pair)["Delete"].ok)

    def test_a_missing_or_malformed_back_translation_fails_unjudged(self):
        translation = plural(one="Uno", many="%lld", other="%lld")
        bad = (None, {}, [], "x", unit("x"), plural(one="One", other="%lld"), plural(one="One", many="", other="%lld"),
               plural(one="One", many=3, other="%lld"), plural(one="One", many=" ", other="%lld"))
        for back in bad:
            with self.subTest(back):
                fake = Judge(backs=lambda items: {items[0]["key"]: back})
                result = self.check(fake, ("a", plural(one="One", other="%lld"), translation))["a"]
                self.assertEqual((result.ok, result.lost, result.back_translation), (False, False, None))
                self.assertEqual(fake.judge_items, [])
        for answer in ({}, None, []):
            self.assertFalse(self.check(Judge(backs=lambda _: answer), ("a", unit("x"), unit("y")))["a"].ok)

    def test_one_failure_does_not_touch_the_others(self):
        fake = Judge(backs=lambda items: {items[1]["key"]: unit("B")})
        out = self.check(fake, ("a", unit("A"), unit("a")), ("b", unit("B"), unit("b")))
        self.assertEqual((out["a"].ok, out["b"].ok), (False, True))

    def test_a_shape_that_cannot_be_sent_fails(self):
        odd = {"variations": {"device": {"mac": unit("Borrar")}}}
        fake = Judge()
        self.assertFalse(self.check(fake, ("a", unit("Delete"), odd))["a"].ok)
        self.assertFalse(self.check(fake, ("a", odd, unit("Borrar")))["a"].ok)
        self.assertEqual(fake.back_items, [])

    def test_nothing_to_check_asks_nothing(self):
        fake = Judge()
        self.assertEqual(self.check(fake), {})
        self.assertEqual((fake.back_items, fake.judge_items), ([], []))

    def test_an_api_error_is_not_a_verdict(self):
        def down(_):
            raise engine.EngineError("down")

        with self.assertRaises(engine.EngineError):
            self.check(Judge(verdicts=down), ("a", unit("Delete"), unit("Borrar")))


class GateTests(RepoCase):
    def setUp(self):
        super().setUp()
        self.put(MAIN, {"Delete": {}, "Save": {}, "Sync": {}})
        self.classify(high={MAIN: ["Delete"]}, reviewed={MAIN: ["Sync"]})

    def english(self, key, value):
        self.edit(key, lambda e: e.setdefault("localizations", {}).update(en=stated(value, "new")))

    def held(self, key="Delete"):
        return self.drafts().is_held(MAIN, key, "es", catalog.english(key, self.strings()[key]))

    def test_a_failure_leaves_the_key_missing_and_held(self):
        report = self.run_es(Judge({"Delete": unit("Guardar")}, bad=["Delete"]))
        self.assertIsNone(self.es("Delete"))
        self.assertNotIn("localizations", self.strings()["Delete"])
        self.assertTrue(self.held())
        self.assertIsNotNone(self.es("Save"))
        self.assertEqual(report.translated, 2)
        self.assertEqual([h[:3] for h in report.held], [(MAIN, "es", "Delete")])
        self.assertEqual(coverage.report(self.repo)["es"]["held"], [(MAIN, "Delete")])
        self.assertEqual(coverage.report(self.repo)["es"]["missing"], [])

    def test_only_high_risk_drafts_are_checked(self):
        self.run_es(fake := Judge())
        self.assertEqual([i["translation"] for i in fake.back_items], [unit("Delete.")])
        self.assertEqual(self.es("Delete"), stated("Delete."))
        self.assertTrue(self.drafts().is_draft(MAIN, "Delete", "es", unit("Delete.")))

    def unchecked(self):
        """Engines whose check gives no answer for "Delete"."""
        return {
            "refused back-translation": Judge(backs=lambda _: {}),
            "refused judge": Judge(verdicts=lambda _: {}),
            "malformed back-translation": Judge(backs=lambda i: {i[0]["key"]: unit("")}),
            "malformed verdict": Judge(verdicts=lambda i: {i[0]["key"]: "false"}),
            "malformed answer": Judge(verdicts=lambda _: [False]),
        }

    def test_an_unchecked_draft_is_left_missing_and_retried(self):
        for name, fake in self.unchecked().items():
            with self.subTest(name):
                self.put(MAIN, {"Delete": {}})
                self.classify(high={MAIN: ["Delete"]})
                (self.repo / project.DRAFTS).unlink(missing_ok=True)
                report = self.run_es(fake)
                self.assertIsNone(self.es("Delete"))
                self.assertEqual(self.drafts().records, {})
                self.assertEqual((report.translated, report.held), (0, []))
                self.assertEqual([u[:3] for u in report.unchecked], [(MAIN, "es", "Delete")])
                self.assertIn("unchecked, will be retried", report.unchecked[0][3])
                self.assertEqual(coverage.report(self.repo)["es"]["missing"], [(MAIN, "Delete")])
                report = self.run_es(Judge())
                self.assertEqual((report.translated, report.unchecked), (1, []))
                self.assertEqual(self.es("Delete"), stated("Delete."))
                self.assertTrue(self.drafts().is_draft(MAIN, "Delete", "es", unit("Delete.")))

    def test_a_partial_answer_leaves_only_the_rest_unchecked(self):
        self.put(MAIN, {"Delete": {}, "Erase": {}, "Remove": {}})
        self.classify(high={MAIN: ["Delete", "Erase", "Remove"]})
        report = self.run_es(Judge(verdicts=lambda i: {i[0]["key"]: True, i[1]["key"]: False}))
        self.assertEqual(self.es("Delete"), stated("Delete."))
        self.assertEqual([h[2] for h in report.held], ["Erase"])
        self.assertEqual([u[2] for u in report.unchecked], ["Remove"])
        self.assertEqual((self.held("Erase"), self.held("Remove")), (True, False))
        self.run_es(Judge())
        self.assertEqual([i["key"] for i in self.engine.items], ["Remove"])
        self.assertEqual(self.es("Remove"), stated("Remove."))

    def test_an_unchecked_redraft_reads_as_missing_and_is_retried(self):
        for name, fake in self.unchecked().items():
            with self.subTest(name):
                self.put(MAIN, {"Delete": {}})
                self.classify(high={MAIN: ["Delete"]})
                (self.repo / project.DRAFTS).unlink(missing_ok=True)
                self.run_es(Judge())
                self.english("Delete", "Delete it")
                report = self.run_es(fake)
                self.assertIsNone(self.es("Delete"))
                self.assertFalse(self.held())
                self.assertIn("old draft was removed", report.unchecked[0][3])
                report = self.run_es(Judge())
                self.assertEqual((report.translated, report.source_changed), (1, []))
                self.assertEqual(self.es("Delete"), stated("Delete it."))
                self.assertNotIn("seen", json.dumps(self.drafts().records))

    def test_an_outdated_high_risk_draft_goes_whatever_happens(self):
        def down(*_):
            raise engine.EngineError("down")

        seen = []

        def outcome(name):
            fake = {
                "rejected": Judge({"Delete": unit("%@")}), "unanswered": Judge(drop=["Delete"]),
                "API error": Judge(fail_on="Delete"), "check down": Judge(verdicts=down), "lost": Judge(bad=["Keep"]),
                "passed": Judge(), "unchecked": Judge(verdicts=lambda _: {}),
            }[name]
            fake.before = lambda: seen.append(self.es("Delete"))
            return fake

        for name in ("rejected", "unanswered", "API error", "check down", "lost", "unchecked", "passed"):
            with self.subTest(name):
                self.put(MAIN, {"Delete": {}})
                self.classify(high={MAIN: ["Delete"]})
                (self.repo / project.DRAFTS).unlink(missing_ok=True)
                self.run_es(Judge({"Delete": unit("Conservar")}))
                self.english("Delete", "Keep")
                self.assertEqual(coverage.report(self.repo)["es"]["missing"], [(MAIN, "Delete")])
                seen.clear()
                with contextlib.suppress(engine.EngineError):
                    self.run_es(outcome(name))
                self.assertEqual(seen, [None])  # before the batch was sent
                self.assertEqual(self.es("Delete"), stated("Keep.") if name == "passed" else None)
                if name not in ("passed", "lost"):
                    self.assertEqual(coverage.report(self.repo)["es"]["missing"], [(MAIN, "Delete")])
                report = self.run_es(Judge())
                self.assertEqual(report.source_changed, [])

    def test_an_outdated_high_risk_draft_in_a_later_catalog_goes_before_the_first_batch(self):
        self.put(FINDER, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"], FINDER: ["Delete"]}, reviewed={MAIN: ["Sync"]})
        self.run_es(Judge())
        self.edit("Delete", lambda e: e["localizations"].update(en=stated("Keep", "new")), FINDER)
        self.put(MAIN, {**self.strings(), "New": {}})
        with self.assertRaises(engine.EngineError) as caught:
            self.run_es(Judge(fail_on="New"))
        self.assertIsNone(self.es("Delete", FINDER))
        self.assertEqual(caught.exception.report.outdated, [(FINDER, "es", "Delete")])

    def test_english_that_changes_during_the_run_takes_its_draft_out_too(self):
        self.put(FINDER, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"], FINDER: ["Delete"]}, reviewed={MAIN: ["Sync"]})
        self.run_es(Judge())
        self.put(MAIN, {**self.strings(), "New": {}})
        fake = Judge({"Delete": unit("%@")})  # rejected
        fake.before = lambda: self.edit("Delete", lambda e: e["localizations"].update(en=stated("Keep", "new")), FINDER)
        report = self.run_es(fake)
        self.assertIsNone(self.es("Delete", FINDER))
        self.assertEqual([r[2] for r in report.rejected], ["Delete"])

    def test_an_outdated_high_risk_draft_with_unwritable_english_goes_too(self):
        self.run_es(Judge())
        odd = {"variations": {"device": {"mac": stated("Keep", "new")}}}
        self.edit("Delete", lambda e: e["localizations"].update(en=odd))
        self.run_es(Judge())
        self.assertIsNone(self.es("Delete"))

    def test_only_outdated_high_risk_drafts_go(self):
        self.put(MAIN, {"Delete": {}, "Erase": {}, "Save": {}, "Sync": {}})
        self.classify(high={MAIN: ["Delete", "Erase"]}, reviewed={MAIN: ["Sync"]})
        self.run_es(Judge())
        # A person's value, whatever its English did; a current draft; one that isn't high.
        self.edit("Delete", lambda e: e["localizations"].update(es=stated("Mío")))
        self.english("Delete", "Keep")
        self.english("Save", "Save it")
        with self.assertRaises(engine.EngineError):
            self.run_es(Judge(fail_on="Save"))
        self.assertEqual(self.es("Delete"), stated("Mío"))
        self.assertEqual(self.es("Erase"), stated("Erase."))
        self.assertEqual(self.es("Save"), stated("Save."))
        # It still reads as missing, so a language can't ship with it.
        self.assertEqual(coverage.report(self.repo)["es"]["missing"], [(MAIN, "Save")])

    def test_a_dry_run_removes_nothing(self):
        self.run_es(Judge())
        self.english("Delete", "Keep")
        before = self.snapshot()
        self.assertEqual(self.run_es(dry_run=True).would_translate, 1)
        self.assertEqual(self.snapshot(), before)

    def test_an_interrupted_unchecked_redraft_is_drafted_again(self):
        self.run_es(Judge())
        self.english("Delete", "Delete it")
        with mock.patch.object(project, "write_text", mock.Mock(side_effect=OSError("disk full"))), \
                self.assertRaises(OSError):
            self.run_es(Judge(verdicts=lambda _: {}))
        self.assertTrue(self.drafts().is_draft(MAIN, "Delete", "es", catalog.content(self.strings()["Delete"], "es")))
        self.assertEqual(self.run_es(Judge()).translated, 1)
        self.assertEqual(self.es("Delete"), stated("Delete it."))

    def test_the_command_lists_unchecked_strings(self):
        out = io.StringIO()
        with mock.patch.object(localize, "ClaudeEngine", lambda **_: Judge(verdicts=lambda _: {})), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(localize.main(["--locale", "es", "--repo", str(self.repo)]), 0)
        self.assertIn("UNCHECKED", out.getvalue())
        self.assertNotIn("HELD", out.getvalue())

    def test_a_high_risk_draft_without_a_result_is_unchecked(self):
        with mock.patch.object(risk, "check", lambda *_: {}):
            report = self.run_es(Judge())
        self.assertIsNone(self.es("Delete"))
        self.assertFalse(self.held())
        self.assertEqual([u[2] for u in report.unchecked], ["Delete"])

    def test_a_rejected_draft_is_not_checked_or_held(self):
        self.run_es(fake := Judge({"Delete": unit("%@")}))
        self.assertEqual(fake.back_items, [])
        self.assertFalse(self.held())

    def test_a_held_key_is_tried_again_only_when_its_english_changes(self):
        self.run_es(Judge(bad=["Delete"]))
        before = self.snapshot()
        self.run_es(Judge())
        self.assertEqual(self.engine.items, [])
        self.assertEqual(self.snapshot(), before)
        self.english("Delete", "Delete it")
        self.run_es(Judge())
        self.assertEqual([i["key"] for i in self.engine.items], ["Delete"])
        self.assertEqual(self.es("Delete"), stated("Delete it."))
        self.assertFalse(self.held())

    def test_the_same_key_is_high_in_one_catalog_only(self):
        self.put(FINDER, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]}, reviewed={MAIN: ["Sync"], FINDER: ["Delete"]})
        self.run_es(Judge(bad=["Delete"]))
        self.assertIsNone(self.es("Delete"))
        self.assertEqual(self.es("Delete", FINDER), stated("Delete."))

    def test_a_held_redraft_loses_its_old_value(self):
        self.run_es(Judge())
        self.english("Delete", "Delete it")
        self.run_es(Judge(bad=["Delete it"]))
        self.assertIsNone(self.es("Delete"))
        self.assertTrue(self.held())
        # A person translates it: theirs, and never touched again.
        self.edit("Delete", lambda e: e["localizations"].update(es=stated("Elimínalo")))
        self.run_es(Judge())
        self.assertEqual((self.engine.items, self.es("Delete")), ([], stated("Elimínalo")))

    def test_an_interrupted_held_redraft_is_never_a_persons(self):
        real_write = project.write_text
        # "Save" is redrafted in the same batch. Writes: the old "Delete" out, the
        # old "Save" out, drafts.json, new values.
        for stop in (1, 2, 3, 4):
            with self.subTest(write=stop):
                self.put(MAIN, {"Delete": {}, "Save": {}, "Sync": {}})
                (self.repo / project.DRAFTS).unlink(missing_ok=True)
                self.run_es(Judge())
                self.english("Delete", "Delete it")
                self.english("Save", "Save it")
                count = []

                def failing(path, text):
                    count.append(path)
                    if len(count) >= stop:
                        raise OSError("disk full")
                    real_write(path, text)

                with mock.patch.object(project, "write_text", failing), self.assertRaises(OSError):
                    self.run_es(Judge(bad=["Delete it"]))
                value = catalog.content(self.strings()["Delete"], "es")
                if value is not None:  # the old draft, still known as one
                    self.assertTrue(self.drafts().is_draft(MAIN, "Delete", "es", value))
                self.assertEqual(value is None, stop > 1)
                self.assertEqual(self.held(), stop > 3)
                report = self.run_es(Judge(bad=["Delete it"]))
                self.assertEqual(report.source_changed, [])
                self.assertIsNone(self.es("Delete"))
                self.assertTrue(self.held())
                self.assertEqual(self.es("Save"), stated("Save it."))
                self.assertNotIn("seen", json.dumps(self.drafts().records))

    def test_an_interrupted_first_hold_is_tried_again(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        with mock.patch.object(project, "write_text", mock.Mock(side_effect=OSError("disk full"))), \
                self.assertRaises(OSError):
            self.run_es(Judge(bad=["Delete"]))
        self.assertFalse(self.held())
        self.assertIsNone(self.es("Delete"))
        self.run_es(Judge(bad=["Delete"]))
        self.assertTrue(self.held())

    def test_a_person_translating_during_the_run_wins_over_a_hold(self):
        fake = Judge(bad=["Delete"])
        fake.before = lambda: self.edit("Delete", lambda e: e.update(localizations={"es": stated("Eliminar")}))
        self.run_es(fake)
        self.assertEqual(self.es("Delete"), stated("Eliminar"))
        self.assertFalse(self.held())

    def test_an_api_error_in_the_check_writes_nothing_unchecked(self):
        def down(_):
            raise engine.EngineError("down")

        with self.assertRaises(engine.EngineError):
            self.run_es(Judge(verdicts=down))
        self.assertIsNone(self.es("Delete"))
        self.assertFalse(self.held())


class ReportTests(RepoCase):
    def report(self):
        return (self.repo / "docs/localization/high-risk-es.md").read_text(encoding="utf-8")

    def row(self, start):
        return [line for line in self.report().splitlines() if line.startswith(f"| {start}")]

    def test_the_rows(self):
        self.put(MAIN, {
            "Delete": {}, "Erase": {}, "Remove": {"localizations": {"es": stated("Quitar")}}, "Trash": {}, "Save": {},
        })
        self.classify(high={MAIN: ["Delete", "Erase", "Remove", "Trash"]})
        self.run_es(Judge({"Delete": unit("Eliminar"), "Erase": unit("Guardar"), "Trash": unit("%@")}, bad=["Erase"]))
        self.assertEqual(self.row("English"), ["| English | Translation | Back-translation | Held |"])
        self.assertEqual(self.row("Delete"), ["| Delete | Eliminar | Eliminar |  |"])
        self.assertEqual(self.row("Erase"), ["| Erase | Guardar | Guardar | held |"])
        self.assertEqual(self.row("Remove"), ["| Remove | Quitar | (not checked) |  |"])
        self.assertEqual(self.row("Trash"), ["| Trash | (missing) |  |  |"])
        self.assertIn(MAIN, self.report())
        self.assertNotIn("Save", self.report())

    def test_an_unchecked_string_is_marked_until_it_is_checked(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        self.run_es(Judge(verdicts=lambda _: {}))
        self.assertEqual(self.row("Delete"), ["| Delete | (missing) |  | unchecked, will be retried |"])
        self.run_es(Judge())
        self.assertEqual(self.row("Delete"), ["| Delete | Delete. | Delete. |  |"])

    def test_a_second_run_keeps_the_back_translations(self):
        self.put(MAIN, {"Delete": {}, "Erase": {}})
        self.classify(high={MAIN: ["Delete", "Erase"]})
        self.run_es(Judge(bad=["Erase"]))
        before = self.snapshot()
        self.run_es(Judge())
        self.assertEqual(self.engine.back_items, [])
        self.assertEqual(self.snapshot(), before)

    def test_an_edited_value_has_no_back_translation(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        self.run_es(Judge())
        self.edit("Delete", lambda e: e["localizations"].update(es=stated("Guardar")))
        self.run_es(Judge())
        self.assertEqual(self.row("Delete"), ["| Delete | Guardar | (not checked) |  |"])

    def test_a_held_key_a_person_translated_is_not_held(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        self.run_es(Judge(bad=["Delete"]))
        self.edit("Delete", lambda e: e.setdefault("localizations", {}).update(es=stated("Eliminar")))
        self.run_es(Judge())
        self.assertEqual(self.row("Delete"), ["| Delete | Eliminar | (not checked) |  |"])

    def test_cells_are_escaped(self):
        self.put(MAIN, {"Delete a|b\n**now** <b> `x` \\ _y_ %#@z@": {}})
        key = next(iter(self.strings()))
        self.classify(high={MAIN: [key]})
        self.run_es(Judge({key: unit(key.replace("Delete", "Borra"))}))
        row = self.row("Delete")
        self.assertEqual(len(row), 1)
        english = "Delete a\\|b<br>\\*\\*now\\*\\* &lt;b&gt; \\`x\\` \\\\ \\_y\\_ %\\#&#64;z&#64;"
        self.assertEqual(row[0].split(" | ")[0], "| " + english)

    def test_every_form_is_shown(self):
        en = {"localizations": {"en": {"variations": {"plural": {
            "one": stated("Delete %lld item", "new"), "other": stated("Delete %lld items", "new")}}}}}
        self.put(MAIN, {"Delete %lld": en, "Remove": {"localizations": {"en": SUBSTITUTED}}})
        self.classify(high={MAIN: ["Delete %lld", "Remove"]})
        self.run_es(Judge())
        self.assertIn("one: Delete %lld item<br>other: Delete %lld items", self.report())
        self.assertIn("removed, one: %arg gone", self.report())

    def test_no_file_without_high_risk_keys(self):
        self.put(MAIN, {"Save": {}})
        self.run_es()
        self.assertFalse((self.repo / "docs").exists())

    def test_it_is_written_when_the_run_stops(self):
        self.put(MAIN, {"Delete": {}, "Zed": {}})
        self.classify(high={MAIN: ["Delete"]})
        with self.assertRaises(engine.EngineError):
            self.run_es(Judge(fail_on="Zed"), batch_size=1, concurrency=1)
        self.assertEqual(self.row("Delete"), ["| Delete | Delete. | Delete. |  |"])

    def test_a_report_that_cannot_be_written_hides_no_error(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        with mock.patch.object(risk, "write_report", mock.Mock(side_effect=OSError("disk"))):
            with self.assertRaises(engine.EngineError):
                self.run_es(Judge(fail_on="Delete"))
            with self.assertRaises(OSError):
                self.run_es(Judge())

    def test_a_dry_run_writes_no_report(self):
        self.put(MAIN, {"Delete": {}})
        self.classify(high={MAIN: ["Delete"]})
        localize.run(self.repo, ["es"], None, dry_run=True)
        self.assertFalse((self.repo / "docs").exists())


class VerifyTests(RepoCase):
    def setUp(self):
        super().setUp()
        self.put(MAIN, {
            "Delete": {"localizations": {"es": stated("Eliminar", "translated")}},
            "Erase": {"localizations": {"es": stated("Guardar")}},
            "Remove": {}, "Save": {"localizations": {"es": stated("Guardar")}},
        })
        self.classify(high={MAIN: ["Delete", "Erase", "Remove"]})

    def verify(self, fake, *arguments):
        self.out, self.err = io.StringIO(), io.StringIO()
        with mock.patch.object(verify, "ClaudeEngine", lambda **_: fake), \
                contextlib.redirect_stdout(self.out), contextlib.redirect_stderr(self.err):
            return verify.main(["--locale", "es", "--repo", str(self.repo), *arguments])

    def test_it_checks_the_catalog_and_changes_nothing(self):
        before = self.snapshot()
        fake = Judge(bad=["Erase"])
        self.assertEqual(self.verify(fake), 1)
        self.assertEqual([i["translation"] for i in fake.back_items], [unit("Eliminar"), unit("Guardar")])
        self.assertIn("FAILED", self.out.getvalue())
        self.assertIn("'Erase'", self.out.getvalue())
        self.assertNotIn("'Delete'", self.out.getvalue())
        self.assertEqual(self.verify(Judge()), 0)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(fake.items, [])

    def test_a_value_the_script_would_reject_fails(self):
        self.put(MAIN, {"Delete %@": {"localizations": {"es": stated("Eliminar")}}})
        self.classify(high={MAIN: ["Delete %@"]})
        self.assertEqual(self.verify(Judge()), 1)
        self.assertIn("placeholders", self.out.getvalue())

    def test_a_value_that_could_not_be_checked_is_unchecked_not_failed(self):
        for fake in (Judge(verdicts=lambda _: {}), Judge(backs=lambda _: {}), Judge(verdicts=lambda i: {i[0]["key"]: 1})):
            before = self.snapshot()
            self.assertEqual(self.verify(fake), 1)
            self.assertIn("UNCHECKED", self.out.getvalue())
            self.assertNotIn("FAILED", self.out.getvalue())
            self.assertEqual(self.snapshot(), before)
        odd = {"variations": {"device": {"mac": stated("Eliminar")}}}
        self.put(MAIN, {"Delete": {"localizations": {"es": odd}}})
        self.classify(high={MAIN: ["Delete"]})
        self.assertEqual(self.verify(Judge()), 1)
        self.assertIn("UNCHECKED", self.out.getvalue())

    def test_batches(self):
        fake = Judge()
        self.assertEqual(self.verify(fake, "--batch-size", "1"), 0)
        self.assertEqual(len(fake.back_items), 2)

    def test_unclassified_keys_and_api_errors_exit_1(self):
        def down(_):
            raise engine.EngineError("down")

        self.assertEqual(self.verify(Judge(backs=down)), 1)
        self.assertIn("down", self.err.getvalue())
        self.put(MAIN, {"Delete": {}, "Overwrite": {}})
        self.classify(high={MAIN: ["Delete"]})
        self.assertEqual(self.verify(Judge()), 1)
        self.assertIn("'Overwrite'", self.err.getvalue())

    def test_german_is_verified_and_changes_nothing(self):
        forms = {"variations": {"plural": {"one": stated("%lld löschen"), "other": stated("%lld löschen")}}}
        en = {"variations": {"plural": {"one": stated("Delete %lld"), "other": stated("Delete %lld")}}}
        self.put(MAIN, {"Delete %lld": {"localizations": {"en": en, "de": forms}}})
        self.classify(high={MAIN: ["Delete %lld"]})
        before = self.snapshot()
        with mock.patch.object(verify, "ClaudeEngine", lambda **_: Judge()), contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(verify.main(["--locale", "de", "--repo", str(self.repo)]), 0)
        self.assertIn("1 high-risk", out.getvalue())
        self.assertEqual(self.snapshot(), before)
        with self.assertRaises(ValueError):
            localize.run(self.repo, ["de"], Judge())
        with self.assertRaises(ValueError):
            verify.main(["--locale", "xx", "--repo", str(self.repo)])

    def test_it_runs_as_a_module(self):
        done = subprocess.run(
            [sys.executable, "-m", "localize.verify", "--help"], cwd=REPO / "scripts", capture_output=True, text=True)
        self.assertEqual(done.returncode, 0)
        self.assertIn("--locale", done.stdout)


class RecordTests(unittest.TestCase):
    def test_the_check_is_kept_beside_the_hashes(self):
        h, drafts = drafts_module.digest, Drafts("drafts.json", {})
        drafts.record(MAIN, "a", "es", unit("A"), unit("a"), back=unit("A!"))
        drafts.hold(MAIN, "b", "es", unit("B"), draft=unit("b"), back=unit("B!"))
        self.assertEqual(drafts.records[MAIN], {
            "a": {"es": {"en": h(unit("A")), "value": h(unit("a")), "back": unit("A!")}},
            "b": {"es": {"en": h(unit("B")), "held": True, "draft": unit("b"), "back": unit("B!")}},
        })
        self.assertFalse(drafts.is_draft(MAIN, "b", "es", unit("b")))

    def test_the_check_belongs_to_one_english_and_one_value(self):
        drafts = Drafts("drafts.json", {})
        drafts.record(MAIN, "a", "es", unit("A"), unit("a"), back=unit("A!"))
        drafts.hold(MAIN, "b", "es", unit("B"), draft=unit("b"), back=unit("B!"))
        for key, en, value, expected in (
            ("a", "A", unit("a"), (None, unit("A!"))), ("a", "A", unit("z"), (None, None)), ("a", "Z", unit("a"), (None, None)),
            ("a", "A", None, (None, None)), ("b", "B", None, (unit("b"), unit("B!"))), ("b", "Z", None, (None, None)),
            ("b", "B", unit("b"), (None, None)), ("c", "C", None, (None, None)),
        ):
            with self.subTest(key=key, en=en, value=value):
                self.assertEqual(drafts.checked(MAIN, key, "es", unit(en), value), expected)


if __name__ == "__main__":
    unittest.main()
