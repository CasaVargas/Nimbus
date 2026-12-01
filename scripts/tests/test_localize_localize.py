"""Tests for scripts/localize/localize.py and engine.py, with fake engines: no network."""
import contextlib
import copy
import io
import json
import os
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))

from localize import catalog, engine, localize, project  # noqa: E402
from localize.drafts import Drafts  # noqa: E402

MAIN, SHORTCUTS = project.CATALOGS[0], "Nimbus/Nimbus/Resources/AppShortcuts.xcstrings"


def unit(value):
    return {"stringUnit": {"value": value}}


def stated(value, state="needs_review"):
    return {"stringUnit": {"state": state, "value": value}}


def plural(**forms):
    return {"variations": {"plural": {c: unit(v) for c, v in forms.items()}}}


class FakeEngine:
    """Answers from a table; anything else is the English with a mark that keeps its length close."""

    def __init__(self, answers=None, drop=(), fail_on=None):
        self.answers, self.drop, self.fail_on = answers or {}, set(drop), fail_on
        self.items, self.before = [], None

    def translate(self, locale, items):
        if self.before:
            self.before()
        if self.fail_on and any(i["key"] == self.fail_on for i in items):
            raise engine.EngineError("down")
        self.items += items
        return {
            i["key"]: copy.deepcopy(self.answers.get(i["key"]) or self.default(i))
            for i in items
            if i["key"] not in self.drop
        }

    @staticmethod
    def default(item):
        def walk(node):
            if isinstance(node, dict):
                if "plural" in node:
                    forms = node["plural"]
                    return {"plural": {c: walk(forms.get(c, forms["other"])) for c in item["categories"]}}
                return {k: walk(v) for k, v in node.items()}
            if isinstance(node, list):
                return [walk(v) for v in node]
            return node + "." if isinstance(node, str) and node != "lld" else node

        return walk(item["source"])

    def back_translate(self, locale, items):
        raise AssertionError("not used in this task")

    judge = back_translate


class RepoCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        for rel in project.CATALOGS:
            self.put(rel, {})

    def put(self, rel, strings):
        path = self.repo / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        catalog.save(path, {"sourceLanguage": "en", "strings": strings, "version": "1.0"})

    def strings(self, rel=MAIN):
        return catalog.load(self.repo / rel)["strings"]

    def es(self, key, rel=MAIN):
        return self.strings(rel)[key].get("localizations", {}).get("es")

    def edit(self, key, change, rel=MAIN):
        data = catalog.load(self.repo / rel)
        change(data["strings"][key])
        catalog.save(self.repo / rel, data)

    def drafts(self):
        return Drafts.load(self.repo / project.DRAFTS)

    def run_es(self, fake=None, **kwargs):
        self.engine = fake or FakeEngine()
        with contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
            return localize.run(self.repo, ["es"], self.engine, **kwargs)

    def snapshot(self):
        return {p: p.read_bytes() for p in self.repo.rglob("*") if p.is_file()}


