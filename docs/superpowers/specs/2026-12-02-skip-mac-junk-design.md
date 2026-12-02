# Skip Mac junk in Finder drives (#236)

## Problem

Finder writes files that only mean something on the Mac that made them,
mostly `.DS_Store`, into every folder it shows. In a Nimbus drive those
reach `createItem` and are uploaded like any other file. One was found at
the top of a OneDrive remote (Spotlight spec, 2026-11-11).

The issue's other examples (`.Spotlight-V100`, `.Trashes`, `.fseventsd`,
`.TemporaryItems`) live only at the root of a volume. A File Provider
domain isn't a volume, so they never appear in one.

## Decisions

1. **A fixed list, not an editable one.** `.DS_Store`, `._*` (AppleDouble
   files) and `.localized`. Backups keeps its own editable list because it
   reads arbitrary folders and disks; Finder drives don't need one. An
   editor can come later if someone needs a pattern beyond Mac junk.
2. **The same for every cloud.** Nothing is stored; the list is code in
   `Shared/MacJunk.swift`.
3. **Never uploaded.** `createItem` completes with
   `NSFileProviderError(.excludedFromSync)` for a junk name, before any
   rclone call. The file stays on this Mac. Per the SDK header, the system
   calls `createItem` again whenever an excluded item's metadata changes, so
   a junk-named temporary file renamed to a real name still uploads.
4. **A rename to a junk name** completes `modifyItem` with
   `.excludedFromSync`. The system then asks the extension to delete the
   item's old remote copy, which is right: the file is now junk on this Mac.
5. **Never listed.** `SyncSnapshotStore.buildRecords`, which every listing
   goes through (enumeration, changes, the remote scanner, folder moves),
   drops junk names. A `.DS_Store` already in the cloud therefore disappears
   from the drive; Finder writes a fresh local one, which decision 3 keeps
   local.
6. **Copies already in the cloud are left alone.** Nothing is deleted
   remotely except through decision 4.

## Matching

Exact, case-sensitive name match on the item's own name: `.DS_Store`,
`.localized`, or a name that starts with `._` and has more after it. Folders
and files alike. `DS_Store.md`, `report.txt` and `._` alone are not junk.

## Tests

`MacJunkTests`: the three kinds match; near misses (`DS_Store`,
`.DS_Store.bak`, `._`, `.ds_store`, `report.txt`) don't.
