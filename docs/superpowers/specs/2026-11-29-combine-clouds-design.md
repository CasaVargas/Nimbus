# Combine Clouds — Design

**Date:** 2026-11-29
**Status:** Draft for review on #204.
**Issue:** #204 (part 2 of #197)
**Builds on:** #68 (New Encrypted Folder), #201 (`CloudTopology`), #208 (`CombineUpstreams` in
RcloneKit, combine-aware Finder), #189 (fixed top level for combines).

## Why

An rclone `combine` remote shows several clouds (or folders in them) as top-level folders of one place.
Nimbus handles combines well since #201 and #208, but making one still means rclone's raw config form
and typing `upstreams` by hand, with rclone's quoting rules (`"my docs=My Drive:a b" s3=s3:bucket`).
Want: pick the clouds, name the folders, done, like New Encrypted Folder.

## Scope (from #204)

1. **Which clouds can be picked:** any configured cloud, Encrypted Folders included, but not a
   `combine` or `union` (no nesting). Folders on this Mac are out for this version.
2. **Subfolder:** optional per cloud; the default is the cloud's root.
3. **Folder name:** defaults to the cloud's name; non-empty, no `/`, unique within the combine (what
   `CombineUpstreams.parse` enforces). The combine's own name follows `isValidRemoteName`.
4. **Editing:** an existing combine reopens the sheet when every upstream is a plain `cloud:` or
   `cloud:subfolder`; anything else (inline options, a local path) uses the raw config form.
5. **Hiding the member clouds' own Finder locations:** a checkbox, off by default (now a switch per
   cloud, below).
6. **Entry points:** as for New Encrypted Folder: the context menu of the sidebar's Add Cloud row and
   a chip in the provider picker.

## Where the scope needed a detail or didn't quite hold up

Checked against rclone 1.76 (source, and a scratch config reloaded from disk) and the code on main:

- **"Folders on this Mac" means the This Mac… picker.** Configured clouds of any type are offered,
  including a `local` remote or an alias to a Mac folder someone set up themselves.
