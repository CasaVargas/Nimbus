# Browser View Options Persist Across Clouds: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The browser's view mode, sort field and sort direction are one saved, app-wide setting instead of resetting on every cloud switch.

**Architecture:** `AppSettings` gains three saved properties in its existing stored-`var`-with-`didSet` pattern. `BrowserViewModel` takes the `AppSettings` in its initializer, and its `viewMode`, `sortField` and `sortAscending` become computed properties that read and write those settings. Callers, bindings and `sortedFiles` don't change.

**Tech Stack:** Swift 6, SwiftUI, `@Observable`, Swift Testing, UserDefaults.

**Spec:** `docs/superpowers/specs/2026-12-16-browser-view-options-design.md`

## Global Constraints

- Branch `fix/browser-view-options`, from `main` at 67207e4.
- No new source files. The Xcode project file must not change, because PR #351 (open at the time, since merged) edits it.
- No user-visible strings change, so the string catalogs need no sync.
- Run the app tests (`xcodebuild … test -skip-testing:NimbusTests/RcloneConfigMachineTests`, as in CLAUDE.md). About 20 snapshot `hashTolerance` failures happen on `main` too; everything else must pass.
- The defaults stay as they are today: `.list`, `.name`, ascending.

## Review Focus

1. A stored value that no longer matches an enum case (an older or hand-edited preference) → falls back to the default instead of crashing. Pinned in Task 1.
2. A fresh install with nothing stored → list, by name, ascending, same as today. Pinned in Task 1.
3. Switching clouds or following `nimbus://show` into another cloud makes a new model, which must start in the saved view and sort. Pinned in Task 2 (a second model sees the first one's choices).
4. The list's column header toggles `sortAscending`. It goes through the same forwarding property, so the direction is saved too. Pinned in Task 2 (`sortedFiles` follows a direction set in the settings).
5. Tests must never write the real `UserDefaults`: every `AppSettings` in tests is built on `ScratchDefaults.make(_:)`. Checked in review.

---

### Task 1: Saved view options in `AppSettings`

**Files:**
- Modify: `Nimbus/Nimbus/State/AppSettings.swift` (init block, plus the three properties next to `inspectorVisible`, around line 107)
- Test: `Nimbus/NimbusTests/AppSettingsTests.swift`

**Interfaces:**
- Produces, on `AppSettings`:
  - `var browserViewMode: ViewMode`, saved under key `"browserViewMode"` as `rawValue`, default `.list`
  - `var browserSortField: SortField`, saved under key `"browserSortField"` as `rawValue`, default `.name`
  - `var browserSortAscending: Bool`, saved under key `"browserSortAscending"`, default `true` (read with `defaults.object(forKey:) as? Bool ?? true`, like `addNewRemotesToFinder`)

  `ViewMode` and `SortField` are declared in `BrowserViewModel.swift`, in the same module. Leave them there.

- [ ] **Step 1: Write the failing tests** in `AppSettingsTests`

```swift
@Test func browserViewOptionsDefaultToListByNameAscending() {
    let settings = AppSettings(defaults: isolatedDefaults())
    #expect(settings.browserViewMode == .list)
    #expect(settings.browserSortField == .name)
    #expect(settings.browserSortAscending)
}

@Test func browserViewOptionsRoundTrip() {
    let defaults = isolatedDefaults()
    let first = AppSettings(defaults: defaults)
    first.browserViewMode = .gallery
    first.browserSortField = .modified
    first.browserSortAscending = false

    let second = AppSettings(defaults: defaults)
    #expect(second.browserViewMode == .gallery)
    #expect(second.browserSortField == .modified)
    #expect(second.browserSortAscending == false)
}

@Test func unknownBrowserViewOptionsFallBack() {
    let defaults = isolatedDefaults()
    defaults.set("columns", forKey: "browserViewMode")
    defaults.set("Kind", forKey: "browserSortField")
    let settings = AppSettings(defaults: defaults)
    #expect(settings.browserViewMode == .list)
    #expect(settings.browserSortField == .name)
}
```

- [ ] **Step 2: Run the tests and see them fail.** The test build fails: `AppSettings` has no member `browserViewMode`.

- [ ] **Step 3: Add the three properties** in the existing pattern: a stored `var` with a `didSet` that writes to `defaults`, initialized in `init` with an unknown value falling back to the default. Give them one shared doc comment saying they're the browser's view options, shared by every cloud and window.

- [ ] **Step 4: Run the tests and see them pass.** The three new tests pass.

- [ ] **Step 5: Commit**

```bash
git add Nimbus/Nimbus/State/AppSettings.swift Nimbus/NimbusTests/AppSettingsTests.swift
git commit -m "feat(settings): save the browser's view mode and sort order"
```

### Task 2: The browser model reads and writes them through the settings

**Files:**
- Modify: `Nimbus/Nimbus/ViewModels/BrowserViewModel.swift` (`viewMode`/`sortField`/`sortAscending` at lines 100–102, `private let client` around line 136, `init` around line 169)
- Modify: `Nimbus/Nimbus/Views/Volume/VolumeView.swift:103` (the `BrowserViewModel(` call)
- Modify: `Nimbus/Nimbus/Views/Browser/BrowserView.swift:237` (fallback `BrowserViewModel(client:)`)
- Test: `Nimbus/NimbusTests/BrowserViewModelTests.swift` (`makeViewModel` at line 91, plus a new extension at the end of the file)

**Interfaces:**
- Consumes: Task 1's `browserViewMode`, `browserSortField` and `browserSortAscending`.
- Produces: `init(client: RcloneClient, settings: AppSettings, capabilityEntries: [String: CloudCapabilities.Entry] = <unchanged default>)`. `settings` is required and has no default, so production code can't silently create a model that ignores the user's choice. `viewMode`, `sortField` and `sortAscending` keep their names and types.

Merge-safety with PR #351, which edits the same file. Keep the edits shaped this way:
- Replace the three stored properties in place with get/set computed properties.
- Add `private let settings: AppSettings` (with a one-line doc comment) directly after `private let client: RcloneClient`.
- In `init`, add `settings` between `client` and `capabilityEntries`, and put `self.settings = settings` as the first line of the body, before `self.client = client`. #351 adds lines after `self.capabilityEntries = …`, so don't touch those.
- Put new tests in a new `extension BrowserViewModelTests` at the very end of the test file. #351 changes lines 381–715.

- [ ] **Step 1: Write the failing tests.** In `makeViewModel`, add a parameter `settings: AppSettings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel"))` and pass it to the initializer. Then add, at the end of the file:

```swift
// MARK: View options

extension BrowserViewModelTests {
    @Test func viewOptionsCarryOverToTheNextCloud() {
        let settings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel"))
        let drive = makeViewModel(remote: "gdrive", settings: settings) { _, _ in (200, "{}") }
        drive.viewMode = .grid
        drive.sortField = .size
        drive.sortAscending = false

        let other = makeViewModel(remote: "s3", settings: settings) { _, _ in (200, "{}") }
        #expect(other.viewMode == .grid)
        #expect(other.sortField == .size)
        #expect(other.sortAscending == false)
    }

    @Test func sortedFilesFollowsTheSavedDirection() async {
        let settings = AppSettings(defaults: ScratchDefaults.make("BrowserViewModel"))
        settings.browserSortAscending = false
        let vm = makeViewModel(settings: settings) { endpoint, _ in
            endpoint == "operations/list"
                ? (200, Self.listJSON([("a.txt", "a.txt", false), ("b.txt", "b.txt", false)]))
                : (200, "{}")
        }
        await vm.loadFiles()
        #expect(vm.sortedFiles.map(\.name) == ["b.txt", "a.txt"])
    }
}
```

- [ ] **Step 2: Run the tests and see them fail.** The test build fails: there's no `settings:` argument in `BrowserViewModel.init`.

- [ ] **Step 3: Make `BrowserViewModel` forward to `AppSettings`** as described under Merge-safety. Callers pass the `AppSettings` they already have from the environment (`@Environment(AppSettings.self) private var settings` exists in both `VolumeView` and `BrowserView`): `BrowserViewModel(client: daemon.client, settings: settings, capabilityEntries: …)` in `VolumeView`, and `BrowserViewModel(client: daemon.client, settings: settings)` in `BrowserView`'s fallback.

- [ ] **Step 4: Run the tests and see them pass.** The two new tests pass, and the only failures are the known snapshot `hashTolerance` ones.

- [ ] **Step 5: Commit**

```bash
git add Nimbus/Nimbus/ViewModels/BrowserViewModel.swift Nimbus/Nimbus/Views/Volume/VolumeView.swift Nimbus/Nimbus/Views/Browser/BrowserView.swift Nimbus/NimbusTests/BrowserViewModelTests.swift
git commit -m "fix(browser): keep the view mode and sort order across clouds"
```

### Task 3: Check that it merges in any order, and in the app

- [ ] **Step 1: Merge check.** `git merge-tree --write-tree` of this branch with #351's head, in both orders and with each side squashed, exits 0.
- [ ] **Step 2: Build and test the tree merged with #351.** Same expected result as in Task 2.
- [ ] **Step 3: Live check.** Set Drive to grid, sorted by size and descending. Switch to another cloud: it shows grid, by size, descending. Switch back: still grid. Open a `nimbus://show` link into a third cloud: grid. Use ⌘3 for gallery, then quit and relaunch: gallery.
