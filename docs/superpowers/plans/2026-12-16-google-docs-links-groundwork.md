# Google Documents as Links: Groundwork (2b) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let the File Provider extension show a location's Google documents as `.webloc` links when a mode file says so, and make the browser's Show in Finder, Copy Path and Keep Downloaded name those links, without anything writing the mode file yet (every location stays on *copies*).

**Architecture:** A small JSON file in the app group container (`google-documents.json`, location name → `copies`/`links`) is read by a `GoogleDocumentModeStore` cached by modification date, like `CloudCapabilities`. `MemberRouter` looks up the mode of the location a domain path belongs to (the domain, or the member folder in the one Finder location) and passes it to `DriveFinderFS`, which sets `export_formats=webloc` for *links*. In the app, `ServiceDocument` learns the name Finder gives a Google document in *links*, and `FinderIntegration.finderPath` maps a browser path to it.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, File Provider, RcloneKit (local package), XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-13-google-docs-as-links-design.md`, section "2b: groundwork for links", decisions 5, 6 and 8, "Storage and upgrade" and "Known traps".

**Base:** builds on #355 (Export As…), which reshapes `DriveFinderFS.Options`, `MemberRouter.driveOptions` and the end of `MemberRouter.resolveTarget`, the same code this plan changes.

## Global Constraints

- Everything under `Nimbus/Shared/` builds for both the app and the File Provider extension.
- Until the app writes the mode file, the extension treats every location as *copies*. Once the file exists, a location without an entry is *links* (spec, "Storage and upgrade").
- In *links*, `export_formats` is exactly `webloc`, whatever the cloud's own list says; `formats` and `import_formats` stay empty, `use_trash` stays as it is (spec decision 5).
- Only Drive leaves change. Every other backend's fs string is byte-for-byte what it is today.
- Item identifiers never carry injected parameters (unchanged).
- The app's own view (`DomainFS.plain`, the browser) never applies Finder's overrides.
- No new user-visible strings are expected. If one is added, follow CLAUDE.md's localization rules and run `scripts/sync-catalogs.sh`.
- After adding a file: `cd Nimbus && xcodegen generate && git checkout -- FileProviderExtension/Info.plist`. Commit the regenerated `Nimbus.xcodeproj/project.pbxproj`; revert any change under `Nimbus.xcodeproj/xcshareddata`.
- App tests: the `xcodebuild ... test` command in CLAUDE.md (skipping `RcloneConfigMachineTests`), with `CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO` when there is no signing team. A single suite: add `-only-testing:NimbusTests/<Suite>`.
- Snapshot tests can fail on machines whose rendering differs from the reference images; those failures are not this plan's.
- Commit messages: Conventional Commits, American spelling.

## Review Focus

1. **A mode file edited while the extension runs** (the live test writes it by hand): the next operation must see the new mode without a restart, also when two writes land within the same second. Pinned in Task 1 (`rereadsAfterRewrite`).
2. **A damaged or unexpected mode file** (truncated JSON, an unknown value like `"shortcuts"`): must behave as *copies*, never as *links* by accident. Pinned in Task 1 (`unreadableFileMeansCopies`, `unknownValueMeansCopies`).
3. **The one Finder location with two Drive members in different modes**: each member folder follows its own row; the root and member folders themselves are untouched. Pinned in Task 3 (`oneLocationMembersFollowTheirOwnMode`).
4. **A combine mixing Drive and S3 in a *links* location**: only the Drive member's fs changes; search fan-out and share-link hops get the same fs as listings. Pinned in Task 3 (`linksTouchOnlyDriveMembers`, `searchAndShareHopFollowTheLocation`).
5. **A download that falls back to the HTTP path in a *links* location**: that path reads the cloud's own fs, without the override, so it must never serve a link; plain files still download. Pinned in Task 2 (`linksDomainRefusesLinkFallbackAndDownloadsPlainFiles`).

---

### Task 1: The mode file and its reader

**Files:**
- Create: `Nimbus/Shared/GoogleDocumentModes.swift`
- Test: `Nimbus/NimbusTests/GoogleDocumentModesTests.swift`

**Interfaces:**
- Produces:
  - `enum GoogleDocumentMode: String, Codable, Sendable { case copies, links }`
  - `struct GoogleDocumentModes: Equatable, Sendable` with `init(recorded: [String: GoogleDocumentMode]?)`, `static let unrecorded` (`recorded == nil`), and `func mode(for location: String) -> GoogleDocumentMode`: `.copies` when `recorded` is nil, else `recorded[location] ?? .links`.
  - `final class GoogleDocumentModeStore: @unchecked Sendable` with `init(url: URL)`, `static let shared: GoogleDocumentModeStore?` (app group container + `google-documents.json`, nil without an app group, as `CloudCapabilities.shared`), and `func modes() -> GoogleDocumentModes`.
- File format: one JSON object, location (cloud) name → `"copies"` or `"links"`, e.g. `{"Work":"copies","gdrive":"links"}`. Written by hand in this PR's live test; written by the app in 2c (no writer here).

- [ ] **Step 1: Write the failing tests** in `GoogleDocumentModesTests.swift` (`@Suite("Google document modes")`), each with a store on a temporary file:
  - `missingFileMeansCopies`: no file → `modes() == .unrecorded`, `mode(for: "gdrive") == .copies`.
  - `missingEntryMeansLinks`: `{"Work":"copies"}` → `mode(for: "Work") == .copies`, `mode(for: "gdrive") == .links`.
  - `linksEntry`: `{"gdrive":"links"}` → `.links`.
  - `emptyObjectMeansAllLinks`: `{}` → `mode(for: "anything") == .links` (the file's existence is the record).
  - `unreadableFileMeansCopies`: `{"gdrive":` (truncated) → `.unrecorded`.
  - `unknownValueMeansCopies`: `{"gdrive":"shortcuts","Work":"links"}` → `mode(for: "gdrive") == .copies`, `mode(for: "Work") == .links`.
  - `rereadsAfterRewrite`: write `{"gdrive":"copies"}`, read; write `{"gdrive":"links"}` and set the file's modification date 1 s later with `FileManager.setAttributes`; read → `.links`.

- [ ] **Step 2: Run them to verify they fail**

Run: the app tests with `-only-testing:NimbusTests/GoogleDocumentModesTests`.
Expected: build failure, `GoogleDocumentModeStore` not found.

- [ ] **Step 3: Implement `GoogleDocumentModes.swift`**

Decode as `[String: String]` and map each value with `GoogleDocumentMode(rawValue:) ?? .copies`, so an unknown value is *copies* and the rest of the file still counts. Cache the decoded result against the file's modification date with a lock, reading the date as `CloudCapabilities.modificationDate()` does (`removeAllCachedResourceValues()` first; the extension's run loop may never turn). A missing or undecodable file yields `.unrecorded`. Doc comments say who writes the file (the app, from 2c) and the two rules of "Storage and upgrade".

- [ ] **Step 4: Regenerate the project** (Global Constraints), run the suite.
Expected: all 7 pass.

- [ ] **Step 5: Commit**

```bash
git add Nimbus/Shared/GoogleDocumentModes.swift Nimbus/NimbusTests/GoogleDocumentModesTests.swift Nimbus/Nimbus.xcodeproj/project.pbxproj
git commit -m "feat(shared): read each Finder location's Google document mode"
```

---

### Task 2: The *links* override in `DriveFinderFS`

**Files:**
- Modify: `Nimbus/Shared/DriveFinderFS.swift` (`Options`, `applying`)
- Modify: `Nimbus/Shared/MemberRouter.swift` (`driveOptions` only: build the new `Options`; still always `.copies` for now)
- Modify: `Nimbus/Shared/DomainFS.swift` (`requireReadiness`)
- Test: `Nimbus/NimbusTests/DriveFinderFSTests.swift`, `Nimbus/NimbusTests/DownloadFallbackTests.swift`

**Interfaces:**
- Consumes: `GoogleDocumentMode` (Task 1).
- Produces: `DriveFinderFS.Options` becomes `{ var documents: GoogleDocumentMode?; var forcesTrash: Bool; var exportOnly: String? }`, replacing `overrides: Bool`. `documents == nil`: no Finder overrides (the app's view); `.copies`: today's list (user's, rclone's defaults, `webloc`); `.links`: `export_formats=webloc`. `import_formats=""` follows `documents != nil` exactly as it followed `overrides`. `isEmpty` is `documents == nil && !forcesTrash && exportOnly == nil`. `exportOnly` keeps precedence over `documents` for `export_formats`, as #355 has it.
- `applying(...).appendedLinkFormat` in *links*: always true. The HTTP fallback reads the cloud's own fs, which can't carry the override, so it refuses every link in a *links* location.
- `DomainFS.requireReadiness(trashing:)` needs types when `router.appliesOverrides || trashing`; write that directly instead of building an `Options`.

- [ ] **Step 1: Write the failing tests.** Update the existing `Options(overrides: true, …)` uses to `documents: .copies` (and `overrides: false` to `documents: nil`), then add to `DriveFinderFSTests`:
  - `linksSetsOnlyWebloc`: `Self.fs("gdrive:", entry: Self.drive(exportFormats: "odt"), options: .init(documents: .links, forcesTrash: false))` `== "gdrive,export_formats='webloc',formats='',import_formats='':"`; the same with `target "g,export_formats=rtf:Work"` keeps `Work` and gives `export_formats='webloc'`.
  - `linksKeepsUseTrash`: `.links` with `forcesTrash: true` contains `use_trash='true'` and `export_formats='webloc'`.
  - `linksAlwaysReportsAppendedLinkFormat`: `applying(.links …).appendedLinkFormat` is true for user lists `nil`, `"webloc"`, `"docx,webloc"`.
  - In `DownloadFallbackTests`: `linksDomainRefusesLinkFallbackAndDownloadsPlainFiles`: in a *links* location, `decision(...)` for a link export is `.refuse`; for a plain file it is unchanged.

- [ ] **Step 2: Run** `-only-testing:NimbusTests/DriveFinderFSTests -only-testing:NimbusTests/DownloadFallbackTests`. Expected: build failure on `documents:`.

- [ ] **Step 3: Implement** the `Options` change and the *links* branch in `applying`. One switch on `options.documents` decides the export list; don't add a second `if` beside the existing one. Update the doc comments on `Options`, `injectedKeys` and `DownloadFallback.decision` (the `appendedLinkFormat` paragraph) to cover *links*. In `MemberRouter.driveOptions`, pass `documents: appliesOverrides ? .copies : nil` (Task 3 replaces `.copies`).

- [ ] **Step 4: Run** the two suites plus `MemberLeafTests`, `DomainFSTests`, `CapabilitiesSnapshotTests`, `ServiceDocumentRemovalTests`, `ServiceOpenTests`. Expected: all pass (no behavior change outside the new tests).

- [ ] **Step 5: Commit**

```bash
git commit -am "feat(shared): Drive fs with every Google document as a link"
```

---

### Task 3: Each location's mode through the router

**Files:**
- Modify: `Nimbus/Shared/MemberRouter.swift`
- Modify: `Nimbus/Shared/DomainFS.swift` (`init`, `resolvedFinder`, `shareLinkLocation`, `searchHits`)
- Test: `Nimbus/NimbusTests/MemberLeafTests.swift`, `Nimbus/NimbusTests/DomainFSTests.swift`

**Interfaces:**
- Consumes: `GoogleDocumentModes`, `GoogleDocumentModeStore` (Task 1); `Options.documents` (Task 2).
- Produces:
  - `MemberRouter.init(remoteName:entries:appliesOverrides:exportOnly:documentModes: GoogleDocumentModes = .unrecorded)`; `exporting(only:)` carries `documentModes` along.
  - `func location(ofDomainPath path: String) -> String`: the first path component when `remoteName == OneLocation.domain` (a member's folder is named after its cloud), else `remoteName`.
  - `func resolveLeafTarget(_ rawTarget: String, location: String) -> (fs: String, leaf: MemberLeaf)`: the new parameter names the location the raw target is reached from.
  - The private walk (`resolveTarget`) takes the location (from `resolveDomainPath`, or `resolveLeafTarget`'s argument) and `driveOptions` uses `documents: appliesOverrides ? documentModes.mode(for: location) : nil`. `combineLeaf` passes its caller's location on.
  - `DomainFS.init(…, documentModes: GoogleDocumentModes = .unrecorded, …)` forwards to the router. `DomainFS.resolvedFinder(…, documentModes: GoogleDocumentModeStore? = .shared, …)` passes `documentModes?.modes() ?? .unrecorded`. `plain` is unchanged.
  - Callers: `shareLinkLocation` passes `router.location(ofDomainPath: path)`; `searchHits` passes `remoteName` for the whole-remote search and `router.location(ofDomainPath: upstream.folder)` per upstream.

- [ ] **Step 1: Write the failing tests** in `MemberLeafTests` (fixtures already there: `gdrive`, `myalias` → `gdrive:Base`, `comb` with Drive, S3 and crypt members, `#clouds` with `comb` and `myalias`). Let `links = "export_formats='webloc',formats='',import_formats=''"`.
  - `linksForAPlainDrive`: router `gdrive`, overrides on, modes `["gdrive": .links]` → `routing("a/b").route` is `.whole` with fs `"gdrive,\(links):"`; with modes `["gdrive": .copies]` the fs carries today's `Self.exports`; with `.unrecorded` too.
  - `linksForAnAlias`: router `myalias`, modes `["myalias": .links]` → fs `"gdrive,\(links):Base"`. Modes `["gdrive": .links, "myalias": .copies]` → *copies* (the location decides, not the Drive it reaches).
  - `linksTouchOnlyDriveMembers`: router `comb`, modes `["comb": .links]` → `w/x` lands on `"gdrive,\(links):Work"`; `s/x` keeps `"s3:b"`; `c/x` keeps `"crypt1:"`.
  - `oneLocationMembersFollowTheirOwnMode`: router `#clouds`, modes `["myalias": .links, "comb": .copies]` → `myalias/x` gets `links`, `comb/w/x` gets `Self.exports`; `routing("")` is `.root` and `routing("myalias")` is `.topLevel`, as today; `location(ofDomainPath: "myalias/x") == "myalias"`, `location(ofDomainPath: "") == ""`.
  - `overridesOffIgnoreModes`: overrides off, modes `["gdrive": .links]` → fs `"gdrive:"`.
  - `searchAndShareHopFollowTheLocation`: router `comb` with `["comb": .links]`: `resolveLeafTarget("myalias:", location: "comb").fs == "gdrive,\(links):Base"`; with `location: "other"` (absent from a recorded file) also links; with `.unrecorded` it is `Self.exports`.
  - In `DomainFSTests`, `resolvedFinderReadsTheModeFile`: a temporary `GoogleDocumentModeStore` holding `{"gdrive":"links"}` and a ready capabilities store → `resolvedFinder(…, documentModes: store).location("a").fs` contains `export_formats='webloc'`; `documentModes: nil` gives today's list.
  - In `DomainFSTests`, `aDocumentListedAsALinkKeepsTheReadOnlyRules` (spec decision 6): a `FakeDomainRclone` listing `Report.webloc` with MIME `application/x-link-webloc`, no hashes, through a *links* `DomainFS` on `gdrive`: `listWithLeaf("")` returns it with a Drive leaf for which `leaf.isServiceDocument(file, md5Requested: true)` and `leaf.isLinkExport(file)` are true; `ServiceDocumentPolicy.allowsRename(from: "Report.webloc", to: "Plan.webloc", mimeType:)` is true and `to: "Report.docx"` false; `ServiceDocumentItemState(...).fileCapabilities` lacks `.allowsWriting` and `.allowsDeleting`. The same listing with an MD5 (`Bookmark.webloc` uploaded by Duplicate) is not a document.

- [ ] **Step 2: Run** `MemberLeafTests` and `DomainFSTests`. Expected: build failure on `documentModes:`.

- [ ] **Step 3: Implement.** Thread the location through the walk as a parameter; don't store it on the router. Update the doc comments of `MemberRouter` (the type comment names "where `DriveFinderFS` applies to a Drive leaf"), `resolveLeafTarget` and `DomainFS.resolvedFinder`.

- [ ] **Step 4: Run** the whole app suite. Expected: passes, apart from snapshot differences (Global Constraints).

- [ ] **Step 5: Commit**

```bash
git commit -am "feat(shared): show a location's Google documents as links when its mode says so"
```

---

### Task 4: Browser paths map to Finder names

**Files:**
- Modify: `Nimbus/Nimbus/ViewModels/ServiceDocument.swift`, `Nimbus/Nimbus/ViewModels/GoogleDocuments.swift` (the Google initializer)
- Modify: `Nimbus/Nimbus/Services/FinderIntegration.swift`
- Modify call sites: `Nimbus/Nimbus/Views/Browser/BrowserView.swift` (`.revealInFinder`, `.copyPath`), `Nimbus/Nimbus/Views/Search/SearchResultsView.swift` (`menu(for:remote:)`), `Nimbus/Nimbus/Views/Volume/FileInspector.swift` (Show in Finder, Copy Path, and the Keep on this Mac section's `location` and `set`), `Nimbus/Nimbus/Views/Browser/CloudStatusColumn.swift` (`refreshKept`, `isItemMaterialized`), and the two places that create a `CloudStatusColumn` (`FileRowView.swift`, `FileInspector.swift`)
- Test: `Nimbus/NimbusTests/ServiceDocumentTests.swift`, new `Nimbus/NimbusTests/FinderPathTests.swift`

**Interfaces:**
- Consumes: `GoogleDocumentModes`, `GoogleDocumentModeStore.shared` (Task 1).
- Produces:
  - `ServiceDocument.linkName: String?`: the name Finder gives the document in a *links* location; nil for a service without links. The Google initializer sets `name + ".webloc"` when `suffix` isn't empty, else nil (a listed name without its export suffix can't be mapped safely).
  - `FinderIntegration.finderPath(of file: FileItem, document: ServiceDocument?, remote: String, modes: GoogleDocumentModes) -> String`: `file.path` with its last component replaced by `document.linkName` when `modes.mode(for: remote) == .links` and `linkName` is set; else `file.path`. The location is `remote`: a browsed cloud is either its own location or a member folder named after it.
  - A convenience overload without `modes:` that reads `GoogleDocumentModeStore.shared?.modes() ?? .unrecorded`; call sites use it.
  - `CloudStatusColumn` gains `document: ServiceDocument?` (default nil) and uses `finderPath` for its pin and materialized lookups. Each call site gets the document the same way its view already does (`viewModel.serviceDocuments.document(for:)`, `cloud.serviceDocuments[file.searchRowID]`, the inspector's `serviceDocument`, the row's `serviceDocument`).

- [ ] **Step 1: Write the failing tests.**
  - `ServiceDocumentTests.linkNameForGoogleDocuments`: Doc `Report.docx` → `"Report.webloc"`; `Report.v2.docx` → `"Report.v2.webloc"`; a Form already listed as `Form.webloc` → `"Form.webloc"`.
  - `FinderPathTests` (`@Suite("Finder path")`), with a Doc `ServiceDocument` built from the fixtures `ServiceDocumentTests` uses:
    - `copiesKeepTheListedPath`: modes `["gdrive": .copies]`, `Work/Report.docx` → `Work/Report.docx`.
    - `unrecordedKeepsTheListedPath`: `.unrecorded` → unchanged.
    - `linksMapTheName`: modes `["gdrive": .links]`, `Work/Report.docx` → `Work/Report.webloc`; at the root, `Report.docx` → `Report.webloc`.
    - `otherLocationsModeDoesntApply`: modes `["Work": .links, "gdrive": .copies]`, remote `gdrive` → unchanged.
    - `plainFilesAndFoldersKeepTheirPath`: `document: nil` with `.links` → unchanged.

- [ ] **Step 2: Run** `-only-testing:NimbusTests/ServiceDocumentTests -only-testing:NimbusTests/FinderPathTests`. Expected: build failure on `linkName`.

- [ ] **Step 3: Implement** `linkName`, `finderPath`, then wire the call sites listed above to pass `finderPath(...)` where they passed `file.path` to `revealItem`, `copyFinderPath`, `setKeepDownloaded`, `FinderLocation.resolve` and `isItemMaterialized`. Copy Nimbus Link and Copy rclone Path keep `file.path`: they name the cloud's own path, not Finder's.

- [ ] **Step 4: Regenerate the project, run the whole app suite.** Expected: only the known failures. Then `scripts/sync-catalogs.sh --check build/DerivedData-tests` and `python3 scripts/lint-unlocalized.py` pass.

- [ ] **Step 5: Commit**

```bash
git add -A Nimbus/Nimbus Nimbus/NimbusTests Nimbus/Nimbus.xcodeproj/project.pbxproj
git commit -m "feat(browser): name Google documents as Finder shows them in a links location"
```

---

### Task 5: Verify, review and live-test

- [ ] **Step 1:** Each commit builds and passes its tests. `cd RcloneKit && swift test` passes (RcloneKit is untouched; this confirms it).
- [ ] **Step 2:** Whole-branch review against the spec's 2b section, correctness and code quality (duplication, readability, idiomatic Swift, each changed function read whole). Repeat until a round is clean.
- [ ] **Step 3: Live test** on a real Drive, in a test folder. Write `google-documents.json` by hand in the app group container (`{"gdrive":"links"}`, other entries per case), then reimport the domain. Check:
  - each Google type (Doc, Sheet, Slides, Drawing, Form, Map) lists as `<title>.webloc` and opens in the browser; Quick Look shows the address;
  - rename `X.webloc` → `Y.webloc` renames the document; → `Y.docx` is refused and the old name returns;
  - Duplicate inside the cloud uploads a plain `.webloc` (it then lists as a file with an MD5); drag-out makes a working link copy;
  - from the browser in that location: Show in Finder selects the `.webloc`, Copy Path copies its path, Keep Downloaded pins it (Finder shows it kept);
  - with the file removed again: everything is back to copies;
  - the touched folders have no " 2" duplicates.
