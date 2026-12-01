# Localization: AI-drafted translations, corrected by people

Date: 2026-11-30 · Status: approved · Issue: #210 (German, sklahr)

Nimbus ships in languages other than English. A script drafts each language
with Claude, the draft ships, and people who speak the language correct it by
pull request. Spanish is the pilot.

## Intent

People who don't read English can use Nimbus, and speakers of a language can
fix its wording without a maintainer who speaks it. Review happens after a
language ships ("even if it's AI generated and people then can review it
later on").

**Goals**

- Nothing Nimbus writes itself stays English in a shipped language.
- Adding a language or refreshing one for a release is one command.
- A correction by a person is never overwritten by the script.

**Non-goals**

- Translating text that comes from rclone or a provider: raw errors, option
  help, choice descriptions.
- Release notes, the site and the README (decided in #210).
- Right-to-left languages. They need a layout pass of their own.
- A language picker inside Nimbus. macOS has one per app in System Settings.
- A hosted translation service.

**Anti-goals**

- A half-English screen in a shipped language.
- A contributor blocked because a translation is missing.
- A translation that misleads someone into deleting or losing files.

## Where it stands (measured at d236930)

- #217 added a String Catalog for every target, the build settings and the
  English (US) test scheme. The app catalog has 681 keys and no translations.
- The catalogs drift, because `xcodebuild` extracts strings but never writes
  them to a catalog. A Debug build extracts 690 app keys, so 9 are missing,
  all added by the PRs that followed #217. The other three Swift-backed
  catalogs match the build.
- `xcrun xcstringstool sync` fixes that from the `.stringsdata` files of a
  command-line build. Tested on copies: it adds exactly those 9 keys, a second
  run changes nothing, translations are kept, a removed key with a translation
  is marked `stale`, and a removed key without one is deleted. Manual entries
  (the five Finder action and badge names) are kept.
- A regex scan finds 393 multi-word literals that are in no catalog. That
  includes debug screens and developer errors, so roughly 250 to 300 are text
  a user sees. The phase 3 lint gives the exact number.
- 22 matches for `== 1 ?`, many of them hardcoded English plurals.
- 25 extracted keys are used only under `Views/Debug` or `Perf`.

## Decisions

- **English is the source** and the fallback. Missing translations never fail
  CI (#210).
- **German belongs to sklahr** (#210). The script never writes German.
- **Languages:** Spanish (`es`, neutral) as the pilot. Then French,
  Japanese, Simplified Chinese (`zh-Hans`) and Brazilian Portuguese
  (`pt-BR`), one PR each, after the pilot has shipped in a release.
- **A file records which translations are AI drafts.**
  `scripts/localize/drafts.json` holds, per catalog, key and locale, a hash of
  the English value and a hash of the drafted value. A translation is a draft
  only while its value still matches that hash. Anything else is a person's
  work, however it was edited (Xcode or the JSON on GitHub), and the script
  never changes it. The catalog state follows Xcode's convention
  (`needs_review` for drafts) but decides nothing. Both states ship.
- **Product and provider names stay as they are:** Nimbus, rclone, Finder
  volume names, Google Drive and the rest.

## Approaches considered

- **A. Script in the repo, corrections by PR (chosen).** Plain files in and
  out, repeatable per release, and OneScribe already runs the same pipeline.
- **B. Xcode 27's agent translation tools.** Nothing to build, but they work
  one string at a time through Xcode, so a run can't be repeated or checked
  the same way on CI.
- **C. Weblate or Crowdin.** The best reviewer interface, but a service and a
  sync bot before there are reviewers. It can be added on top of A, since
  both read the same catalogs.

## Phase 1: keep the catalogs in sync

`scripts/sync-catalogs.sh <DerivedData>`:

- For each target (`Nimbus`, `FileProviderExtension`, `ShareExtension`) it
  passes that target's `Objects-normal/<arch>/*.stringsdata` to
  `xcrun xcstringstool sync` with that target's catalogs. `AppShortcuts` is
  the second table of the app target. `InfoPlist` and `ServicesMenu` are
  manual and are not synced; `LocalizationTests` already guards them.
- It ignores a `.stringsdata` whose source file no longer exists, so an
  incremental build gives the same answer as CI's clean one.
- It fails when a target has no `.stringsdata`. Syncing against nothing
  would delete every key without a translation.
- `--check` does the same on copies and exits 1 with the list of differing
  keys.

CI runs `--check` on the Debug build it already makes, after the build and
before the tests. The failure message is the command to run. `CONTRIBUTING.md`
says the same, and that a catalog merge conflict is resolved by taking either
side of the source keys, keeping both sides' translations, and syncing again.

The 25 debug-only strings become `Text(verbatim:)`, so nobody translates them.

## Phase 2: errors stop reading display text

Once the app has a second language, Foundation's `localizedDescription`
follows it, and code that looks for English words in it breaks. This phase
comes before any other language, as one PR.

- `NimbusError.classify`, `RemoteStatusService.classify`, `VersionsPruner`,
  `SendViewModel` and `EncryptedFolderSetup` do this today. Each gets its
  answer from error types and codes first (`URLError`, `POSIXError`, the HTTP
  status in `RcloneError`), then from rclone's own message, which is always
  English (`RcloneError.requestFailed`'s payload). The existing word lists
  apply to that payload only. `directory not found` becomes one shared helper.
- `NimbusError` keeps its `kind` and its message as two separate things:
  `classify` takes the kind from the error, the message from the helper below.
- **One helper turns an error into text**, `UserFacingError.text(_:)` in the
  app. It maps every `RcloneError` case and `RcloneJobLostError` to a
  localized sentence, keeps rclone's message as it is inside "Request failed
  (%lld): %@", and passes other errors through. About 46 lines read
  `localizedDescription` in the app and extension; the ones that show it use
  the helper, logs don't.
- RcloneKit stays unlocalized. Its two default messages ("Job failed",
  "Search failed") become public constants, so the helper can recognize and
  localize them without changing the English.
- Tests give each classifier an error whose `localizedDescription` is Spanish
  and expect the same answer as for the English one.

The English a user sees does not change.

## Phase 3: text that bypasses the catalogs

One rule: **a literal a user can see goes through `String(localized:)`, or is
a literal argument SwiftUI localizes itself** (`Text("…")`, `Button("…")`).
Properties and component parameters stay `String`, so callers, notifications
and tests keep working. App Intents keep `LocalizedStringResource`.

The English wording does not change in this phase.

Cases that need more than wrapping:

- **Sentences built from parts** (`busySentence` and `busySummary` in
  `CloudSummary.swift`, `KeepDownloadedIntents.message`, the notification body
  in `TransferNotificationService`). Each variant becomes one whole string
  with placeholders. No verb, unit or status word is inserted into another
  sentence.
- **Plurals.** A count that is printed becomes a catalog plural: the key is
  `"\(count) items"` and the English `one` and `other` forms live in the
  catalog. Xcode requires every form to print the number. A label that
  doesn't print it keeps two plain keys and the branch. The existing
  `^[…](inflect: true)` strings become catalog plurals too, since automatic
  agreement doesn't cover every language we ship.
- **Two counts.** `StorageSettingsView`'s help is two sentences, so it
  becomes two strings. A single sentence with two counts uses catalog
  `substitutions`, and the script supports those.
- **Durations** (`etaText`, the "1 day" and "1 hour" strings) also become
  catalog plurals, to keep their current English wording.
- **`ShortcutError`.** `LocalizedStringResource` of `"\(message)"` extracts
  the key `%@`. `message` is localized instead, and the resource stays a
  passthrough.
- **`SortField`.** Its raw value is the menu label. It gets a `title`
  property and keeps its raw values.
- **`TransferOperation.rawValue.capitalized`** in notifications becomes a
  string per operation.
- **`ConfigFieldLabel` and `ConfigQuestionCopy`.** The written labels are
  localized. Labels derived mechanically from an option name stay English, as
  does rclone's own help.
- **Names written to storage stay English:** the "(conflicted copy …)"
  suffix in `WriteConflicts` and the default "… Encrypted" remote name. Other
  Macs see them and rclone restricts them. They go on the lint's allowlist.

Text already saved stays in the language it was saved in: failure messages in
the transfer history, for example. Nothing may compare such saved text.

**Comments.** Every new or changed key whose meaning is not plain from the
English gets a comment: what the placeholders are, whether it is a button, a
title or a status, and any single word with two meanings. Two meanings of one
English word get separate keys.

**Lint.** `scripts/lint-unlocalized.py` reads the source and fails on a
multi-word literal that is neither an extracted key nor on an allowlist
(`path:literal`, with a reason), skipping comments, logging, `#Preview`,
`Views/Debug` and `Perf`. An allowlist entry that matches nothing also fails,
so the list only shrinks. It runs in CI after `--check`. It can't see
one-word labels or text assembled at run time. The run below covers those.

**Pseudolocalization run.** Launch the app with
`-NSDoubleLocalizedStrings YES` and go through every screen: Home, the
browser, Add Cloud, a cloud's tabs, Transfers, Backups, Compare, Mounts, each
Settings tab, the menu bar panel and the share sheet. Text that isn't doubled
is a miss; text that is cut off is a layout bug. Both are fixed before
Spanish. There are 108 fixed frame widths and 53 `lineLimit(1)` uses to watch.

## Phase 4: the translation script

`scripts/localize/`, Python, ported from OneScribe's package of the same name
(`catalog`, `engine`, `localize`, `coverage`, and their tests) and cut down to
what Nimbus needs. Three parts are new, because OneScribe's `catalog` reads
only plain values and `variations.plural`: `substitutions`; `stringSet`
(Nimbus's App Shortcut phrases), where a translation has at least one phrase
and every phrase contains `${applicationName}`; and `drafts.json`.

- `python3 -m localize.localize --locale es` fills entries that have no value
  for that locale, in every catalog including `InfoPlist` and
  `ServicesMenu`, and writes them as `needs_review`. It drafts again an entry
  whose recorded English hash no longer matches, if the value is still the
  recorded draft. It never changes a person's entry; when the English under
  one has changed, it lists it. It skips `shouldTranslate: false` and `stale`
  keys and refuses `de`.
- Engine: Claude through the Anthropic API (`claude-sonnet-5-5`), behind a
  one-method interface so tests need no network. The key comes from
  `ANTHROPIC_API_KEY`. It runs on a maintainer's Mac, never in CI. Only
  catalog strings and comments, which are public, are sent.
- The prompt carries the app's purpose, the key's comment, and
  `docs/localization/glossary-<locale>.md`. The glossary uses macOS's own
  terms where Finder or System Settings has one (Keep Downloaded, Eject,
  Trash, Sign In) and fixes Nimbus's own (cloud, mount, backup, transfer).
  Register: informal (tú, você) except French (vous), Japanese (です/ます) and
  neutral written Simplified Chinese.
- **Rejected, never written:** a translation that drops, adds or retypes a
  placeholder, misses a plural category the language needs, or is empty.
- **Reported, written anyway:** text identical to English, a glossary term
  translated another way, or a length over 1.5 times the English.
- `python3 -m localize.coverage` prints missing, `needs_review` and
  `translated` counts per language. It exits 0, or 1 with `--require es`,
  which the release step below uses.
- The script's tests use the standard library and run as a new step in CI.

**High-risk strings.** `scripts/localize/high_risk.json` lists the keys about
deleting, overwriting, syncing that removes files, freeing downloads, and
encryption passwords. `scripts/localize/risk_reviewed.json` lists keys that
match the risk words (delete, remove, erase, overwrite, replace, trash, free
up, sync, password, encrypt) but are harmless. The script refuses to run while
a matching key is in neither list or a listed key no longer exists. So the
maintainer classifies new ones at translation time, and contributors never
have to.

For high-risk strings, a second, separate call translates the result back to
English without seeing the source, and a third judges whether the meaning
survived. A failure leaves the key in English and records it as held in
`drafts.json`. The language PR lists every high-risk string with its
translation, its back-translation and any held ones.
`python3 -m localize.verify --locale es` runs the same check on the values in
the catalog without changing them; a maintainer runs it on a contributor's PR
that edits a high-risk string.

## Phase 5: Spanish, the pilot

1. Write `docs/localization/glossary-es.md`, run the script, and commit the
   catalogs.
2. Make the build contain `es.lproj` for the app and both extensions, with
   `xcodegen generate` reproducing the committed project. Any region setting
   goes in `project.yml`, never only in the `.pbxproj`.
3. Tests read the `es.lproj` bundles directly, since the tests run in English
   and `String(localized:locale:)` still reads the current language's table:
   `es` tables exist in the app and both extensions, a sample plural gives the
   right form, and the app is still named Nimbus.
4. No Spanish snapshots. `String(localized:)` ignores a view's locale, so they
   would be half English, and a second test run in Spanish isn't worth its CI
   time for a pilot. Item 5 covers layout.
5. Go through the same screens as the pseudolocalization run with
   `-AppleLanguages (es)`. Check the Finder actions, badges, Services item
   and Shortcuts on a Mac set to Spanish, signed build.

The PR says the translation is an AI draft and asks for readers.

The Spanish drafts came from agents instead of API calls: a throwaway
file-backed engine fed the script, with separate agents translating,
back-translating (without seeing the English) and judging. Validation,
`drafts.json` and the high-risk check were the script's own, unchanged.

**Release step**, added to CLAUDE.md's Releasing section: before the version
PR, run `localize` for each shipped language the script writes, then
`coverage --require` for each. It fails on a missing string that isn't held.
This is what keeps a shipped language from going half-English; CI never does.

## Phase 6: review by people

- An issue form, "Report a translation": language, the text as shown, the
  better text, and where it appears.
- A CONTRIBUTING section, "Translations": edit the catalog in Xcode or as
  JSON, one language per PR; adding a language starts with an issue. XLIFF is
  export only, in a separate clone, for people who use a translation tool; the
  changed values are copied into the catalog by hand. Importing XLIFF adds
  placeholder entries, deletes Debug-only keys and edits the project file.
- In Settings › About, shown only when the app runs in a language other than
  English: "Help improve this translation", linking to that issue form.

## Order and coordination

Phases 1 to 5 in that order; 6 lands with or before 5. Phase 3 is split by
area (Home and menu bar, Add Cloud, browser and Finder, backups and
transfers, settings) so each PR can be reviewed on its own.

German is sklahr's and can land at any point, as agreed in #210. Phase 2 has
to be merged before a release that contains it, because error matching breaks
in any second language. If that release comes before phase 3 is done, German
has English gaps; the release notes say so. The anti-goal binds the languages
the script writes. Phase 3 keeps the English text of existing keys, except the
ones that become plurals; each PR lists those so sklahr can carry them over.
Tell sklahr in #210 before phase 2 starts. Phase 6's link works for German
too.

## Verification

Each phase: build, the full test suite, the catalog check and, from phase 3,
the lint. Phases 3 and 5 also need the run through the app described above,
since English tests can't see a missed or cut-off string.

## Left to the builder

File layout inside `scripts/localize/`, the lint's exact patterns, key names
for split meanings, batch sizes, and how `drafts.json` is laid out.

## Calls made here, not by Jon

- No human read is required before a language ships. Back-translation is the
  gate for high-risk strings.
- A failed high-risk check leaves that string in English, the one exception
  to "nothing stays English".
- Informal register in Spanish.
- CI fails on an out-of-sync catalog, which costs a contributor one command.
- German may ship with gaps rather than wait for phase 3.
- Names written to storage stay English.
- No Spanish snapshots.
