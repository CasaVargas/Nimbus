# Copy Path and Nimbus Links Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Copy Path copies the item's Finder path. A new Copy Nimbus Link copies `nimbus://show/<remote>:<path>`, with ⌥ Copy rclone Path as its alternate. Opening a link shows the item in Nimbus's browser.

**Architecture:** A small `NimbusLink` value type builds and parses links and resolves them to an existing browse route. `FinderIntegration` owns the three copy commands and their titles, and every menu that offers Copy Path today goes through it. Incoming links take the existing `nimbus://` Apple Event path in `AppDelegate`. They are buffered until `NimbusApp` installs a handler, then routed through `AppRouter` to `ContentView`, which resolves them against the daemon and reuses the `.browse` route.

**Tech Stack:** Swift 6, SwiftUI (macOS 15, `modifierKeyAlternate`), AppKit `NSMenu` alternates, Swift Testing, RcloneKit (`item(fs:remote:)`).

**Spec:** `docs/superpowers/specs/2026-12-11-copy-path-and-nimbus-links-design.md`

## Global Constraints

- Menu layout, in every menu that offers Copy Path today:
  - Cloud in Finder: `Copy Path`, then `Copy Nimbus Link` with `⌥ Copy rclone Path` as its alternate.
  - Cloud not in Finder: `Copy Nimbus Link` with `⌥ Copy rclone Path`.
  - Copy Path appears only when the cloud is shown in Finder (`FinderIntegration.isShown` / `isInFinder`). The main menu disables it instead of hiding it, as it does for Show in Finder.
- Link format: `nimbus://show/<remote>:<path>`, and `nimbus://show/<remote>:` for the root. Percent-encode with `.urlPathAllowed`, which leaves `/` and `:` alone and encodes spaces, `?`, `#`, `%` and non-ASCII.
- A link may only navigate and select. It never downloads, opens, previews or writes.
- Refuse links with a scheme other than `nimbus`, a host other than `show`, a query, fragment, user, password or port, an empty remote, a remote starting with `:` or containing `,`, `=` or `/`, a `..` path segment, or a remote that isn't configured. A refused link does nothing visible.
- `nimbus://send?inbox=…` parsing (`ShareInbox.inboxID`) stays unchanged.
- Visible strings go through `String(localized:comment:)`. "rclone" and "Nimbus" stay as they are in translations; say so in the comments.
- Tests run only through `bash .vscode/nimbus-test.sh` (its own DerivedData, unsigned, unregistered afterwards). Never build into `build/DerivedData`. For one suite, run the script's `xcodebuild` line with `-only-testing:NimbusTests/<Suite>` added, then the same unregister lines.
- Commits are on branch `docs/copy-path-spec`, which already holds the spec. Commit messages are in American English, with no AI attribution or trailers. Push nothing.

## Review Focus

