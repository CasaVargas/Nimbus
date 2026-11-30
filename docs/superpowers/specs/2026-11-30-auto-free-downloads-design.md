# Free up downloaded files automatically

Date: 2026-11-30 · Status: proposed · Issue: #207

macOS evicts File Provider downloads only when the volume runs low on
space. On a large disk that rarely happens, so downloads pile up. This adds
a rule per cloud that frees downloaded files Nimbus no longer needs, using
the storage code that Settings › Storage already has
(2026-11-14-dock-idle-storage-design.md, section 3).

## Decisions (from #207)

- **Off by default.** Nimbus frees nothing unless the user turned a rule on
  for that cloud.
- **Two independent rules per cloud:**
  - age: Off, 7, 30 or 90 days unused;
  - size limit: Off, 10, 50, 100 or 250 GB.
  Both can be on. A file is freed when either rule selects it.
- **Never freed:**
  - files kept downloaded, directly or through a kept folder;
  - folders;
  - files whose last use is unknown.
- **Runs** every 30 minutes while Nimbus runs, and once on a
  background-backups launch before the quit decision, only for clouds with a
  rule on.
- **Refusals** by the system (open files, unsynced edits) count as kept. No
  error is shown.

## Last use

`MaterializedEntry` gets `lastUsed: Date?`: the later of the file's
`contentAccessDate` and `contentModificationDate`, so an edited file counts
as used. `FileProviderBridge.withDiskFacts` already reads each downloaded
file's resource values for its size. It adds these two keys to the same call,
so no extra disk pass and no download happen. When neither date can be read,
`lastUsed` stays nil and the file is never freed.

## Selection (pure)

```swift
struct AutoFreeRule: Codable, Equatable, Sendable {
    var unopenedDays: Int?     // nil: age rule off
    var limitBytes: Int64?     // nil: size rule off
}

enum AutoFree {
    static func plan(_ entries: [MaterializedEntry], pinned: Set<String>,
                     rule: AutoFreeRule, now: Date) -> [String]
}
```

1. Start from `DownloadedStorage.evictionPlan(entries, pinned:)`, which
   already leaves out folders and kept files, and drop entries with no
   `lastUsed`. Sort the rest by `lastUsed`, oldest first; the identifier
   breaks ties so the order is stable.
2. Age rule: choose every candidate unused for longer than
   `unopenedDays`.
3. Size rule: while the cloud's downloaded bytes, minus what step 2
   already chose, are over `limitBytes`, choose the next candidate in
   order.

The limit counts all of the cloud's downloads, kept files included, because
that is the number Settings › Storage shows. If kept files alone are over the
limit, every other file with a known last use is freed and the cloud stays
over it. One open question for review: should the
limit count only what can be freed instead?

## Running

`AutoFreeRunner` (`@MainActor`) gets the same `DownloadedStorageModel.Source`
as the Storage pane: domains, entries, pins, evict.

- `runOnce(rules:now:)`: for each cloud with a rule that has a Finder
  drive, it lists the downloads, computes the plan and evicts it. It logs
  freed and refused counts. A second call while one is running returns at
  once.
- `start(rules:)`: runs at launch, then every 30 minutes while Nimbus runs.
- Background-backups launch: `runOnce` runs once after the daemon connects.
  `BackgroundQuitDecision.shouldQuit` gets an `isAutoFreeBusy` input, so a
  background Nimbus doesn't quit mid-run. Eviction is local to the File
  Provider, so no rclone call is needed. A cloud whose Finder drive isn't
  registered is skipped.

Rules are stored in `AppSettings.autoFreeRules: [String: AutoFreeRule]`,
keyed by remote name and encoded as JSON under one defaults key. A rule for a
remote that no longer exists is ignored.

## UI (Settings › Storage)

Each drive row gets a menu next to "Remove Downloads", titled with the
current rule ("Keep all", "Unused 30 days", "Over 50 GB", or both):

- Free files not used for: Off · 7 days · 30 days · 90 days
- Keep downloads under: Off · 10 GB · 50 GB · 100 GB · 250 GB

The footer explains it in one sentence: files stay in the cloud and in
Finder, and download again when opened.

## Delivery

Three PRs, each with its own tests:

1. **Selection:** `AutoFreeRule`, `AutoFree.plan`, `MaterializedEntry.lastUsed`
   and its read in `withDiskFacts`. Tests:
   - off frees nothing
   - age only
   - limit only
   - both rules (union, no double count)
   - kept files and kept folders are never chosen
   - unknown last use is never chosen
   - oldest first, stable on ties
   - stop at the limit
   - kept files over the limit
   - `lastUse` picks the later date or the one present
2. **Rules and runner:**
   - `AppSettings.autoFreeRules`
   - `AutoFreeRunner` with an injected source
   - the 30-minute loop
   - the background-launch run and `shouldQuit(isAutoFreeBusy:)`

   Tests:
   - the settings round-trip
   - the runner frees only clouds with a rule
   - refusals count as kept
   - no overlapping runs
   - the quit decision waits for a run
3. **Settings:** the menu per drive. Snapshot
   fixtures for the Storage pane are updated.

## Not included

- Per-folder rules.
- Freeing on a schedule other than the 30-minute loop.
- A notification when files are freed. The Storage pane's sizes show the
  effect.
