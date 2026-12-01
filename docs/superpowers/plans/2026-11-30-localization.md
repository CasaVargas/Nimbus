# Localization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Nimbus ships in Spanish, drafted by a script and correctable by people, with the groundwork for four more languages.

**Architecture:** String Catalogs stay the only store. A shell script syncs them from a command-line build and CI checks them. Text that bypasses them is found by a lint and moved to `String(localized:)`. A Python package drafts translations with Claude and records which values are drafts.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, String Catalogs, `xcrun xcstringstool`, Python 3 standard library (`anthropic` only for a real translation run), GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-11-30-localization-design.md`

## Global Constraints

- English is the source and the fallback. The English a user sees does not change, except the link Task 13 adds.
- Missing translations never fail CI. An out-of-sync catalog does.
- The script never writes German (`de`).
- A value a person wrote is never overwritten.
- Never translated: Nimbus, rclone, provider names, rclone's own messages and option help, names Nimbus writes to storage.
- RcloneKit stays unlocalized. App Intents keep `LocalizedStringResource`.
- PR bodies say `Refs #210`, never `Closes #210`: that issue is German.
- No new Swift packages. No `.system(size:)`.
- After `xcodegen generate`: `git checkout -- Nimbus/FileProviderExtension/Info.plist`.
- The interactive shell aliases `diff`; scripts and checks use `cmp` or `command diff`.
- Every task ends with a Conventional Commit on a feature branch. Each PR group below is one PR; merging waits for Jon.
- App tests: `xcodebuild -project Nimbus/Nimbus.xcodeproj -scheme Nimbus -destination 'platform=macOS' test -skip-testing:NimbusTests/RcloneConfigMachineTests CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO` (called **APPTEST** below; add `-only-testing:NimbusTests/<Suite>` for one suite).
- Script tests: `python3 -m unittest discover -s scripts/tests` (called **PYTEST** below).

## Review Focus

1. An incremental build still holding `.stringsdata` for a deleted Swift file: sync ignores it. (Task 1)
2. A localized system error whose text happens to contain a signal word, such as Spanish "autorización": classified by its code, never by its text. (Task 2)
3. A filename or rclone message containing `%` or `@` inside a localized sentence: shown verbatim. (Task 3)
4. A draft corrected on GitHub as JSON, left in state `needs_review`: the script treats it as a person's. (Task 10)
5. A count of 0 and of 1 in every plural: grammatical in English and in the drafted language. (Tasks 6, 12)

## PR groups

| PR | Tasks | Spec phase |
|---|---|---|
| A | 1 | 1 |
| B | 2, 3 | 2 |
| C to H | 4 to 9, one PR each (4 goes first) | 3 |
| I | 10, 11 | 4 |
| J | 12, 13 | 5, 6 |

Tell sklahr in #210 before PR B. Jon does this, or says to.

---

### Task 1: Catalog sync and check

**Files:**
- Create: `scripts/sync-catalogs.sh`, `scripts/tests/test_sync_catalogs.py`
- Modify: `.github/workflows/ci.yml`, `CONTRIBUTING.md`, `Nimbus/Nimbus/Views/Debug/StratosphereGallery.swift`, `Nimbus/Nimbus/Perf/BenchScene.swift`, `Nimbus/Nimbus/Resources/Localizable.xcstrings`

