"""Tests for scripts/lint-unlocalized.py (finds user-visible text outside the String Catalogs)."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "lint-unlocalized.py"
VIEW = "Nimbus/Nimbus/Views/Home/HomeView.swift"


class LintUnlocalizedTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.write_catalog([])
        (self.root / "scripts").mkdir()

    # -- helpers ---------------------------------------------------------
    def write_catalog(self, keys, rel="Nimbus/Nimbus/Resources/Localizable.xcstrings"):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({
            "sourceLanguage": "en", "version": "1.0",
            "strings": {k: {} for k in keys},
        }))

    def write_swift(self, text, rel=VIEW):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def write_list(self, name, lines):
        (self.root / "scripts" / name).write_text("".join(l + "\n" for l in lines))

    def run_lint(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--root", str(self.root), *args],
            capture_output=True, text=True,
        )

    def assertClean(self, text, **kw):
        self.write_swift(text, **kw)
        r = self.run_lint()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    # -- findings --------------------------------------------------------
    def test_reports_multi_word_literal_with_line(self):
        self.write_swift('import SwiftUI\n\nlet a: String = "Hello big world"\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertIn(f"{VIEW}:3: Hello big world", r.stdout)

    def test_ignores_single_word_and_wordless_literals(self):
        self.assertClean('let a = "Hello"\nlet b = "\\(a):\\(b)"\nlet c = "\\(x) \\(y)"\nlet d = "12 34"\nlet e = "a b"\nlet f = "  \\(x)  "\n')

    def test_literals_not_starting_with_a_capital_are_findings(self):
        cases = [
            "\\(items.count) items selected", "1 item", "\\(n) items", "less than a minute",
            "about \\(hours) hours", " (conflicted copy \\(stamp))", "\\(words) Encrypted",
            "\\(listed) items checked", "3 files.",
        ]
        for lit in cases:
            with self.subTest(lit=lit):
                self.write_swift(f'let a = "{lit}"\n')
                r = self.run_lint()
                self.assertEqual(r.returncode, 1, lit)
                self.assertIn(f"{VIEW}:1: {lit}", r.stdout)

    def test_catalog_key_is_not_reported(self):
        self.write_catalog(["Hello big world"])
        self.assertClean('let a = "Hello big world"\n')

    def test_any_catalog_counts_but_not_build_dir(self):
        self.write_catalog(["Only in other"], rel="Nimbus/ShareExtension/Localizable.xcstrings")
        self.write_catalog(["Only in build"], rel="Nimbus/build/Foo/Localizable.xcstrings")
        self.write_swift('let a = "Only in other"\nlet b = "Only in build"\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertNotIn("Only in other", r.stdout)
        self.assertIn("Only in build", r.stdout)

    def test_interpolation_matches_any_specifier(self):
        self.write_catalog(["Open %@", "Copied %lld of %lld files", "Used %1$@ of %2$@"])
        self.assertClean(
            'let a = "Open \\(name)"\n'
            'let b = "Copied \\(done) of \\(total) files"\n'
            'let c = "Used \\(a) of \\(b)"\n')

    def test_interpolation_with_parens_strings_and_commas(self):
        self.write_catalog(["Open %@ now"])
        self.assertClean('let a = "Open \\(fmt(a, "b (c) d", g(1, 2))) now"\n')

    def test_app_shortcut_phrases_match_dollar_brace_keys(self):
        self.write_catalog(["Run ${backup} in ${applicationName}"])
        self.assertClean('let a = "Run \\(\\.$backup) in \\(.applicationName)"\n')

    def test_logger_call_after_a_comment_ending_in_a_period(self):
        self.assertClean('// Leave it unset so the next launch retries.\nlogger.warning("Schema import failed: \\(e)")\n')

    def test_interpolation_mismatch_reported(self):
        self.write_catalog(["Open %@ now"])
        self.write_swift('let a = "Open \\(x) later"\n')
        self.assertEqual(self.run_lint().returncode, 1)

    def test_nested_literal_in_interpolation_is_its_own_finding(self):
        self.write_swift('let a = "\\(flag ? "Yes please" : "no")"\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertIn(f"{VIEW}:1: Yes please", r.stdout)

    def test_escaped_quote_and_unicode_escapes(self):
        self.write_catalog(['Say "Hi" there', "Tab\there"])
        self.assertClean('let a = "Say \\"Hi\\" there"\nlet b = "Tab\\there"\n')

    def test_raw_string(self):
        self.write_swift('let a = #"Raw "quoted" text \\#(x) here \\n"#\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertIn('Raw "quoted" text \\#(x) here \\n', r.stdout)

    def test_multiline_literal_reported_once_at_opening_line(self):
        self.write_swift('let a = """\n    First line here\n      Second line\n    """\nlet z = "Another one here"\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        out = r.stdout.splitlines()
        self.assertEqual([l for l in out if "First line here" in l],
                         [f"{VIEW}:1: First line here\\n  Second line"])
        self.assertIn(f"{VIEW}:5: Another one here", r.stdout)

    def test_multiline_catalog_key(self):
        self.write_catalog(["First line here\nSecond line"])
        self.assertClean('let a = """\n    First line here\n    Second line\n    """\n')

    # -- skips -----------------------------------------------------------
    def test_comments_are_skipped(self):
        self.assertClean(
            '// let a = "Hello big world"\n'
            '/// "Doc comment text"\n'
            '/* block "Block comment text"\n /* nested "Nested comment text" */ "After nested" */\n'
            'let u = 1\n')

    def test_logging_and_print_are_skipped(self):
        self.assertClean(
            'logger.error("Something went wrong \\(e)")\n'
            'Self.logger.info("Started up fine")\n'
            'let l = Logger(subsystem: "app.casavargas.nimbus", category: "Some Category")\n'
            'print("Debug output here")\n'
            'os_log("Another debug line")\n')

    def test_multiline_logger_call_is_skipped(self):
        self.assertClean('logger.error(\n    "Multi line log \\(x)",\n    foo(1)\n)\n')

    def test_logger_call_chained_on_a_new_line_is_skipped(self):
        self.assertClean('Logger(subsystem: "a.b", category: "c")\n    .error("Copy failed: \\(e)")\n')

    def test_matching_calls_are_skipped(self):
        self.assertClean('if message.contains("job not found") || s.hasPrefix("rclone v") || s.hasSuffix("is down") {}\n'
                         'let r = line.range(of: "NFS parameters: ")\n'
                         'x.localizedCaseInsensitiveContains("doesn\'t support about")\n')

    def test_translator_comments_are_skipped(self):
        self.assertClean('let a = String(localized: "Done", comment: "Button that closes the sheet")\n'
                         'let b = String(localized: "Done", comment:\n    "Spread over two lines")\n')

    def test_a_default_value_is_clean_only_as_a_value_of_the_catalog(self):
        self.write_catalog([])
        path = self.root / "Nimbus/Nimbus/Resources/Localizable.xcstrings"
        path.write_text(json.dumps({"strings": {"Edit title": {
            "extractionState": "extracted_with_value",
            "localizations": {"en": {"stringUnit": {"state": "new", "value": "Edit %1$@ in %2$@"}}},
        }}}))
        self.assertClean('let a = String(localized: "Edit title", defaultValue: "Edit \\(x) in \\(y)")\n')
        for text in ('let a = String(localized: "Edit title", defaultValue: "Change \\(x) in \\(y)")\n',
                     'let a = "Edit \\(x) in \\(y)"\n'):
            self.write_swift(text)
            self.assertEqual(self.run_lint().returncode, 1, text)

    def test_a_percent_sign_beside_an_interpolation_matches_its_escaped_key(self):
        self.write_catalog(["%lld%% done"])
        self.assertClean('let a = "\\(n)% done"\n')

    def test_a_literal_after_comment_label_only_is_skipped(self):
        self.write_swift('let a = String(localized: "Close the big sheet")\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)

    def test_date_format_patterns_are_skipped(self):
        self.assertClean('f.dateFormat = "yyyy-MM-dd HHmmss"\n')
        self.write_swift('let a = "days ago"\n')
        self.assertEqual(self.run_lint().returncode, 1)

    def test_json_fixtures_are_skipped(self):
        self.assertClean('let j = #"{"Name": "x", "Help": "Some help text"}"#\n')

    def test_preview_bodies_are_skipped(self):
        self.assertClean(
            '#Preview("Named preview") {\n    Text("Preview only text")\n    Foo { Text("Nested brace text") }\n}\n'
            '#Preview {\n    Text("Another preview text")\n}\n')

    def test_literal_after_preview_is_still_checked(self):
        self.write_swift('#Preview { Text("Inside preview") }\nlet a = "Outside preview here"\n')
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertIn("Outside preview here", r.stdout)
        self.assertNotIn("Inside preview", r.stdout)

    def test_debug_and_perf_paths_are_skipped(self):
        self.assertClean('let a = "Hello big world"\n', rel="Nimbus/Nimbus/Views/Debug/DebugView.swift")
        self.assertClean('let a = "Hello big world"\n', rel="Nimbus/Nimbus/Perf/Probe.swift")

    def test_only_listed_directories_are_scanned(self):
        self.assertClean('let a = "Hello big world"\n', rel="Nimbus/NimbusTests/FooTests.swift")
        self.assertClean('let a = "Hello big world"\n', rel="RcloneKit/Sources/Foo.swift")

    def test_all_four_target_directories_are_scanned(self):
        for d in ("Nimbus/Nimbus", "Nimbus/Shared", "Nimbus/FileProviderExtension", "Nimbus/ShareExtension"):
            with self.subTest(d=d):
                self.write_swift('let a = "Hello big world"\n', rel=f"{d}/X.swift")
                r = self.run_lint()
                self.assertIn(f"{d}/X.swift:1: Hello big world", r.stdout)
                (self.root / d / "X.swift").unlink()

    # -- allowlist -----------------------------------------
    def test_allowlisted_literal_passes(self):
        self.write_swift('let a = "Hello big world"\n')
        self.write_list("lint-unlocalized-allow.txt", [f"{VIEW}:Hello big world  # developer-only text"])
        r = self.run_lint()
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_allowlist_line_without_reason_fails(self):
        self.write_swift('let a = "Hello big world"\n')
        for line in (f"{VIEW}:Hello big world", f"{VIEW}:Hello big world  # "):
            with self.subTest(line=line):
                self.write_list("lint-unlocalized-allow.txt", [line])
                r = self.run_lint()
                self.assertEqual(r.returncode, 1)
                self.assertIn("reason", r.stdout)

    def test_app_shortcut_phrases_in_a_string_set_count_as_keys(self):
        path = self.root / "Nimbus/Nimbus/Resources/AppShortcuts.xcstrings"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {
            "Run ${backup} in ${applicationName}": {"localizations": {"en": {"stringSet": {
                "state": "new",
                "values": ["Run ${backup} in ${applicationName}", "Run a ${applicationName} backup"]}}}}}}))
        self.assertClean('let a = ["Run a \\(.applicationName) backup", "Run \\(\\.$backup) in \\(.applicationName)"]\n')

    def test_stale_allowlist_line_fails(self):
        self.write_swift('let a = "Hello big world"\n')
        self.write_list("lint-unlocalized-allow.txt", [
            f"{VIEW}:Hello big world  # developer-only text",
            f"{VIEW}:Gone for good  # a reason",
        ])
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertIn("Gone for good", r.stdout)

    def test_allowlist_entry_is_per_file(self):
        self.write_swift('let a = "Hello big world"\n', rel="Nimbus/Nimbus/Views/Home/A.swift")
        self.write_swift('let a = "Hello big world"\n', rel="Nimbus/Nimbus/Views/Home/B.swift")
        self.write_list("lint-unlocalized-allow.txt",
                        ["Nimbus/Nimbus/Views/Home/A.swift:Hello big world  # developer-only text"])
        r = self.run_lint()
        self.assertEqual(r.returncode, 1)
        self.assertIn("B.swift:1: Hello big world", r.stdout)
        self.assertNotIn("A.swift:1", r.stdout)

    def test_unrelated_edit_does_not_move_an_allowlist_entry(self):
        self.write_list("lint-unlocalized-allow.txt", [f"{VIEW}:Hello big world  # developer-only text"])
        self.write_swift('let a = "Hello big world"\n')
        self.assertEqual(self.run_lint().returncode, 0)
        self.write_swift('// new comment\n\n\nlet a = "Hello big world"\n')
        self.assertEqual(self.run_lint().returncode, 0)

    def test_there_is_no_baseline_any_more(self):
        self.write_swift('let a = "Hello big world"\n')
        self.write_list("lint-unlocalized-baseline.txt", [f"{VIEW}:Hello big world"])
        self.assertEqual(self.run_lint().returncode, 1)
        r = self.run_lint("--write-baseline")
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse((self.root / "scripts/lint-unlocalized-baseline.txt.new").exists())


if __name__ == "__main__":
    unittest.main()