- **More rules for folder names.** Trimmed, non-empty, at most 255 bytes, unique **ignoring case**,
  not starting with `.`, and none of `` / = : " ` `` or line breaks. Why:
  - rclone splits each upstream at its first `=`, and refuses an upstream starting with
    `<combine name>:` ("can't point combine remote at itself") and any config value with a line
    break.
  - rclone.conf's own quoting (goconfig) mangles a value that has a backtick but no `"`, and can't
    load one starting with `"""`. That happens when the first folder name starts with `"`, and then
    the whole rclone.conf stops loading. `"` and `` ` `` are simply left out of folder names.
  - The Mac's disk is case-insensitive, so `Docs` and `docs` would collide in Finder, where the
    combine's top level can't be renamed (#189). Names starting with `.` are hidden in Finder.
- **No nesting also covers wrappers.** An `alias` or Encrypted Folder that leads to a combine or
  union anywhere in its chain (`alias` to `clouds:`, crypt over `clouds:gdrive/Vault`) is left out of
  the list too, and so is the combine being edited.
- **The same cloud twice.** Picking a cloud twice with different subfolders (`gdrive:Work`,
  `gdrive:Personal`) is allowed and useful, so the default folder name is the cloud's name at its root
  and the subfolder's last component otherwise, with disallowed characters replaced (as the
  encrypted-folder default does), falling back to the cloud's name, and ` 2`, ` 3`… added when taken.
- **A missing subfolder is created; a file is refused.** rclone opens every upstream when it opens
  the combine, and one that's a file fails the whole combine ("can't combine files yet"). A missing
  one only shows as a folder that can't be listed, so, as New Encrypted Folder does, it's created.
- **Renaming a combine** isn't offered when editing: rclone has no rename over the RC API, and
  create + delete would make a new Finder location and lose its downloads and pins.
- **At least one member.** rclone accepts an empty `upstreams`, but the combine then fails on every
  call ("combine can't point to an empty upstream"). To get rid of a combine, remove it like any cloud.
- **A switch per cloud instead of a checkbox.** A cloud's own Finder location is one setting, shared
  by every combine it's in and by its Show in Finder switch elsewhere, so a "hide" checkbox in one
  combine's sheet would read as unticked in another's. The sheet shows each picked cloud's own
  location as a switch with its current state instead. Turning one off removes everything of that
  cloud on this Mac, downloaded copies and edits not yet uploaded alike (it unregisters the domain,
  as the Show in Finder switch does), and it's the whole cloud, not just the folder in the combine.
  So turning off is refused while the cloud has failed uploads (`UploadFailureStore`) or while the
  combine itself won't be in Finder, and the warning names what leaves Finder. Keep Downloaded
  settings don't carry over into the combine. The combine gets a switch in the same section, so
  whether it's in Finder is decided right there, not only by "Show new clouds in Finder".
- **Editing member folders in Finder's eyes.** Finder knows items by `<combine>:<folder>/…`, so:
  - renaming or removing a member folder removes its downloaded copies and changes not yet
    uploaded from this Mac (like hiding). When the folder has failed uploads, Save first asks to
    discard them, naming the files, and discards them once the write succeeds (a missing cloud's
    uploads can never land, so this is also the way out for its row);
  - in one save, a folder name that existed before either keeps its target or goes away; it can't
    point at a different target (re-pointing in place, swapping two names, or chaining renames).
    Finder would otherwise take the new target's files for the old ones, and a pending upload could
    land in the wrong cloud. Removing it, saving, then adding the new one does it cleanly. Names are
    compared ignoring case here too (`work` with a new target is refused while `Work` existed; a
    case-only rename of the same target is fine).
- **Removing a cloud a combine uses** wasn't in #204's list but came up in #197: it leaves the
  combine broken. It gets its own section and its own PR after the sheet.

## Sheet

`CombineCloudsSheet`, "Combine Clouds" (edit: "Edit *name*"), the structure of `EncryptedFolderSheet`:

- Lead line: "Shows several clouds as folders of one place, in Nimbus and in Finder."
- **Clouds:** member rows, each with a `LocationPicker` (`.stacked`) for cloud + optional subfolder,
  given only the allowed clouds and a new `allowsThisMac: Bool = true` parameter set to false; a
  **Folder name** field with its problem footer; and a remove button. The name follows the pick until
  edited. Picking a different cloud or subfolder on a saved row replaces that member: the row becomes
  a new member (its name follows the new pick) and the old one is removed, so the one-save rule only
  applies if the old name is typed back in. Then the footer says: "The folder "*Work*" was used for
  *gdrive* until now. Use a different name, or remove it and save first." "Add Cloud" appends a
  row.
- In edit mode, a member whose cloud no longer exists (e.g. deleted in Terminal) shows as "Missing
  cloud: *name*", "Remove this cloud before saving"; it blocks Save, so the sheet never writes a
  combine rclone can't open and never drops a member unseen. A note under the list: "Renaming or
  removing a folder removes its downloaded files, and changes not yet uploaded, from this Mac."
- **Name** (create only; read-only in edit): default "Clouds", then "Clouds 2"…; collision and
  `isValidRemoteName` footer as in the encrypted-folder sheet. A name that differs from an existing
  cloud's only in capitals is refused too (both would be Finder locations on a case-insensitive disk),
  here and in New Encrypted Folder, and the name is checked against rclone again just before Create.
- **Show in Finder:** a section of switches, each labelled with a name and showing whether it has a
  Finder location now (`FinderIntegration.isShown`): first the combine itself (highlighted with its
  icon and "This combine"; create: starts as "Show new clouds in Finder"; edit: its current state),
  then under an "Also shown separately" subheading each picked cloud, with its logo. Changes apply on
  Create/Save. Turning a cloud off shows: "*gdrive* then appears only inside *Clouds*. Its downloaded
  files, and changes not yet uploaded, are removed from this Mac; set Keep Downloaded again in the
  combine. Nothing changes in the cloud." and, for a cloud picked only at a subfolder, "The rest of
  *gdrive* leaves Finder too." A cloud's switch can't be turned off while it has failed uploads, or
  while the combine's switch is off (it would leave Finder entirely), with a note saying why; turning
  the combine's switch off turns back on any cloud switched off in this sheet. Turning the combine's
  switch off in edit mode warns that its downloaded files and changes not yet uploaded are removed
  from this Mac. Turning a switch on shows that location again.
- **Create** / **Save**, enabled when there's at least one member, every row is valid and (create) the
  name is valid; in edit mode when the members or a Finder switch differ from the saved state.
  Targets are compared without a trailing `/`. Failures as in the encrypted-folder sheet, keeping
  what was typed.
- **Before writing**, the setup re-reads the cloud list and refuses if a picked cloud has gone (rclone
  doesn't check upstream names) or, on create, if the name is now taken (`config/create` replaces an
  existing remote of that name, credentials included). For each new or changed member it lists the
  target (`listFiles(fs: target)`, as `EncryptedFolderSetup.entries(of:)` does): a file is refused,
  "directory not found" is created with `mkdir`. The sheet shows "Checking folders…" meanwhile (a
  large folder takes a moment to list; rclone has no cheaper check).
- **After writing**, the cloud list is reloaded with a load that starts after the write: today's
  `CloudMonitor.refresh()` would join a run already in flight, whose list predates it. The new load
  returns once the list is read and capabilities are recorded (so `capabilities.json` has the
  combine's fixed top level before Finder sees it, #189); probing every cloud's status carries on in
  the background, so one slow cloud doesn't hold the sheet. On save this also makes the combine's
  Finder location re-list, so member folders and pins show at once.
- **On create:** write, reload, the Finder step of Add Cloud for the combine (`NewRemoteIntegration`,
  following the combine's switch),
  then apply the Finder switches: clouds turned on are shown; clouds turned off are hidden, but only
  if the combine's location was added. **On save:** write; update pins and drop discarded
  upload-failure markers (below; after the write, so a failed write leaves them as they were);
  reload; apply the Finder switches. When only a switch changed, nothing is written and only that
  step runs. The sheet stays busy ("Updating Finder…", Cancel disabled) until these steps finish.
- **Finder failures:** adding or showing the combine, showing clouds and hiding clouds are tracked
  separately and shown with `FinderIntegrationWarning`. Its Retry first brings the combine's location
  back if that failed, then shows, then hides (hides wait until the combine is in Finder); the combine
  is already saved and in the sidebar either way.
- **"Edit Raw Settings…"** in edit mode closes this sheet and opens `EditRemoteSheet` through a
  callback to the presenter, not a sheet on top of it.
- **No eligible clouds:** the entry points are hidden (chip) or disabled (menu item), e.g. during
  onboarding.
- A combine mounted as a network drive (`rclone serve nfs`, its own process) sees edits after it's
  remounted.

### Keep Downloaded and member folders

Pins are stored per Finder identifier (`"<combine>:<folder>/…"`, `PinStore`). On save, a member
renamed with the same target (compared without a trailing `/`) carries its pins to the new name
(`PinStore.moved`); a member removed, or given a different target under a new name, has them
removed, so nothing is inherited by whatever takes the name later. Upload-failure markers are never
moved: after a rename the files are the cloud's copies, not the failed edits, which were discarded
(above).

## Writing `upstreams`

New `CombineUpstreams.format(_:)` in RcloneKit, the inverse of `parse`: `folder=target` tokens joined
by one space. A token is quoted as a whole, with `"` doubled inside, when it contains a space, `"`,
`` ` ``, `\r` or `\n`, or starts or ends with whitespace. That's Go `encoding/csv`'s rule (what rclone
reads `upstreams` with), plus the backtick and trailing whitespace, so that rclone.conf's own quoting
(which also trims values) keeps the value intact.