**Interfaces:**
- Produces: `scripts/sync-catalogs.sh [--check] <DerivedData>`; exit 0 in sync or written, 1 out of sync (`--check`), 2 no `.stringsdata` for a target. `.stringsdata` are read from `<DerivedData>/Build/Intermediates.noindex/Nimbus.build/Debug/<Target>.build/Objects-normal/<arch>/`, first arch found.
- Env override for tests: `NIMBUS_CATALOG_ROOT` (default: the repo's `Nimbus/`).

- [ ] **Step 1: Write the failing tests** (temp catalog root and DerivedData, hand-written `.stringsdata` JSON `{"source": <path>, "version": 1, "tables": {"Localizable": [{"key": …, "comment": "", "location": {…}}]}}` copied in shape from a real one)
  - `test_adds_missing_key`: catalog without `"New text"` gains it, exit 0.
  - `test_second_run_changes_nothing`: bytes equal after a second run.
  - `test_check_reports_and_does_not_write`: `--check` exits 1, stdout contains `New text`, bytes unchanged.
  - `test_missing_stringsdata_exits_2`: a target with no files exits 2, catalogs unchanged.
  - `test_ignores_stringsdata_of_deleted_source`: a file whose `source` doesn't exist adds nothing.
  - `test_keeps_translation_and_marks_stale`: a key with an `es` value missing from source keeps it and has `extractionState == "stale"`.
- [ ] **Step 2:** Run `python3 -m unittest scripts/tests/test_sync_catalogs.py`. Expected: FAIL, script not found.
- [ ] **Step 3: Implement `scripts/sync-catalogs.sh`.** Pass catalogs: `Nimbus` → `Nimbus/Resources/Localizable.xcstrings` and `Nimbus/Resources/AppShortcuts.xcstrings` in one `xcstringstool sync` call; `FileProviderExtension/Localizable.xcstrings`; `ShareExtension/Localizable.xcstrings`. Work on copies that keep the file name (the tool takes the table name from it), and copy back only after every target succeeded. The out-of-sync message ends with the line `Run: scripts/sync-catalogs.sh <DerivedData> after a build, and commit the catalogs.`
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Make the 25 debug-only strings verbatim: `Text(verbatim:)` in the two debug files, and `String` values for `Window`/`Button` titles there (`Button { } label: { Text(verbatim: …) }`, `Window(Text(verbatim: …), id:)`, `.navigationTitle(Text(verbatim: …))`).
- [ ] **Step 6:** Build Debug with `-derivedDataPath DerivedData`, run `scripts/sync-catalogs.sh DerivedData`, then `--check`. Expected: exit 0; the catalog gained the 9 keys added since #217 (such as `The drive is read-only.`) and lost the 25 debug keys.
- [ ] **Step 7:** In `ci.yml`, after "Build (Debug, unsigned)": a step `Check String Catalogs` running `scripts/sync-catalogs.sh --check DerivedData`, and a step `Script tests` running PYTEST.
- [ ] **Step 8:** CONTRIBUTING: after "Run the tests", a section "String Catalogs" with the command, and how to resolve a catalog conflict (either side's source keys, both sides' translations, sync again).
- [ ] **Step 9:** APPTEST passes. Commit `build(l10n): sync String Catalogs from a build and check them in CI`.

### Task 2: Classify errors by type and rclone text

**Files:**
- Create: `Nimbus/Nimbus/State/ErrorSignals.swift`
- Modify: `Nimbus/Nimbus/State/NimbusError.swift`, `Services/RemoteStatusService.swift`, `Services/VersionsPruner.swift`, `ViewModels/SendViewModel.swift`, `ViewModels/EncryptedFolderSetup.swift`, `Services/MountManager.swift` (all under `Nimbus/Nimbus/`)
- Test: `Nimbus/NimbusTests/ErrorSignalsTests.swift`, `NimbusErrorTests.swift`, `RemoteStatusServiceTests.swift`, `VersionsPrunerTests.swift`

**Interfaces:**
- Produces:
  - `enum ErrorSignals { static func rcloneText(_ error: Error) -> String?; static func isDirectoryNotFound(_ error: Error) -> Bool; static func httpStatus(_ error: Error) -> Int?; static func isNetwork(_ error: Error) -> Bool; static func isSignIn(_ error: Error) -> Bool }`
  - `rcloneText` is the payload of `RcloneError.requestFailed` and of `MountError.mountFailed`; nil for everything else.
  - `NimbusError.classify(_:)` keeps its signature.

- [ ] **Step 1: Write the failing tests.**

```swift
private struct SpanishError: LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

@Test func displayTextNeverDecides() {
    for text in ["Falta la autorización. Token caducado, 401", "connection, network, offline"] {
        #expect(NimbusError.classify(SpanishError(text: text)).kind == .other)
        if case .error = RemoteStatusService.classify(SpanishError(text: text)) {} else { Issue.record(Comment(rawValue: text)) }
    }
}

@Test(arguments: ["401 Unauthorized", "auth required", "Token expired", "Please sign in", "OAuth refresh failed"])
func rcloneTextDecidesSignIn(payload: String) {
    #expect(NimbusError.classify(RcloneError.requestFailed(status: 500, message: payload)).kind == .authFailed)
}

@Test(arguments: ["Network connection lost", "Cannot reach server", "connection refused", "You appear to be offline"])
func rcloneTextDecidesNetwork(payload: String) {
    #expect(NimbusError.classify(RcloneError.requestFailed(status: 500, message: payload)).kind == .network)
}

@Test(arguments: [401, 403])
func statusDecidesSignIn(status: Int) {
    #expect(NimbusError.classify(RcloneError.requestFailed(status: status, message: "x")).kind == .authFailed)
}

/// A localized description, as macOS gives once the app has a second language.
@Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .secureConnectionFailed])
func urlErrorCodeDecidesNetwork(code: URLError.Code) {
    let error = URLError(code, userInfo: [NSLocalizedDescriptionKey: "Parece que no hay acceso a internet."])
    #expect(NimbusError.classify(error).kind == .network)
}

@Test func connectionRefusedIsNetwork() {
    #expect(NimbusError.classify(POSIXError(.ECONNREFUSED)).kind == .network)
}

@Test func directoryNotFoundReadsRcloneTextOnly() {
    #expect(ErrorSignals.isDirectoryNotFound(RcloneError.requestFailed(status: 404, message: "Directory not found")))
    #expect(!ErrorSignals.isDirectoryNotFound(SpanishError(text: "directory not found")))
}
```

  In `RemoteStatusServiceTests`: `POSIXError(.ECONNREFUSED)`, `.EHOSTUNREACH`, `.ENETUNREACH` and `.EHOSTDOWN` give `.unreachable`; every existing `RcloneError` and `URLError` case is unchanged. Rewrite the existing `NimbusErrorTests` keyword cases to the payload form above and delete `SimpleError`.
- [ ] **Step 2:** APPTEST for the four suites. Expected: FAIL, `ErrorSignals` not found.
- [ ] **Step 3: Implement**, with today's English answers kept exactly. `isSignIn`: HTTP 401/403, `URLError` `.userAuthenticationRequired`, or `NimbusError`'s sign-in words in `rcloneText`. `isNetwork`: the three URL codes above, POSIX `ECONNREFUSED` and `ENETUNREACH`, or `NimbusError`'s network words in `rcloneText`. (Other host-level codes are `.other` in `NimbusError` today, because their English text has none of its words, and stay so.) `RemoteStatusService` keeps its own URL codes and word lists, applied to `rcloneText`, plus POSIX `ECONNREFUSED`, `EHOSTUNREACH`, `ENETUNREACH` and `EHOSTDOWN`. Sign-in is checked before network, as today. POSIX codes are matched on `NSError` domain and code, so bridged errors count. The three "directory not found" call sites use the helper; `VersionsPruner` checks the error before classifying it.
- [ ] **Step 3b:** For each of Nimbus's own error types (`BrowserActionError`, `MountError`, `ConfigEncryptionError`, `ExternalStorage.Unavailable`, `StuckWalkError`, `CacheStoreError`), compare the kind its English text got before with the new one. Where they differ, give that case its old kind by type and add a test.
- [ ] **Step 4:** Run the suites. Expected: PASS. `grep -rn 'localizedDescription.*\(contains\|lowercased\)' Nimbus/Nimbus Nimbus/Shared Nimbus/FileProviderExtension` prints nothing.
- [ ] **Step 5:** Commit `fix(errors): classify by type and rclone text, not display text`.

### Task 3: One helper words errors

**Files:**
- Create: `Nimbus/Nimbus/State/UserFacingError.swift`, `Nimbus/NimbusTests/UserFacingErrorTests.swift`
- Modify: `RcloneKit/Sources/RcloneKit/Models.swift`, `TrackedJob.swift`, `RemoteSearch.swift`; `NimbusError.swift` and every line in `Nimbus/Nimbus` that shows `error.localizedDescription` (loggers keep it; so do `FileInspector.swift:174`, a type name, and the share extension, which doesn't compile the helper)

**Interfaces:**
- Produces: `enum UserFacingError { static func text(_ error: Error) -> String; static func firstLine(_ error: Error) -> String }`; `RcloneError.jobFailedMessage` and `.searchFailedMessage` (`public static let`, "Job failed", "Search failed").

- [ ] **Step 1: Write the failing tests.** For each `RcloneError` case, for `RcloneJobLostError(jobID: 7)` and for `requestFailed` with each constant: `UserFacingError.text(e) == e.localizedDescription` (the tests run in English, so this pins unchanged wording). Also `text(.requestFailed(status: 500, message: "100% of %@ failed"))` equals `"Request failed (500): 100% of %@ failed"`; `firstLine` of a two-line message is its first line; any other `LocalizedError` passes through.
- [ ] **Step 2:** Run. Expected: FAIL, `UserFacingError` not found.
- [ ] **Step 3: Implement**, with `String(localized:)` and a comment on each key. Replace the three private `firstLine(of:)` copies (`FileInspector`, `FileVersionsView`, `CopyShareLinkIntent`). `NimbusError.classify` takes its message from `text(_:)`. `BackupErrorText.friendly` still sees rclone's payload inside the message; its tests stay green.
- [ ] **Step 4:** APPTEST and `cd RcloneKit && swift test` pass. Sync the catalogs.
- [ ] **Step 5:** Commit `refactor(errors): word errors in one place`.

### Task 4: The bypass lint

**Files:**
- Create: `scripts/lint-unlocalized.py`, `scripts/lint-unlocalized-allow.txt`, `scripts/lint-unlocalized-baseline.txt`, `scripts/tests/test_lint_unlocalized.py`
- Modify: `.github/workflows/ci.yml` (after the catalog check)

**Interfaces:**
- Produces: `python3 scripts/lint-unlocalized.py [--root DIR] [--write-baseline]`. Files hold `path:literal` lines; allowlist lines end with `  # reason`. Exit 1 on a finding in neither file, or an entry in either that matches nothing.

- [ ] **Step 1: Write the failing tests**, each on a temp root: a multi-word `String` literal is reported as `path:line`; a literal that is a catalog key is not, including one with interpolation (`"Open \(name)"` matches key `Open %@`); comments, `logger.`/`Logger`, `print`, `#Preview` bodies, `Views/Debug` and `Perf` are skipped; an allowlisted literal passes; an allowlist line without a reason fails; a stale line in either file fails; a multi-line `"""` literal is reported once.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3: Implement.** A finding is a literal of two or more words starting with a capital letter and not in any catalog. Scanned: `Nimbus/Nimbus`, `Nimbus/Shared`, `Nimbus/FileProviderExtension`, `Nimbus/ShareExtension`.
- [ ] **Step 4:** Write the baseline from the current tree. Allowlist with reasons: `" (conflicted copy …)"`, `"… Encrypted"` if found, `Application Support`, log-only and developer-only text. Expected: exit 0. Put the baseline's line count in the PR; it is the real size of Tasks 5 to 9.
- [ ] **Step 5:** PYTEST passes; CI step added. Commit `build(l10n): lint for text that bypasses the catalogs`.

### Tasks 5 to 9: Move text into the catalogs

Each of these five tasks has the same steps, on its own files.

- [ ] **Step 1:** For the sentence-building, plural and enum-label cases the task lists, write or extend tests asserting the exact English, with counts 0, 1 and 2 where there is a count.
- [ ] **Step 2:** Run them: they pass on today's English, except counts of 0 and labels that don't exist yet.
- [ ] **Step 3:** Move every baseline entry in the task's files (and one-word labels found while there) to `String(localized:)`. Whole sentences with placeholders; no word inserted into another sentence. A printed count becomes a catalog plural with English `one` and `other`; every form prints the number. A comment on any key whose meaning isn't plain.
- [ ] **Step 4:** Build, sync, edit the plural forms in the catalog, and sync again: `--check` exits 0. Remove the task's baseline lines; the lint exits 0.
- [ ] **Step 5:** APPTEST passes with no fixture re-recorded. List in the PR every existing key that changed (for sklahr).
- [ ] **Step 6:** Run the Debug app with `-NSDoubleLocalizedStrings YES`, go through the task's screens, and fix each undoubled string and cut-off label. Attach screenshots.
- [ ] **Step 7:** Commit `feat(l10n): <area> text through the catalogs`.

| Task | Area and files (under `Nimbus/Nimbus/`) | Cases with their own rule |
|---|---|---|
| 5 | Home and menu bar: `Views/Home`, `Views/Companion`, `Views/Sidebar.swift`, `Views/ContentView.swift`, `Views/Onboarding`, `Components`, `State/CloudSummary.swift`, `State/SharedGoogleClientID.swift`, `Utilities` | `busySentence(verb:)` becomes one function per verb, each with two whole strings (with and without time left). `busySummary`, `etaText`, "1 day", "1 hour", "1 cloud" |
| 6 | Browser and Finder: `Views/Browser`, `Views/Volume`, `Views/Search`, `Views/CopySync`, `Views/Send`, `Interaction`, `Intents`, `Services/ShareLink*`, `Services/FileProvider*`, `Services/ExternalStorage.swift`, `State/SendRequest.swift`, `ViewModels/BrowserViewModel.swift`, `Shared`, both extensions | `SortField.title: String`, raw values unchanged. `ShortcutError.message` localized, resource still `"\(message)"`. `KeepDownloadedIntents.message(keep:count:)` becomes two plural keys. `ConfirmCopySheet`'s `item\(… "s")` |
| 7 | Add Cloud: `Views/Remotes`, `ViewModels/ConfigFieldLabel.swift`, `ConfigQuestionCopy.swift`, `RemoteSetupFlow.swift`, `ReconnectFlow.swift`, `EncryptedFolderSetup.swift`, `Components/SetupSteps.swift` if 5 left it | Written labels localized, mechanical ones and rclone help English. Key and secret names get comments |
| 8 | Backups and transfers: `Views/Backups`, `Views/Transfers`, `Views/Compare`, `Views/Mounts`, `State/Transfer*`, `State/Backup*`, `Services/Backup*`, `Services/MountManager.swift`, `Services/TransferNotificationService.swift` | A string per `TransferOperation` and outcome in notifications; raw values unchanged. `MountError`'s own text localized, `mountFailed`'s payload verbatim |
| 9 | Settings and the rest: `Views/Settings`, `Services`, anything left in the baseline | `StorageSettingsView`'s `inflect` strings become plural keys; the two-count help becomes two strings. App names in About stay |

Task 9 also deletes `scripts/lint-unlocalized-baseline.txt` and its code path, and repeats Step 6 over every screen in the spec's list.

### Task 10: The translation package

**Files:**
- Create: `scripts/localize/{__init__,project,catalog,drafts,engine,localize,coverage}.py`, `scripts/localize/README.md`, `scripts/tests/test_localize_{catalog,drafts,localize,coverage}.py`
- Port from: `/Volumes/DATA/CasaVargas/OneScribe/scripts/localize`

**Interfaces:**
- Produces:
  - `project.CATALOGS` (the six `.xcstrings` paths), `project.LOCALES = ["es", "fr", "ja", "zh-Hans", "pt-BR"]`, `project.PLURAL_CATEGORIES` (es/fr/pt-BR: one, many, other; ja/zh-Hans: other).
  - `catalog.content(entry, locale) -> dict | None`: the values only, no states, for `stringUnit`, `variations.plural`, `substitutions` and `stringSet`.
  - `catalog.validate(source: dict, translation: dict, locale) -> str | None` (a reason, or None).
  - `drafts.Drafts.load(path)`, `.is_draft(cat, key, locale, content) -> bool`, `.source_changed(cat, key, locale, en_content) -> bool`, `.record(cat, key, locale, en_content, content)`, `.hold(cat, key, locale, en_content)`, `.is_held(...) -> bool`, `.save()`. Stored at `scripts/localize/drafts.json` as `{catalog: {key: {locale: {"en": h, "value": h} | {"en": h, "held": true}}}}`, `h` the first 16 hex digits of SHA-256 of the sorted-key JSON.
  - `engine.Engine` protocol: `translate(locale, items) -> dict[str, dict]`, `back_translate(locale, items) -> dict[str, dict]`, `judge(items) -> dict[str, bool]`. `ClaudeEngine(model="claude-sonnet-5-5")`.
  - `localize.run(repo, locales, engine, dry_run=False) -> Report` with `translated`, `rejected`, `source_changed`, `warnings`; CLI `python3 -m localize.localize --locale es [--dry-run]`.
  - CLI `python3 -m localize.coverage [--require LOCALE]`.

- [ ] **Step 1: Write the failing tests** (`unittest`, fake engine, no network):
  - each committed catalog round-trips byte for byte through `catalog.load` and `save`
  - a missing entry is drafted as `needs_review` and recorded; `shouldTranslate: false` and `stale` are skipped
  - `localize.run(..., ["de"])` and `--locale de` raise `ValueError("German is maintained by hand (#210)")`
  - a person's value survives in three forms: state `translated`; state `needs_review` with changed text; a value with no drafts record
  - English changed under an untouched draft: drafted again. Under a person's value: unchanged and in `report.source_changed`
  - rejected and not written: dropped, added or retyped placeholder; missing `many` for es; empty; a Shortcut phrase without `${applicationName}`
  - a positional reorder (`%2$@ … %1$@`) is accepted
  - `stringSet` writes all phrases; a person's `stringSet` is untouched; `substitutions` round-trips with both counts' categories
  - warned and written: identical to English, over 1.5 times its length, and a glossary term whose required translation is absent
  - a batch the engine drops stays missing; earlier batches are saved
  - `coverage --require es` exits 1 on a missing key, 0 when the only missing ones are held
- [ ] **Step 2:** PYTEST. Expected: FAIL, no module `localize`.
- [ ] **Step 3: Implement.** Catalogs are always written on the calling thread. `anthropic` is imported only inside `ClaudeEngine`. The prompt includes "a macOS cloud storage manager", the key's comment, the language's register from the spec, and the glossary file's text. Glossary format: a Markdown table `| English | Translation | Note |`.
- [ ] **Step 4:** PYTEST passes. `cd scripts && python3 -m localize.localize --locale es --dry-run` prints the count and leaves `git status` clean.
- [ ] **Step 5:** Commit `feat(l10n): translation script`.

### Task 11: High-risk strings

**Files:**
- Create: `scripts/localize/risk.py`, `scripts/localize/verify.py`, `scripts/localize/high_risk.json`, `scripts/localize/risk_reviewed.json`, `scripts/tests/test_localize_risk.py`
- Modify: `scripts/localize/localize.py`

**Interfaces:**
- Consumes: `Engine.back_translate`, `Engine.judge`, `Drafts.hold`.
- Produces: `risk.unclassified(repo) -> list[str]`, `risk.is_high(key) -> bool`, `risk.check(engine, locale, items) -> dict[str, RiskResult(ok, back_translation)]`; `python3 -m localize.verify --locale es` (no writes, exit 1 on a failure). `localize.run` writes `docs/localization/high-risk-<locale>.md`: English, translation, back-translation, held.

- [ ] **Step 1: Write the failing tests.** An unclassified key containing each word (delete, remove, erase, overwrite, replace, trash, free up, sync, password, encrypt) stops the run and is named; whole words and their endings match ("Deleting", "synced"), "asynchronous" doesn't; a listed key not in any catalog stops the run; a judge failure leaves the key missing and held; `back_translate` items contain no English source; a held key is tried again only when its English changes; `verify` changes no file.
- [ ] **Step 2:** PYTEST. Expected: FAIL.
- [ ] **Step 3: Implement**, then classify every matching key in the current catalogs into the two lists. Anything that deletes, overwrites, frees, syncs with removal, or concerns an encryption password is high.
- [ ] **Step 4:** PYTEST passes. Commit `feat(l10n): check high-risk strings by back-translation`.

### Task 12: Spanish

**Files:**
- Create: `docs/localization/glossary-es.md`, `docs/localization/high-risk-es.md` (generated)
- Modify: all catalogs, `scripts/localize/drafts.json`, `Nimbus/project.yml` if a region setting is needed, `Nimbus/NimbusTests/LocalizationTests.swift`, `CLAUDE.md` (Releasing)

- [ ] **Step 1: Write the failing tests** in `LocalizationTests`, reading `es.lproj` with `Bundle(path:)` and passing that bundle and `Locale(identifier: "es")`: the app, File Provider and share extension each have an `es` `Localizable` table; the File Provider's has "Keep Downloaded" with a value other than the English; `CFBundleDisplayName` in `es` is "Nimbus" (or absent, so it falls back); a plural key from Task 5 (the "items" count) gives different text for 1 and 2, contains the number for 0, 1 and 2, and equals no English form.
- [ ] **Step 2:** APPTEST `LocalizationTests`. Expected: FAIL, no `es.lproj`.
- [ ] **Step 3:** Write the glossary from macOS's Spanish terms (Finder and System Settings in Spanish), at least: Keep Downloaded, Remove Download, Eject, Trash, Sign In, folder, file, cloud, mount, backup, transfer, sync. Spell each out; the script only warns.
- [ ] **Step 4:** **Ask Jon before this step:** it sends the catalog text to the Anthropic API on his key. Run `cd scripts && python3 -m localize.localize --locale es`. Read every rejection, warning and held string; rerun until only held strings are missing: `python3 -m localize.coverage --require es` exits 0.
- [ ] **Step 5:** `xcodegen generate`, restore the extension's Info.plist: `git status` shows no project change that isn't in `project.yml`. Build; all three bundles contain `es.lproj`. `sync-catalogs.sh --check` exits 0.
- [ ] **Step 6:** APPTEST passes.
- [ ] **Step 7:** Run the app with `-AppleLanguages '(es)'` through the spec's screen list; fix cut-off text and leftover English. On a Mac set to Spanish with a signed build, check Finder actions, badges, the Services item and Shortcuts. What could not be checked goes in the PR.
- [ ] **Step 8:** CLAUDE.md, Releasing step 1: run `localize` and `coverage --require` for each shipped language the script writes.
- [ ] **Step 9:** Commit `feat(l10n): Spanish (AI draft)`. The PR says it is an AI draft, asks for readers, and links `high-risk-es.md`.

### Task 13: Review by people

**Files:**
- Create: `.github/ISSUE_TEMPLATE/translation.yml`, `Nimbus/NimbusTests/TranslationLinkTests.swift`
- Modify: `CONTRIBUTING.md`, `Nimbus/Nimbus/Views/Settings/AboutSettingsView.swift`

**Interfaces:**
- Produces: `enum TranslationLink { static func url(preferredLocalizations: [String]) -> URL? }` in `AboutSettingsView.swift`.

- [ ] **Step 1: Write the failing tests.** `url(["en"])` and `url([])` are nil; `url(["es"])` and `url(["de", "en"])` equal `https://github.com/CasaVargas/Nimbus/issues/new?template=translation.yml`.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement, and add `Link("Help improve this translation", …)` to the row of links in `AboutSettingsSection`, shown when `TranslationLink.url(preferredLocalizations: Bundle.main.preferredLocalizations)` isn't nil. The string itself is drafted like the rest (run the script again).
- [ ] **Step 4:** Issue form: title "Report a translation", fields language, text as shown, better text, where it appears (all required but the last). CONTRIBUTING "Translations": edit in Xcode, or XLIFF with `xcodebuild -exportLocalizations` / `-importLocalizations`; one language per PR; a new language starts with an issue; a correction is never overwritten; a maintainer runs `localize.verify` when a high-risk string changes.
- [ ] **Step 5:** APPTEST passes. Render About in English (no link) and Spanish (link). Commit `feat(l10n): report a translation`.

## After this plan

French, Japanese, Simplified Chinese and Brazilian Portuguese repeat Task 12 with their own glossary, one PR each, once Spanish has shipped in a release.