class RunTests(RepoCase):
    def test_a_missing_entry_is_drafted_and_recorded(self):
        self.put(MAIN, {"Save": {"comment": "A button"}})
        report = self.run_es(FakeEngine({"Save": unit("Guardar")}))
        self.assertEqual(self.es("Save"), stated("Guardar"))
        self.assertTrue(self.drafts().is_draft(MAIN, "Save", "es", unit("Guardar")))
        self.assertEqual((report.translated, report.rejected), (1, []))
        item = self.engine.items[0]
        self.assertEqual((item["comment"], item["source"]), ("A button", unit("Save")))
        self.assertEqual(item["categories"], ["one", "many", "other"])

    def test_untranslatable_stale_and_empty_keys_are_skipped(self):
        self.put(MAIN, {
            "Nimbus": {"shouldTranslate": False}, "Old": {"extractionState": "stale"}, "": {}, "Save": {},
        })
        self.run_es()
        self.assertEqual([i["key"] for i in self.engine.items], ["Save"])

    def test_german_is_refused(self):
        for locale in ("de", "de-AT"):
            with self.assertRaises(ValueError) as caught:
                localize.run(self.repo, [locale], FakeEngine())
            self.assertEqual(str(caught.exception), "German is maintained by hand (#210)")
        with self.assertRaises(ValueError) as caught:
            localize.main(["--locale", "de"])
        self.assertEqual(str(caught.exception), "German is maintained by hand (#210)")

    def test_an_unknown_locale_is_refused(self):
        with self.assertRaises(ValueError):
            localize.run(self.repo, ["xx"], FakeEngine())

    def test_a_second_run_sends_nothing(self):
        self.put(MAIN, {"Save": {}})
        self.run_es()
        before = self.snapshot()
        report = self.run_es()
        self.assertEqual((self.engine.items, report.translated), ([], 0))
        self.assertEqual(self.snapshot(), before)

    def test_a_persons_value_is_never_changed(self):
        self.put(MAIN, {"Save": {}, "Open": {}, "Close": {"localizations": {"es": stated("Cerrar")}}})
        self.run_es()
        self.edit("Save", lambda e: e["localizations"].update(es=stated("Guardar", "translated")))
        self.edit("Open", lambda e: e["localizations"].update(es=stated("Abrir")))
        before = self.strings()
        # The English changes under all three.
        for key in ("Save", "Open", "Close"):
            self.edit(key, lambda e: e["localizations"].update(en=stated(e["localizations"]["es"]["stringUnit"]["value"] + " now", "new")))
        report = self.run_es()
        self.assertEqual(self.engine.items, [])
        for key in ("Save", "Open", "Close"):
            self.assertEqual(self.es(key), before[key]["localizations"]["es"])
        # "Close" never had a record, so its old English is unknown.
        self.assertEqual(report.source_changed, [(MAIN, "es", "Save"), (MAIN, "es", "Open")])

    def test_a_draft_marked_translated_is_still_a_draft(self):
        self.put(MAIN, {"Save": {}})
        self.run_es(FakeEngine({"Save": unit("Guardar")}))
        self.edit("Save", lambda e: e["localizations"].update(es=stated("Guardar", "translated"), en=stated("Save it", "new")))
        self.run_es(FakeEngine({"Save": unit("Guardarlo")}))
        self.assertEqual(self.es("Save"), stated("Guardarlo"))

    def test_english_changed_under_a_draft_is_drafted_again(self):
        self.put(MAIN, {"Save": {}})
        self.run_es(FakeEngine({"Save": unit("Guardar")}))
        self.edit("Save", lambda e: e["localizations"].update(en=stated("Save it", "new")))
        report = self.run_es(FakeEngine({"Save": unit("Guardarlo")}))
        self.assertEqual(self.es("Save"), stated("Guardarlo"))
        self.assertEqual(report.source_changed, [])
        self.assertTrue(self.drafts().is_draft(MAIN, "Save", "es", unit("Guardarlo")))
        self.run_es()
        self.assertEqual(self.engine.items, [])

    def test_a_new_english_unit_equal_to_the_key_changes_nothing(self):
        self.put(MAIN, {"Save": {}})
        self.run_es()
        self.edit("Save", lambda e: e["localizations"].update(en=stated("Save", "translated")))
        self.run_es()
        self.assertEqual(self.engine.items, [])

    def test_a_person_editing_during_the_run_wins(self):
        self.put(MAIN, {"Save": {}, "Open": {}})
        fake = FakeEngine()
        fake.before = lambda: self.edit("Save", lambda e: e.update(localizations={"es": stated("Mío")}))
        self.run_es(fake)
        self.assertEqual(self.es("Save"), stated("Mío"))
        self.assertFalse(self.drafts().is_draft(MAIN, "Save", "es", unit("Mío")))
        self.assertIsNotNone(self.es("Open"))

    def test_a_held_key_waits_for_its_english_to_change(self):
        self.put(MAIN, {"Delete": {}})
        drafts = self.drafts()
        drafts.hold(MAIN, "Delete", "es", unit("Delete"))
        drafts.save()
        self.run_es()
        self.assertEqual(self.engine.items, [])
        self.edit("Delete", lambda e: e.update(localizations={"en": stated("Delete it", "new")}))
        self.run_es()
        self.assertEqual([i["key"] for i in self.engine.items], ["Delete"])

    def test_rejected_translations_are_not_written(self):
        en = {"localizations": {"en": {"variations": {"plural": {
            "one": stated("%lld item", "translated"), "other": stated("%lld items", "translated")}}}}}
        self.put(MAIN, {"Drop %@": {}, "Add": {}, "Type %lld": {}, "Empty": {}, "%lld items": en})
        self.put(SHORTCUTS, {"Run ${applicationName}": {"localizations": {"en": {
            "stringSet": {"state": "new", "values": ["Run ${applicationName}"]}}}}})
        before = self.snapshot()
        report = self.run_es(FakeEngine({
            "Drop %@": unit("Quita"), "Add": unit("Suma %@"), "Type %lld": unit("Tipo %@"), "Empty": unit(" "),
            "%lld items": plural(one="%lld a", other="%lld b"),
            "Run ${applicationName}": {"stringSet": {"values": ["Ejecutar"]}},
        }))
        self.assertEqual(report.translated, 0)
        self.assertEqual({r[2] for r in report.rejected},
                         {"Drop %@", "Add", "Type %lld", "Empty", "%lld items", "Run ${applicationName}"})
        self.assertEqual(self.snapshot(), before)

    def test_a_rejected_redraft_keeps_the_old_draft_and_is_tried_again(self):
        self.put(MAIN, {"Save": {}})
        self.run_es(FakeEngine({"Save": unit("Guardar")}))
        self.edit("Save", lambda e: e["localizations"].update(en=stated("Save it", "new")))
        self.run_es(FakeEngine({"Save": unit("%@")}))
        self.assertEqual(self.es("Save"), stated("Guardar"))
        self.run_es(FakeEngine({"Save": unit("Guardarlo")}))
        self.assertEqual(self.es("Save"), stated("Guardarlo"))

    def test_a_positional_reorder_is_accepted(self):
        self.put(MAIN, {"%@ of %@": {"localizations": {"en": stated("%1$@ of %2$@", "new")}}})
        self.run_es(FakeEngine({"%@ of %@": unit("%2$@, %1$@")}))
        self.assertEqual(self.es("%@ of %@"), stated("%2$@, %1$@"))

    def test_a_string_set_gets_all_its_phrases_and_a_persons_is_left(self):
        def entry(**more):
            return {"localizations": {"en": {"stringSet": {"state": "new", "values": ["Run ${applicationName}"]}}, **more}}

        mine = {"stringSet": {"state": "new", "values": ["Mi ${applicationName}"]}}
        self.put(SHORTCUTS, {"Run": entry(), "Stop": entry(es=mine)})
        values = ["Ejecuta ${applicationName}", "Usa ${applicationName}"]
        self.run_es(FakeEngine({"Run": {"stringSet": {"values": values}}}))
        self.assertEqual(self.es("Run", SHORTCUTS), {"stringSet": {"state": "needs_review", "values": values}})
        self.assertEqual(self.es("Stop", SHORTCUTS), mine)

    def test_substitutions_round_trip(self):
        key = "%lld of %lld backups are up to date"
        entry = catalog.load(REPO / MAIN)["strings"][key]
        self.put(MAIN, {key: entry})
        report = self.run_es()
        self.assertEqual(report.rejected, [])
        es = self.es(key)
        for name, argument in (("state", 1), ("total", 2), ("upToDate", 1)):
            self.assertEqual(es["substitutions"][name]["argNum"], argument)
            self.assertEqual(es["substitutions"][name]["formatSpecifier"], "lld")
            self.assertEqual(set(es["substitutions"][name]["variations"]["plural"]), {"one", "many", "other"})
        self.assertTrue(self.drafts().is_draft(MAIN, key, "es", catalog.content(self.strings()[key], "es")))

    def test_warnings_are_reported_and_written(self):
        self.put(MAIN, {"Same": {}, "Long text": {}, "Trash it": {}})
        glossary = self.repo / "docs/localization/glossary-es.md"
        glossary.parent.mkdir(parents=True)
        glossary.write_text("| English | Translation | Note |\n|---|---|---|\n| Trash | Papelera | |\n")
        report = self.run_es(FakeEngine({
            "Same": unit("Same"), "Long text": unit("Un texto muy muy largo"), "Trash it": unit("Tíralo"),
        }))
        self.assertEqual(report.translated, 3)
        found = {(w[2], w[3].split()[0]) for w in report.warnings}
        self.assertEqual(len(report.warnings), 3)
        self.assertEqual({k for k, _ in found}, {"Same", "Long text", "Trash it"})
        self.assertEqual(self.es("Same"), stated("Same"))

    def test_a_dropped_batch_stays_missing_and_is_reported(self):
        self.put(MAIN, {"A": {}, "B": {}, "C": {}})
        report = self.run_es(FakeEngine(drop=["B"]), batch_size=1)
        self.assertIsNone(self.es("B"))
        self.assertIsNotNone(self.es("A"))
        self.assertIsNotNone(self.es("C"))
        self.assertEqual([w[:3] for w in report.warnings if "no answer" in w[3]], [(MAIN, "es", "B")])

    def test_an_api_error_stops_the_run_and_keeps_earlier_batches(self):
        self.put(MAIN, {"Alpha": {}, "Beta": {}, "Gamma": {}})
        with self.assertRaises(engine.EngineError):
            self.run_es(FakeEngine(fail_on="Beta"), batch_size=1, concurrency=1)
        self.assertIsNotNone(self.es("Alpha"))
        self.assertIsNone(self.es("Beta"))
        self.assertIsNone(self.es("Gamma"))
        self.assertEqual([i["key"] for i in self.engine.items], ["Alpha"])
        self.assertTrue(self.drafts().is_draft(MAIN, "Alpha", "es", unit("Alpha.")))

    def test_an_error_with_many_batches_waiting_does_not_hang(self):
        self.put(MAIN, {f"Key {n}": {} for n in range(40)})
        done = []

        def go():
            with self.assertRaises(engine.EngineError):
                self.run_es(FakeEngine(fail_on="Key 0"), batch_size=1, concurrency=4)
            done.append(True)

        thread = threading.Thread(target=go, daemon=True)
        thread.start()
        thread.join(20)
        self.assertEqual(done, [True])

    def test_an_answer_for_a_key_that_was_not_asked_is_ignored(self):
        self.put(MAIN, {"Save": {}, "Mine": {"localizations": {"es": stated("Mío")}}})
        fake = FakeEngine()
        fake.translate = lambda locale, items: {"Save": unit("Guardar"), "Mine": unit("Suyo"), "Ghost": unit("?")}
        report = self.run_es(fake)
        self.assertEqual(self.es("Mine"), stated("Mío"))
        self.assertEqual(report.translated, 1)

    def test_catalogs_are_written_on_the_calling_thread(self):
        self.put(MAIN, {f"Key {n}": {} for n in range(6)})
        seen, real = set(), catalog.save
        with mock.patch.object(catalog, "save", lambda *a: (seen.add(threading.get_ident()), real(*a))):
            self.run_es(batch_size=1, concurrency=4)
        self.assertEqual(seen, {threading.get_ident()})

    def test_dry_run_writes_nothing_and_needs_no_engine(self):
        self.put(MAIN, {"Save": {}, "Open": {}})
        before = self.snapshot()
        with contextlib.redirect_stdout(io.StringIO()):
            report = localize.run(self.repo, ["es"], None, dry_run=True)
        self.assertEqual((report.translated, report.would_translate), (0, 2))
        self.assertEqual(self.snapshot(), before)

    def test_the_dry_run_command_imports_no_sdk(self):
        self.put(MAIN, {"Save": {}})
        out = io.StringIO()
        with mock.patch.dict(sys.modules, {"anthropic": None}), contextlib.redirect_stdout(out):
            self.assertEqual(localize.main(["--locale", "es", "--dry-run", "--repo", str(self.repo)]), 0)
        self.assertIn("1", out.getvalue())

    def test_the_real_catalogs_take_a_draft_of_every_key(self):
        for rel in project.CATALOGS:
            (self.repo / rel).write_bytes((REPO / rel).read_bytes())
        report = self.run_es()
        self.assertEqual(report.rejected, [])
        self.assertGreater(report.translated, 1000)