Targets are `"<cloud>:<subfolder>"`, with a trailing `/` removed (except from a bare `/`) and a
leading `/` kept (for SFTP, FTP and local clouds, `/`, `/srv/data` and `srv/data` are all different
folders). A typed subfolder can't contain a line break. A member the user didn't change is written
back exactly as it was read.

Verified on rclone 1.76 with a scratch config, reloaded from disk after each write (2026-11-29):
`"my docs=/x/a b" plain=/x/c` lists as `my docs` and `plain`; a target with a backtick round-trips
only when its token is quoted; a value starting with `"""` makes rclone.conf fail to load; an
unquoted trailing non-breaking space is dropped; `config/update` takes effect in a running `rcd` at
once (its fs cache entry is cleared); an empty value is accepted but every call then fails.

### rclone calls

```text
config/listremotes                                         (before writing: clouds gone, name taken)
operations/list   fs=<target> remote=""                    (each new or changed member)
operations/mkdir  fs=<target> remote=""                    (only when "directory not found")
config/create     name=<name> type=combine parameters={upstreams: <format(members)>}
                  opt={nonInteractive: true}
config/update     name=<name> parameters={upstreams: <format(members)>}         (edit)
```

## Which clouds can be members

`CloudTopology.reachesMultiUpstream(_:in:)` (new, cycle-safe): true when the remote is a `combine` or
`union`, or a wrapper (`alias`, `crypt`, `chunker`, `compress`, `hasher`, `cache`) whose target, at
its root or a subfolder, leads to one. `CombineClouds.allowedMembers(in:excluding:)` is every
configured remote for which that's false, minus the combine being edited.

