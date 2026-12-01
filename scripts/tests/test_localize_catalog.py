"""Tests for scripts/localize/catalog.py: reading, validating and writing catalogs."""
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))

from localize import catalog, project  # noqa: E402


def unit(value):
    return {"stringUnit": {"value": value}}


def plural(**forms):
    return {"variations": {"plural": {c: unit(v) for c, v in forms.items()}}}


def sub(arg, **forms):
    return {"argNum": arg, "formatSpecifier": "lld", **plural(**forms)}


def subs(sentence, **substitutions):
    return {**unit(sentence), "substitutions": substitutions}


def phrases(*values):
    return {"stringSet": {"values": list(values)}}


class RoundTripTests(unittest.TestCase):
    def test_every_committed_catalog_round_trips(self):
        self.assertEqual(len(project.CATALOGS), 6)
        with tempfile.TemporaryDirectory() as tmp:
            for rel in project.CATALOGS:
                with self.subTest(rel):
                    copy = Path(tmp) / rel.replace("/", "-")
                    shutil.copy(REPO / rel, copy)
                    catalog.save(copy, catalog.load(copy))
                    self.assertEqual(copy.read_bytes(), (REPO / rel).read_bytes())

    def test_a_new_file_has_xcodes_layout_and_no_final_newline(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "New.xcstrings"
            catalog.save(path, {"sourceLanguage": "en", "strings": {"b": {}, "a": {}}, "version": "1.0"})
            self.assertEqual(
                path.read_text(encoding="utf-8"),
                '{\n  "sourceLanguage" : "en",\n  "strings" : {\n    "b" : {\n\n    },\n    "a" : {\n\n    }\n  },\n'
                '  "version" : "1.0"\n}',
            )
            self.assertEqual([p.name for p in Path(tmp).iterdir()], ["New.xcstrings"])


class ContentTests(unittest.TestCase):
    def test_absent_and_empty_are_none(self):
        self.assertIsNone(catalog.content({}, "es"))
        entry = {"localizations": {"es": {"stringUnit": {"state": "new", "value": ""}}}}
        self.assertIsNone(catalog.content(entry, "es"))

    def test_states_are_dropped_and_a_substitution_named_state_is_kept(self):
        data = catalog.load(REPO / project.CATALOGS[0])
        entry = data["strings"]["%lld of %lld backups are up to date"]
        content = catalog.content(entry, "en")
        self.assertEqual(content["stringUnit"], {"value": "%#@upToDate@ of %#@total@ %#@state@"})
        self.assertEqual(set(content["substitutions"]), {"state", "total", "upToDate"})
        self.assertEqual(content["substitutions"]["state"]["argNum"], 1)
        self.assertEqual(
            content["substitutions"]["state"]["variations"]["plural"]["one"], {"stringUnit": {"value": "is up to date"}}
        )

    def test_string_set(self):
        entry = {"localizations": {"es": {"stringSet": {"state": "new", "values": ["a", "b"]}}}}
        self.assertEqual(catalog.content(entry, "es"), phrases("a", "b"))

    def test_english_is_the_unit_else_the_key(self):
        self.assertEqual(catalog.english("Save", {}), unit("Save"))
        entry = {"localizations": {"en": {"stringUnit": {"state": "new", "value": "Never"}}}}
        self.assertEqual(catalog.english("Never notify", entry), unit("Never"))

    def test_writing_keeps_the_entry_sorted_and_marks_every_unit(self):
        entry = {"comment": "c", "shouldTranslate": True, "localizations": {"en": {}, "fr": {}}}
        catalog.write(entry, "es", subs("%#@n@ x", n=sub(1, one="%arg a", many="%arg b", other="%arg c")))
        self.assertEqual(list(entry["localizations"]), ["en", "es", "fr"])
        es = entry["localizations"]["es"]
        self.assertEqual(es["stringUnit"], {"state": "needs_review", "value": "%#@n@ x"})
        n = es["substitutions"]["n"]
        self.assertEqual(list(n), ["argNum", "formatSpecifier", "variations"])
        self.assertEqual(list(n["variations"]["plural"]), ["many", "one", "other"])
        self.assertEqual(n["variations"]["plural"]["many"]["stringUnit"], {"state": "needs_review", "value": "%arg b"})

    def test_writing_into_an_empty_entry_puts_localizations_in_order(self):
        entry = {"comment": "c", "shouldTranslate": True}
        catalog.write(entry, "es", unit("x"))
        self.assertEqual(list(entry), ["comment", "localizations", "shouldTranslate"])


class ValidateTests(unittest.TestCase):
    def ok(self, source, translation, locale="es"):
        self.assertIsNone(catalog.validate(source, translation, locale))

    def bad(self, source, translation, text, locale="es"):
        reason = catalog.validate(source, translation, locale)
        self.assertIsNotNone(reason, f"accepted {translation}")
        self.assertIn(text, reason)

    def test_plain(self):
        self.ok(unit("Save"), unit("Guardar"))
        self.bad(unit("Save"), unit(" \n"), "empty")
        self.bad(unit("Save"), {}, "empty")
        self.bad(unit("Save"), plural(one="a", many="b", other="c"), "shape")
        self.bad(unit("Save"), unit(None), "empty")

    def test_placeholders(self):
        self.ok(unit("Copy %@"), unit("Copiar %@"))
        self.ok(unit("Copy %@"), unit("Copiar %1$@"))
        self.bad(unit("Copy %@"), unit("Copiar"), "placeholders")
        self.bad(unit("Copy %@"), unit("Copiar %@ %@"), "placeholders")
        self.bad(unit("Copy %@"), unit("Copiar %lld"), "placeholders")
        self.bad(unit("%lld x"), unit("%d x"), "placeholders")
        self.bad(unit("Save"), unit("Guardar %arg"), "placeholders")
        self.bad(unit("Copy %@"), unit("Copiar %2$@"), "placeholders")

    def test_positional_reorder(self):
        self.ok(unit("%1$@ of %2$@"), unit("%2$@, %1$@"))
        self.ok(unit("%@ of %@"), unit("%2$@, %1$@"))
        self.ok(unit("%1$@ of %2$@"), unit("%@ de %@"))
        self.ok(unit("%1$@ for %2$lld"), unit("%2$lld para %1$@"))
        self.bad(unit("%1$@ for %2$lld"), unit("%lld para %@"), "placeholders")
        self.bad(unit("%1$@ of %2$@"), unit("%1$@ de %1$@"), "placeholders")
        self.bad(unit("%1$@ of %2$@"), unit("%1$@ de %@"), "mixes")

    def test_percent_signs(self):
        self.ok(unit("%lld%% done"), unit("%lld %% listo"))
        self.bad(unit("%lld%% done"), unit("%lld % listo"), "percent")
        self.bad(unit("%lld%% done"), unit("%lld% de"), "percent")
        self.bad(unit("Half done"), unit("50%% listo"), "percent")

    def test_percent_signs_are_counted(self):
        self.bad(unit("%lld%% done"), unit("%lld listo"), "percent")
        self.bad(unit("%lld%% done"), unit("%lld%%%% listo"), "percent")
        self.bad(unit("%lld%% done"), unit("%lld%%% de"), "percent")
        self.bad(unit("%lld%% done"), unit("%lld%% ％ listo"), "percent")
        self.ok(unit("%lld%% done"), unit("%lld％完了"), "ja")
        self.ok(unit("Half is 50%"), unit("La mitad es 50 %"))
        self.bad(unit("Half is 50%"), unit("La mitad es 50 %%"), "percent")
        self.bad(unit("Half is 50%"), unit("La mitad"), "percent")
        # printf reads the sign when the text is formatted at all.
        self.bad(unit("%@ is 50% done"), unit("%@: 50 % de"), "percent")
        self.ok(unit("%@ is 50% done"), unit("%@: 50％"))
        self.bad(plural(one="%lld%%", other="%lld%%"), plural(one="%lld", many="%lld%%", other="%lld%%"), "one: percent")

    def test_unnumbered_placeholders_beside_substitutions_keep_their_order(self):
        en = subs("%@: %#@a@ of %@", a=sub(2, one="%arg x", other="%arg xs"))
        a = sub(2, one="%arg x", many="%arg x", other="%arg x")
        self.ok(en, subs("%@ — %#@a@ de %@", a=a))
        self.bad(en, subs("%#@a@ de %@: %@", a=a), "order")
        self.bad(en, subs("%1$@ — %#@a@ de %2$@", a=a), "order")

    def test_markup(self):
        self.bad(unit("Turn on **Lock**"), unit("Activa Lock"), "emphasis")
        self.bad(unit("Run `brew`"), unit("Ejecuta brew"), "code")
        self.bad(unit("Run `brew`"), unit("Ejecuta `cerveza`"), "code")

    def test_plural(self):
        en = plural(one="%lld item", other="%lld items")
        good = plural(one="%lld ítem", many="%lld de ítems", other="%lld ítems")
        self.ok(en, good)
        self.ok(en, plural(other="%lld 項目"), "ja")
        self.bad(en, plural(one="%lld ítem", other="%lld ítems"), "many")
        self.bad(en, plural(one="%lld ítem", many=" ", other="%lld ítems"), "empty")
        self.bad(en, plural(one="un ítem", many="%lld x", other="%lld x"), "one: placeholders")
        self.bad(en, plural(one="%lld x", many="muchos", other="%lld x"), "many: placeholders")
        self.bad(en, plural(one="%lld", other="%lld"), "unexpected", "ja")
        self.bad(en, unit("%lld ítems"), "shape")

    def test_plural_with_positional_arguments(self):
        en = plural(one="%1$lld item to %2$@", other="%1$lld items to %2$@")
        self.ok(en, plural(one="%2$@: %1$lld", many="%2$@: %1$lld", other="%2$@: %1$lld"))

    def test_substitutions(self):
        en = subs(
            "%1$@: %#@done@ of %#@total@ %#@state@",
            done=sub(2, one="%arg", other="%arg"),
            total=sub(3, one="%arg backup", other="%arg backups"),
            state=sub(2, one="is ready", other="are ready"),
        )

        def es(sentence="%#@done@ de %#@total@ %#@state@ (%1$@)", **change):
            parts = {
                "done": sub(2, one="%arg", many="%arg", other="%arg"),
                "total": sub(3, one="%arg copia", many="%arg de copias", other="%arg copias"),
                "state": sub(2, one="lista", many="listas", other="listas"),
            }
            parts.update(change)
            return subs(sentence, **{k: v for k, v in parts.items() if v is not None})

        self.ok(en, es())
        self.bad(en, es(state=None), "substitutions differ")
        self.bad(en, es(extra=sub(2, one="a", many="a", other="a")), "substitutions differ")
        self.bad(en, es(total=sub(2, one="%arg", many="%arg", other="%arg")), "argNum")
        self.bad(en, es(total={**sub(3, one="%arg", many="%arg", other="%arg"), "formatSpecifier": "d"}), "formatSpecifier")
        self.bad(en, es(total=sub(3, one="%arg", other="%arg")), "total: plural forms missing")
        self.bad(en, es(total=sub(3, one="una copia", many="%arg", other="%arg")), "total: one: placeholders")
        self.bad(en, es(state=sub(2, one="%arg lista", many="listas", other="listas")), "state: one: placeholders")
        self.bad(en, es("%#@done@ de %#@total@ (%1$@)"), "placeholders")
        self.bad(en, es("%#@done@ %#@done@ de %#@total@ %#@state@ (%1$@)"), "placeholders")
        self.bad(en, es("%#@done@ de %#@total@ %#@state@"), "placeholders")
        self.bad(en, es("%#@done@ de %#@total@ %#@state@ (%@)"), "positions")
        self.bad(en, unit("%1$@"), "shape")

    def test_japanese_substitutions_need_only_other(self):
        en = subs("%#@a@, %#@b@", a=sub(1, one="%arg x", other="%arg xs"), b=sub(2, one="%arg y", other="%arg ys"))
        self.ok(en, subs("%#@b@、%#@a@", a=sub(1, other="%arg個"), b=sub(2, other="%arg個")), "ja")

    def test_string_set(self):
        en = phrases("Run ${backup} in ${applicationName}", "Run a ${applicationName} backup")
        self.ok(en, phrases("Ejecuta ${backup} en ${applicationName}"))
        self.bad(en, phrases(), "empty")
        self.bad(en, phrases("${backup} ${applicationName}", ""), "empty")
        self.bad(en, phrases("${backup} en ${applicationName}", "Haz una copia"), "${applicationName}")
        self.bad(en, phrases("Haz una copia con ${applicationName}"), "${backup}")
        self.bad(en, phrases("${copia} ${backup} en ${applicationName}"), "${copia}")
        self.bad(en, unit("${backup} ${applicationName}"), "shape")

    def test_every_real_english_value_validates_against_itself(self):
        for rel in project.CATALOGS:
            for key, entry in catalog.load(REPO / rel)["strings"].items():
                en = catalog.english(key, entry)
                if catalog.kind(en) in ("plain", "phrases") and catalog.translatable(key, entry):
                    with self.subTest(key):
                        self.assertIsNone(catalog.validate(en, en, "es"))


class WarningTests(unittest.TestCase):
    GLOSSARY = "| English | Translation | Note |\n|---|---|---|\n| Trash | Papelera | Finder |\n| cloud | nube | |\n"

    def warnings(self, source, translation):
        return catalog.warnings(source, translation, project.glossary_terms(self.GLOSSARY))

    def test_identical(self):
        self.assertIn("identical", " ".join(self.warnings(unit("Save it"), unit("Save it"))))
        self.assertEqual(self.warnings(unit("%1$@, %2$@"), unit("%1$@, %2$@")), [])

    def test_length(self):
        self.assertEqual(self.warnings(unit("1234567890"), unit("x" * 15)), [])
        self.assertIn("1.5", " ".join(self.warnings(unit("1234567890"), unit("x" * 16))))

    def test_glossary(self):
        self.assertEqual(self.warnings(unit("Move to the Trash"), unit("Mover a la papelera")), [])
        self.assertIn("Papelera", " ".join(self.warnings(unit("Move to the Trash"), unit("Mover a la basura"))))
        self.assertIn("nube", " ".join(self.warnings(unit("Across your clouds"), unit("En todas tus cosas"))))
        self.assertEqual(self.warnings(unit("Use rclone's cloudy tone"), unit("Usa el tono gris")), [])


class MalformedTests(unittest.TestCase):
    def test_a_malformed_translation_is_rejected_not_an_error(self):
        unit = {"stringUnit": {"value": "x"}}
        forms = {"variations": {"plural": {"one": unit, "other": unit}}}
        phrases = {"stringSet": {"values": ["Run ${applicationName}"]}}
        subs = {"stringUnit": {"value": "%#@a@"}, "substitutions": {"a": {"argNum": 1, "formatSpecifier": "lld", **forms}}}
        for source in (unit, forms, phrases, subs):
            for bad in (None, 5, "x", [], {}, {"stringSet": {"values": 5}}, {"stringSet": {"values": "${applicationName}"}},
                        {"stringSet": {"values": {"${applicationName}": 1}}}, {"stringSet": {"values": [5]}},
                        {"stringUnit": 5}, {"stringUnit": {"value": 5}}, {"stringUnit": {"value": ["x"]}},
                        {"variations": 5}, {"variations": {"plural": 5}}, {"variations": {"plural": {"one": 5, "other": unit}}},
                        {"stringUnit": {"value": "%#@a@"}, "substitutions": 5},
                        {"stringUnit": {"value": "%#@a@"}, "substitutions": {"a": 5}},
                        {"stringUnit": {"value": "%#@a@"}, "substitutions": {"a": {"variations": 5}}}):
                with self.subTest(source=source, bad=bad):
                    self.assertIsNotNone(catalog.validate(source, bad, "ja"))


if __name__ == "__main__":
    unittest.main()