class FakeMessages:
    def __init__(self, *responses):
        self.responses, self.calls = list(responses), []

    def create(self, **kwargs):
        self.calls.append(kwargs)
        response = self.responses.pop(0)
        if isinstance(response, Exception):
            raise response
        return response


def answer(payload, stop="end_turn"):
    text = payload if isinstance(payload, str) else json.dumps(payload)
    return SimpleNamespace(stop_reason=stop, content=[SimpleNamespace(type="thinking"), SimpleNamespace(type="text", text=text)])


class ClaudeEngineTests(RepoCase):
    def claude(self, *responses):
        self.messages = FakeMessages(*responses)
        return engine.ClaudeEngine(client=SimpleNamespace(messages=self.messages), repo=self.repo)

    ITEMS = [
        {"key": "Save", "comment": "A button", "source": unit("Save"), "categories": ["one", "many", "other"]},
        {"key": "%lld items", "comment": "", "source": plural(one="%lld item", other="%lld items"),
         "categories": ["one", "many", "other"]},
        {"key": "two", "comment": "", "categories": ["one", "many", "other"], "source": {
            **unit("%#@a@"), "substitutions": {"a": {"argNum": 1, "formatSpecifier": "lld", **plural(one="%arg x", other="%arg xs")}}}},
        {"key": "Run", "comment": "", "source": {"stringSet": {"values": ["Run ${applicationName}"]}}, "categories": ["other"]},
    ]

    def test_answers_become_catalog_content(self):
        forms = {"one": "%lld a", "many": "%lld b", "other": "%lld c"}
        claude = self.claude(answer({"translations": [
            {"id": 0, "text": "Guardar"}, {"id": 1, "forms": {**forms, "two": "x"}},
            {"id": 2, "text": "%#@a@", "substitutions": [{"name": "a", "forms": {c: "%arg" for c in forms}}]},
            {"id": 3, "phrases": ["Ejecuta ${applicationName}"]}, {"id": 99, "text": "?"},
        ]}))
        out = claude.translate("es", self.ITEMS)
        self.assertEqual(set(out), {"Save", "%lld items", "two", "Run"})
        self.assertEqual(out["Save"], unit("Guardar"))
        self.assertEqual(out["%lld items"], plural(**forms))
        self.assertEqual(out["two"]["substitutions"]["a"]["argNum"], 1)
        self.assertEqual(out["two"]["substitutions"]["a"]["formatSpecifier"], "lld")
        self.assertEqual(out["Run"], {"stringSet": {"values": ["Ejecuta ${applicationName}"]}})
        for item in self.ITEMS[:3]:
            self.assertIsNone(catalog.validate(item["source"], out[item["key"]], "es"))

    def test_the_request(self):
        glossary = self.repo / "docs/localization/glossary-es.md"
        glossary.parent.mkdir(parents=True)
        glossary.write_text("| English | Translation | Note |\n|---|---|---|\n| Trash | Papelera | |\n")
        self.claude(answer({"translations": []})).translate("es", self.ITEMS)
        call = self.messages.calls[0]
        self.assertEqual(call["model"], "claude-sonnet-5-5")
        self.assertEqual(call["output_config"]["effort"], "low")
        self.assertEqual(call["output_config"]["format"]["type"], "json_schema")
        for text in ("a macOS cloud storage manager", "tú", "| Trash | Papelera | |"):
            self.assertIn(text, call["system"])
        self.assertIn("A button", call["messages"][0]["content"])

    def test_every_language_has_a_name_and_a_register(self):
        for locale, word in (("es", "tú"), ("fr", "vous"), ("ja", "です/ます"), ("zh-Hans", "neutral"), ("pt-BR", "você")):
            self.assertIn(word, engine.system_prompt(locale, ""))
        self.assertEqual(set(engine.LANGUAGES), set(project.LOCALES))

    def test_refusals_and_odd_stops_leave_keys_missing(self):
        for response in (answer("", "refusal"), answer('{"translations": [', "max_tokens"), answer("not json"),
                         answer({"other": 1}), answer({"translations": [{"text": "x"}, "y"]}),
                         SimpleNamespace(stop_reason="end_turn", content=[])):
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                self.assertEqual(self.claude(response).translate("es", self.ITEMS), {})
            self.assertIn("4 keys left missing", err.getvalue())

    def test_api_errors_stop_the_run_without_the_key(self):
        claude = self.claude(RuntimeError("Illegal header value b'sk-ant-secret_1-x\\n'; other-secret"))
        with mock.patch.dict(os.environ, {"ANTHROPIC_API_KEY": "other-secret\n"}):
            with self.assertRaises(engine.EngineError) as caught:
                claude.translate("es", self.ITEMS)
        self.assertNotIn("secret", str(caught.exception))
        self.assertIn("RuntimeError", str(caught.exception))
        self.assertTrue(caught.exception.__suppress_context__)

    def test_back_translation_never_sends_the_key_or_the_english(self):
        claude = self.claude(answer({"translations": [{"id": 0, "text": "Keep"}]}))
        item = {"key": "Delete forever", "translation": unit("Borrar"), "source": unit("Delete forever")}
        self.assertEqual(claude.back_translate("es", [item]), {"Delete forever": unit("Keep")})
        self.assertNotIn("Delete forever", json.dumps(self.messages.calls[0]["messages"]) + self.messages.calls[0]["system"])

    def test_back_translation_of_forms_asks_for_the_translations_categories(self):
        forms = {"one": "a", "many": "b", "other": "c"}
        claude = self.claude(answer({"translations": [{"id": 0, "forms": forms}]}))
        out = claude.back_translate("es", [{"key": "k", "translation": plural(**forms)}])
        self.assertEqual(out, {"k": plural(**forms)})

    def test_judge(self):
        claude = self.claude(answer({"results": [{"id": 0, "same_meaning": True}, {"id": 1, "same_meaning": False}]}))
        items = [{"key": k, "source": unit("x"), "back_translation": unit("y")} for k in ("a", "b", "c")]
        self.assertEqual(claude.judge(items), {"a": True, "b": False})


if __name__ == "__main__":
    unittest.main()