1. **A remote name with spaces or unicode** (`My Drive:Résumé 2026.pdf`): the link must round-trip exactly, and it must still be a URL that Notes and Terminal treat as one string. Tested in Task 1.
2. **A link that arrives before the window or remote list exists** (it launches Nimbus): it must wait, not be dropped or refused as an unknown remote. Tested in Task 4 (buffer, and the resolver isn't called before `hasLoaded`).
3. **A link to an item that was renamed or deleted**: show the nearest existing folder above it, never an error and never the root when the parent exists. Tested in Task 4.
4. **A crafted link** (`nimbus://show/:s3,env_auth=true:bucket/x`, `nimbus://show/Work:../../etc`, `nimbus://show/Work:a?x=1`): refused. Tested in Task 1.
5. **Copy Path while macOS is still adding the cloud** (no Finder location): copies nothing and leaves the old clipboard intact. Tested in Task 2.

---

### Task 1: `NimbusLink`: build and parse links

**Files:**
- Create: `Nimbus/Nimbus/Services/NimbusLink.swift`
- Test: `Nimbus/NimbusTests/NimbusLinkTests.swift`
- Run `cd Nimbus && xcodegen generate && git checkout -- FileProviderExtension/Info.plist` after adding files.

**Interfaces:**
- Produces:
  - `struct NimbusLink: Equatable, Sendable { let remote: String; let path: String }`. `path` has no leading or trailing `/`, and is `""` for the root.
  - `init(remote: String, path: String)`, which trims `/` from both ends of `path`.
  - `init?(url: URL)`, which applies every refusal in Global Constraints except the configured-remote check (that happens in Task 4).
  - `var url: URL`
  - `var rclonePath: String`, which returns `"\(remote):\(path)"`.

- [ ] **Step 1: Write the failing tests** (Swift Testing, `@Suite("Nimbus links")`)
  - `urlOfAFile`: `NimbusLink(remote: "gdrive", path: "foo/bar.txt").url.absoluteString == "nimbus://show/gdrive:foo/bar.txt"`
  - `urlOfTheRoot`: `NimbusLink(remote: "gdrive", path: "").url.absoluteString == "nimbus://show/gdrive:"`
  - `urlEncodesWhatURLsCannotHold`: `NimbusLink(remote: "My Drive", path: "a b/50%?#.txt").url.absoluteString == "nimbus://show/My%20Drive:a%20b/50%25%3F%23.txt"`
  - `roundTrips`: for each of `("gdrive","foo/bar.txt")`, `("gdrive","")`, `("My Drive","Résumé 2026.pdf")`, `("Work","a b/50%?#.txt")`, `("w@x.y+z","日本/ファイル")`, `NimbusLink(url: link.url) == link`.
  - `parsesTypedLinks`: `NimbusLink(url: URL(string: "NIMBUS://SHOW/gdrive:foo/")!) == NimbusLink(remote: "gdrive", path: "foo")`. Scheme and host compare case-insensitively, and the trailing `/` is trimmed.
  - `refuses`: `NimbusLink(url:)` is nil for each of
    `nimbus://send?inbox=x`, `nimbus://open/gdrive:a`, `nimbus://show/gdrive`, `nimbus://show/:gdrive:a`, `nimbus://show/:s3,env_auth=true:bucket/x`, `nimbus://show/a=b:x`, `nimbus://show/dir/gdrive:x`, `nimbus://show/gdrive:a?x=1`, `nimbus://show/gdrive:a#f`, `nimbus://u:p@show/gdrive:a`, `nimbus://show:80/gdrive:a`, `nimbus://show/gdrive:../x`, `nimbus://show/gdrive:a/../../b`, `http://show/gdrive:a`, `nimbus:gdrive:a`.

- [ ] **Step 2: Run the tests and check that they fail** (they won't compile until the type exists)

- [ ] **Step 3: Implement `NimbusLink`**
  Build the URL as `"nimbus://show/" + rclonePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!`.
  Parse with `URLComponents(url:resolvingAgainstBaseURL: false)`: drop the leading `/` of `percentEncodedPath`, `removingPercentEncoding`, then split at the first `:`.
  Reuse `ShareInbox.urlScheme` for the scheme. Add `static let showHost = "show"`.

- [ ] **Step 4: Run the tests and check that they pass**

- [ ] **Step 5: Commit** with `feat: add nimbus://show links`

### Task 2: The three copy commands in `FinderIntegration`

**Files:**
- Modify: `Nimbus/Nimbus/Services/FinderIntegration.swift:107-135`
- Modify: `Nimbus/NimbusTests/ItemFinderActionsTests.swift` (the helper tests at the top)

**Interfaces:**
- Consumes: `NimbusLink` (Task 1).
- Produces, replacing `copyPath(remote:path:to:)` and `pathText`:
  - `static var copyPathTitle`: keep the existing string. Change its comment to say it copies the file's location on this Mac, as Finder shows it.
  - `static var copyNimbusLinkTitle`: `"Copy Nimbus Link"`, with a comment that it copies a link that shows the file in Nimbus, and that Nimbus stays as is.
  - `static var copyRclonePathTitle`: `"Copy rclone Path"`, with a comment that it copies the path as the rclone command-line tool writes it, and that rclone stays as is and lowercase.
  - `static func copyFinderPath(remote: String, path: String, bridge: FileProviderBridgeProtocol, to pasteboard: NSPasteboard = .general) async`: uses `bridge.urlForItem`. When that returns nil, it does nothing. Otherwise it writes `url.path` as `.string`.
  - `static func copyNimbusLink(remote: String, path: String, to pasteboard: NSPasteboard = .general)`: writes the link's `absoluteString` as `.string` and the URL as `.URL`, on one pasteboard item.
  - `static func copyRclonePath(remote: String, path: String, to pasteboard: NSPasteboard = .general)`: writes today's `remote:path` text.

- [ ] **Step 1: Replace and add the helper tests**
  - Rename `pathTextIsRemoteColonPath` and `copyPathReplacesTheClipboard` to `copyRclonePathReplacesTheClipboard`. Same assertions, through `copyRclonePath`, including the root, which gives `"Personal:"`.
  - `copyFinderPathCopiesThePOSIXPath`: with `FinderURLBridge(url: URL(fileURLWithPath: "/Users/x/Library/CloudStorage/Nimbus-Personal/Docs/a b.txt"))`, the pasteboard string is `"/Users/x/Library/CloudStorage/Nimbus-Personal/Docs/a b.txt"`, and `bridge.requested == ["Personal:Docs/a b.txt"]`.
  - `copyFinderPathKeepsTheClipboardWithoutALocation`: with `FinderURLBridge(url: nil)` and the pasteboard holding `"old"`, it still holds `"old"`.
  - `copyNimbusLinkWritesTextAndURL`: for `copyNimbusLink(remote: "Work", path: "Docs/a b.txt")`, the string is `"nimbus://show/Work:Docs/a%20b.txt"`, `URL(from: pasteboard)?.absoluteString` (via `NSURL(from:)`) is the same, and `pasteboardItems?.count == 1`.

- [ ] **Step 2: Run `ItemFinderActionsTests` and check that they fail**

- [ ] **Step 3: Implement the three helpers and titles.** Remove `copyPath(remote:path:to:)` and `pathText`. Callers break until Task 3, so Tasks 2 and 3 land as one commit.

### Task 3: Menus

**Files:**
- Modify: `Nimbus/Nimbus/Views/Browser/FileContextMenu.swift` (`FileAction`, `body`)
- Modify: `Nimbus/Nimbus/Views/Browser/FileTableCoordinator.swift:279-305`
- Modify: `Nimbus/Nimbus/Views/Browser/BrowserView.swift:553-554`
- Modify: `Nimbus/Nimbus/Views/AppCommands.swift` (`BrowserMenuState`, `CommandGroup(after: .pasteboard)`)
- Modify: `Nimbus/Nimbus/Views/Search/SearchResultsView.swift:79-89`
- Modify: `Nimbus/Nimbus/Views/Volume/FileInspector.swift:85`
- Test: `Nimbus/NimbusTests/ItemFinderActionsTests.swift`, `Nimbus/NimbusTests/BrowserMenuStateTests.swift`

**Interfaces:**
- Consumes: the Task 2 helpers and titles.
- Produces: `FileAction` keeps `.copyPath` (now the Finder path) and gains `.copyNimbusLink` and `.copyRclonePath`. `BrowserMenuState.canCopyPath` becomes `hasOneSelected && isInFinder`, and `canCopyNimbusLink` (new) is `hasOneSelected`.

- [ ] **Step 1: Update the tests**
  - In `ItemFinderActionsTests`, `titles(_:)` lists visible items only: filter out `isSeparatorItem` and `isAlternate`. Add `alternates(_:)`, which returns `[(primary: String, alternate: String)]` for each alternate item and the item before it.
  - Expected visible titles:
    - In Finder: `["Open", "Download…", "Show in Finder", "Copy Path", "Copy Nimbus Link", "Copy", "Duplicate", "Rename", "Delete"]`
    - Not in Finder: `["Open", "Download…", "Copy Nimbus Link", "Copy", "Duplicate", "Rename", "Delete"]`
    - Fixed folder in Finder: `["Open", "Add to Bookmarks", "Download…", "Show in Finder", "Copy Path", "Copy Nimbus Link", "Copy"]`
  - `listMenuOffersTheRclonePathBehindTheLink`: in both Finder states, `alternates(menu) == [("Copy Nimbus Link", "Copy rclone Path")]`. The alternate item has `keyEquivalentModifierMask == [.option]` and the same empty `keyEquivalent` as its primary.
  - `listMenuItemsSendTheirActionForTheClickedFile`: perform Show in Finder, Copy Path, Copy Nimbus Link and Copy rclone Path. Expect `[.revealInFinder, .copyPath, .copyNimbusLink, .copyRclonePath]`.
  - In `BrowserMenuStateTests`, `canCopyNimbusLink` follows the old `canCopyPath` expectations. `canCopyPath` is true only for one item with `isInFinder` true. Add a case for one file with `isInFinder: false`: `!canCopyPath && canCopyNimbusLink`.

- [ ] **Step 2: Run both suites and check that they fail**

- [ ] **Step 3: Implement**
  - `FileTableCoordinator.contextMenu(forRow:)`:
    - Add `Copy Path` only `if isInFinder`, then `Copy Nimbus Link`.
    - Add the rclone item right after the link item, with `isAlternate = true` and `keyEquivalentModifierMask = [.option]`. Give the local `add` a `alternate: Bool = false` parameter rather than repeating the item setup.
  - `FileContextMenu.body`: `if isInFinder { Copy Path }`, then `Button(copyNimbusLinkTitle) { onAction(.copyNimbusLink) }.modifierKeyAlternate(.option) { Button(copyRclonePathTitle) { onAction(.copyRclonePath) } }`.
  - `BrowserView` `perform`:
    - `.copyPath` → `Task { await FinderIntegration.copyFinderPath(remote: remoteName, path: file.path, bridge: fileProviderBridge) }`
    - `.copyNimbusLink` and `.copyRclonePath` call their helpers.
  - `AppCommands`, in the pasteboard group:
    - `Copy Path` keeps ⌥⌘C and `.disabled(!file.canCopyPath)`.
    - `Copy Nimbus Link` has no shortcut, `.disabled(!file.canCopyNimbusLink)`, and `.modifierKeyAlternate(.option)` with `Copy rclone Path`, disabled the same way.
  - `SearchResultsView.menu`: same as `FileContextMenu`. Copy Path only when `FinderIntegration.isShown`, using `fileProviderBridge`.
  - `FileInspector`: buttons can't have ⌥ alternates. Show `Copy Path` (only when shown in Finder) and `Copy Nimbus Link`. Leave the rclone path out of the inspector. This is plan-level: the menus still offer it.

- [ ] **Step 4: Run both suites and check that they pass, then run the whole script**

- [ ] **Step 5: Commit Tasks 2 and 3 together** with `feat: Copy Path copies the Finder path; add Copy Nimbus Link and Copy rclone Path`

### Task 4: Opening a link

**Files:**
- Modify: `Nimbus/Nimbus/Services/NotificationClickBuffer.swift`. Make it generic as `struct EarlyEventBuffer<Event>`, rename the file to match, and update `AppDelegate`'s backup-click use. Its tests are `NotificationClickBufferTests` in `Nimbus/NimbusTests/QuitGuardTests.swift`. Rename them to match.
- Modify: `Nimbus/Nimbus/AppDelegate.swift` (`handleURLEvent`, new `onNimbusLink`)
- Modify: `Nimbus/Nimbus/State/AppRouter.swift` (`Route.show`, new `present(_:)`)
- Modify: `Nimbus/Nimbus/NimbusApp.swift:281-302`
- Modify: `Nimbus/Nimbus/Views/ContentView.swift` (`handleRoute`)
- Modify: `Nimbus/Nimbus/Services/NimbusLink.swift` (`resolve`)
- Test: `Nimbus/NimbusTests/NimbusLinkTests.swift`, plus the buffer's tests

**Interfaces:**
- Consumes: `NimbusLink`, `AppRouter.Route.browse(cloud:path:select:)`, `CloudMonitor.hasLoaded`/`remotes`, `RcloneClient.item(fs:remote:)`.
- Produces:
  - `AppRouter.Route.show(NimbusLink)`.
  - `AppRouter.present(_ route: Route)`. This is the body the two `NimbusApp` closures repeat today: `DockPolicy.applyForWindow()`, `NSApp.activate()`, set `pending`, then either bring the main window forward or set `needsWindow`. Both existing closures switch to it.
  - `AppDelegate.onNimbusLink: (@MainActor (NimbusLink) -> Void)?`, buffered like `onBackupNotificationClick`.
  - `func NimbusLink.resolve(knownRemotes: Set<String>, isDirectory: (String) async throws -> Bool?) async -> AppRouter.Route?`:
    - Returns nil when `remote` isn't in `knownRemotes`.
    - `isDirectory(p)` returns true for a folder, false for a file and nil when `p` doesn't exist.
    - Walk from `path` toward the root:
      - The first existing entry, when it's the original path: a folder gives `.browse(cloud: remote, path: p)` and a file gives `.browse(cloud: remote, path: parent, select: name)`.
      - An existing ancestor gives `.browse(cloud: remote, path: ancestor)`.
      - The root `""` is never looked up and gives `.browse(cloud: remote, path: "")`.
      - If `isDirectory` throws, stop and return `.browse(cloud: remote, path: parent(of: path), select: lastComponent(of: path))`, the best guess without the daemon. A root link gives `.browse(cloud: remote, path: "")`.

- [ ] **Step 1: Write the failing tests**
  - Resolver, with a fake whose `isDirectory` answers from a dictionary and records the paths it's asked about:
    - `resolveFileSelectsItInItsFolder`: `Work:Docs/a.txt` where `Docs/a.txt` is a file gives `.browse(cloud: "Work", path: "Docs", select: "a.txt")`.
    - `resolveFolderOpensIt`: `Work:Docs` gives `.browse(cloud: "Work", path: "Docs", select: nil)`.
    - `resolveMissingItemShowsNearestFolder`: `Work:Docs/Old/a.txt`, with only `Docs` existing, gives `.browse(cloud: "Work", path: "Docs", select: nil)`. The lookups are `["Docs/Old/a.txt", "Docs/Old", "Docs"]`.
    - `resolveRootNeverLooksUp`: `Work:` gives `.browse(cloud: "Work", path: "")` with no lookups.
    - `resolveUnknownRemoteIsRefused`: the result is nil and there are no lookups.
    - `resolveLookupFailureFallsBackToParent`: when the fake throws, `Work:Docs/a.txt` gives `.browse(cloud: "Work", path: "Docs", select: "a.txt")`.
  - Buffer: the existing `NotificationClickBufferTests`, renamed and generic over `UUID?`, still pass. Add `holdsEventsUntilAHandlerArrives` for `NimbusLink`.

- [ ] **Step 2: Run the tests and check that they fail**

- [ ] **Step 3: Implement**
  - `AppDelegate.handleURLEvent`: parse the URL once. If `NimbusLink(url:)` succeeds, send it to `linkBuffer.receive(link, handler: onNimbusLink)`. Otherwise keep the existing hand-off path unchanged.
  - `NimbusApp.bootstrap`: `appDelegate.onNimbusLink = { router.present(.show($0)) }`. The backup-click and `onSend` closures also become `router.present(...)`.
  - `ContentView.handleRoute`:
    - Take `.show` only once `monitor.hasLoaded`. Use `router.take(where:)` with that condition, so an early link stays pending. Re-run `handleRoute` on `.onChange(of: monitor.hasLoaded)`.
    - Then `Task { if let route = await link.resolve(knownRemotes: Set(remotes.map(\.name)), isDirectory: { try await daemon.client.item(fs: "\(link.remote):", remote: $0)?.isDir }) { router.pending = route } }`. The existing `.browse` case does the rest.
    - The `switch` gets a `.show` case that does nothing, because it's handled in the `Task` above.

- [ ] **Step 4: Run the tests and check that they pass, then run the whole script**

- [ ] **Step 5: Commit** with `feat: open nimbus://show links in the browser`

### Task 5: Catalogs, lints and a live check

- [ ] **Step 1: Sync the string catalogs.** Run `scripts/sync-catalogs.sh build/DerivedData-tests` (the test build is a Debug build), then `scripts/sync-catalogs.sh --check build/DerivedData-tests` and `python3 scripts/lint-unlocalized.py`. Both must exit 0. Don't touch `scripts/localize/drafts.json`.

- [ ] **Step 2: Run the whole suite:** `bash .vscode/nimbus-test.sh` should end with `TEST SUCCEEDED`.

- [ ] **Step 3: Live check (controller, with the owner's dev build).** Don't use the test host for this.
  - Right-click a file in a cloud that's in Finder, and in one that isn't. Check the layout and the ⌥ swap in the list menu, the grid menu, search results and the File menu.
  - Paste each copied value into Terminal and check it: `ls "<Copy Path>"`, and `rclone lsf "<rclone path>"`.
  - Run `open "nimbus://show/<remote>:<file>"` with Nimbus running, and again with it quit. Repeat with a folder, a deleted file and an unknown remote.

- [ ] **Step 4: Commit the catalog changes** with `chore: sync string catalogs`

Then update item 57 in `/Users/mg/src/Nimbus/TODO.md`.