## When is a combine editable in the sheet

`CombineClouds.editableMembers(of:in:)` (pure) returns the members when:

- `type == "combine"`, `upstreams` is non-empty, and `parse` kept every token
  (`splitSpaceSepList(raw).count == parse(raw).count`), so nothing malformed or duplicated is dropped
  on save;
- every target has a plain remote name (`CloudTopology.plainRemoteName(ofTarget:)`: no inline
  options, not on-the-fly, not a local path), and that remote is in
  `allowedMembers(in:excluding: remote.name)` or isn't configured at all (a missing cloud);
- every folder name passes the rules above (otherwise the sheet couldn't save it unchanged).

Otherwise nil, and Edit opens `EditRemoteSheet` as today.

## Removing a cloud that a combine uses (follow-up PR)

Today deleting `files` while `clouds` still lists `files=files:` leaves `clouds` broken ("didn't find
section in config file") once rclone's cache drops it.

- When no combine uses the cloud, the confirmation stays the short system dialog, titled "Remove
  *cloud* from Nimbus?" in both places (the sidebar and the cloud's Settings tab).
- When combines use it, a small sheet replaces the dialog: the same reassurance under the title, then
  one row per combine with its icon, a badge and one line, most serious first:
  - **Removed:** "It has no other clouds, so it's removed too, with its Finder location."
  - **Updated:** "Its “*folder*” folder, with any downloaded files, is removed. Its other clouds
    stay." (several folders are listed together)
  - **Needs editing** (a combine the sheet can't edit): "Nimbus can't edit this combine, so it's
    left as is and stops working until you edit it."
  If a combine is removed too, the title says so: "Remove *cloud* and 1 combine?".
- Changes not yet uploaded that removing discards (in the cloud's own Finder location, or in its
  folder in a combine) are counted: a warning at the top of the sheet, or a line in the dialog, and
  a count on each affected combine's row. The Remove button then reads "Discard & Remove".
- Before presenting, Nimbus checks whether the cloud or any combine being removed waits for an
  external drive (`FileProviderBridge.waitingCloud`; updated combines keep their Finder location).
  In the dialog, the cloud's drive warning joins the reassurance (`WaitingCloud.removalMessage`),
  followed by any failed-uploads line. In the sheet, each waiting cloud gets a callout above the
  combine list, after any failed-uploads summary (the cloud first, then removed combines in row
  order). A drive warning alone leaves the button reading "Remove".
- While a removal runs, Remove is unavailable in both places; the sheet stays open with "Removing…"
  and closes when it's done, or shows the error.
- On Remove: each editable combine that uses it is updated without it (pins and upload-failure
  markers removed as above), a combine left empty is removed like any cloud, then the cloud itself.
  If a combine update or removal fails, Nimbus stops before deleting the cloud and shows the error.
- The plan is a pure `CombineClouds.removalPlan(removing:in:)`, tested on its own.
- Both delete paths use `CloudMonitor.remove`, which reports failures instead of swallowing them; the
  Volume page's Settings tab, which calls `RemotesViewModel.deleteRemote` directly today, moves to it.
- Aliases and Encrypted Folders over the deleted cloud are out of scope (they break the same way
  today).

## Code

PR 1, the sheet (#204):

- RcloneKit `CombineUpstreams.swift`: `format(_:)`.
- `Utilities/CloudTopology.swift`: `reachesMultiUpstream(_:in:)`.
- `Utilities/CombineClouds.swift` (pure): `allowedMembers`, `editableMembers`, default folder names,
  folder-name rules, the one-save rule for existing names.
- `ViewModels/CombineCloudsSetup.swift`: `@Observable @MainActor`; members, validation, dirty check,
  create/save behind a small protocol so tests fake rclone.
- `CloudMonitor`: a list reload that starts after the caller's write and doesn't wait for probes.
- `EncryptedFolderSetup.isValidRemoteName` moves to a shared `RemoteNameRules`.
- `Views/Remotes/CombineCloudsSheet.swift`; `LocationPicker` gains `allowsThisMac`.
- Entry points: "Combine Clouds…" in the Add Cloud row's context menu (`RemotesSidebarSection`) and an
  `onCombineClouds` chip in `ProviderPicker`; `AddRemoteSheet` reads `CloudMonitor` for the full remote
  list. Edit in `RemotesSidebarSection` and `VolumeView` opens the sheet when `editableMembers` isn't
  nil. The raw combine provider stays in the picker.

PR 2, removal cleanup: `CombineClouds.removalPlan`; `CloudMonitor.remove` applies it and throws;
one confirmation (dialog or sheet) shared by `RemotesSidebarSection` and `VolumeSettingsTab`, which
switches to `CloudMonitor.remove`.

## Tests

- RcloneKit: `format` round-trips through `parse` (spaces, `"`, backtick, leading and trailing
  whitespace, `=` in a target, subfolders with and without a leading `/`); exact output for the
  quoting cases; for folder names the rules allow, no output starts with `"""`, and any output with a
  backtick contains a `"`.
- `CloudTopology.reachesMultiUpstream`: combine, union, alias to a combine root and to a subfolder,
  crypt over a combine, chains, cycles, plain clouds and Encrypted Folders over plain clouds.
- `CombineClouds`: allowed members; editable or not (inline options, local path, on-the-fly, nested
  combine, malformed or duplicate token, empty `upstreams`, a folder name the rules refuse; a missing
  cloud still editable); folder-name rules (each case above, case-insensitive duplicates); default
  folder names; the one-save rule (re-point in place, swap, chain, and a case-variant name with a
  new target refused; rename to a new name, a case-only rename and remove allowed).
- `CombineCloudsSetup` with a fake client: create writes the formatted `upstreams`; save sends only
  `upstreams`, writes unchanged members back as read, and is enabled by changed members or a
  changed Finder switch; a re-picked saved row becomes a new member; at least one member; a
  missing-cloud row blocks Save; a cloud gone, a name taken, or a subfolder that's a file is refused
  before writing, and a missing one is created; renaming or removing a folder with failed uploads
  asks to discard them first; Finder switches can't turn off a cloud with failed uploads or when the
  combine won't be in Finder, and hides are skipped when the combine's Finder add failed (tested in a
  type outside the view); errors keep the form.
- Pins for renamed and removed member folders.
- Opt-in live test (real rclone, like `EncryptedFolderLiveTests`): create a combine over scratch local
  folders, including names with spaces and a backtick, reload the config, list it.
- PR 2: `removalPlan`, the confirmation's rows, order, counts, title and button, and
  `CloudMonitor.remove` stopping on a failed combine update; snapshots of the sheet.
- Snapshot of the sheet (empty, two members, a missing member in edit mode), as
  `GuidedAddRemoteSnapshotTests`.

## Not in this version

- Folders on this Mac picked in the sheet; `union` (merged trees) in the sheet.
- Renaming a combine; reordering members (order in `upstreams` doesn't change what Finder shows).
- Combines inside combines.
- Keeping unsynced edits when a cloud leaves Finder (`NSFileProviderManager`'s
  `remove(_:mode:)` with `.preserveDirtyUserData`). It would change the Show in Finder switch
  too, so it's a separate issue.
- The one-Finder-location option (#205).
