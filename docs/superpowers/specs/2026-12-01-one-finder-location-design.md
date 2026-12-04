# One Finder Location — Design

**Date:** 2026-12-01
**Status:** Draft for review on #240. The approach (route by member) was chosen on 2026-12-01; the rest is
awaiting review, and nothing is built until it's approved.
**Issue:** #240 (part A of #205, parent #197). Built in #241 to #244.
**Builds on:** #208 (`CombineUpstreams`, member routing), #189 (fixed top level), #224 / #238 (Combine Clouds), #234 / #239 (external drives).

## Why

With several clouds connected, Finder's sidebar gets one Nimbus entry per cloud. Want: an option, off by
default, for one **Nimbus** entry with a folder per cloud.

**Goals:** one entry; each cloud's Show in Finder decides whether it's a folder in it; Keep Downloaded
carries over both ways; nothing written to `rclone.conf`; one cloud's problem stays in its folder.

**Not goals:** combining clouds' contents, custom folder names, one location on an external drive.

**Failure, even if it works:** losing an edit that wasn't uploaded, Finder deleting a folder because a
list was briefly incomplete, or one offline server taking every cloud out of Finder.

## What was checked

rclone 1.76.0, a scratch daemon and config, `local` aliases plus servers that refuse connections.
Nothing touched a real cloud, the installed app or its Finder locations.

| Through `:combine,upstreams='…':` | Result |
|---|---|
| list, stat, upload, download, mkdir, move in and across members, folder move, delete, purge | works |
| quoting: spaces, comma in a folder name, doubled apostrophe, a combine as a member | works |
| mkdir at the top level | refused (404) |
| `rclone.conf` afterwards | unchanged |
| a member that isn't in `rclone.conf` | **every** call fails (500 "failed to create upstream") |
| a member whose connection is opened up front (`sftp`, server refusing) | **every** call fails, the other members' too |
| a member that connects when used (`webdav`, `s3`, server refusing) | only that member fails |
| no members | every call fails |

From the code:

- `RcloneClient.splitFs` gives no name for an fs starting with `:`. So for a connection string
  `hasFixedTopLevel` is false (the #189 protection is off) and `combineUpstreams` is nil (no share links
  or search through members).
- `FileProviderDomainReconciler` treats a registered domain whose name isn't an rclone remote as deleted,
  and removes it after 60 s.
- Both removals in `FileProviderBridge` use `NSFileProviderManager.remove(domain)`, which keeps nothing.

From an earlier check (2026-11-09): Finder writes the sidebar label itself. With **one** domain it's just
the app's name, "Nimbus", whatever the domain's display name is. With two or more, each is
"Nimbus - *display name*". The folder is `~/Library/CloudStorage/Nimbus-<display name without spaces>`.

## Approaches

1. **Connection-string combine** (#205 as written). Least routing code: rclone resolves paths. But one
   unreachable SFTP server or one deleted cloud takes every cloud out of Finder, which separate locations
   don't do today, and protection, share links and search each need new code to see into the string.
2. **Route by member** (chosen). The extension lists the top level itself, from the member list the
   app shares, and sends everything below to the member's own remote: `gdrive/a/b` is `gdrive:` + `a/b`.
   Share links and search inside combines already work this way (#208). No connection string, no quoting,
   and a cloud that's down fails only inside its folder. It costs a path-routing layer, in the same 34 or so
   lines approach 1 would have to change anyway.
3. **A combine remote written to `rclone.conf`.** Already possible with Combine Clouds (#224). It has
   approach 1's failures, and breaks "nothing is written".

**This changes #205's approach,** which had ruled out routing in Nimbus. The refused-connection result is
the reason. The maintainer chose it on 2026-12-01, and #241 and #242 are updated to match.

## Design

### Identity

- Domain identifier and store key: **`#clouds`**. `#` isn't allowed in an rclone remote name
  (`RemoteNameRules`), so it can't clash, and if it ever reached rclone as a remote it would only error.
  File Provider forbids only `/` and `:` in an identifier.
- Items are `#clouds:<remote>/<path>`; the top is `.rootContainer`. Members joining or leaving never change
  another member's identifiers. Pins, snapshots, failed uploads and folder moves use `#clouds` as their key.
- Existing domains keep their identifiers and fs exactly, so `itemSchemaVersion` doesn't change.

### Routing (extension, #242)

One pure type in `Nimbus/Shared` turns (domain, path) into (fs, path in the remote), or "top level", or
"not a member". Every place that builds `"\(remoteName):"` as an fs uses it; places that build an identifier
use the identity.

- **Top level:** listed from the members in `shared-state.json`, with fixed dates. Creating, renaming,
  moving or deleting there is refused before rclone is asked.
- **No readable member list: fail with `serverUnreachable`, never an empty listing,** which Finder would
  take as "everything was deleted". An empty list that was read is a real empty list.
- **An unknown folder** fails the same way while it's listed as leaving (below).
- **Rules for a path use the path inside the member.** A user-made combine then works as a member: its own
  top-level folders stay protected (today's check sees only the domain's first level) and its share links
  resolve through the existing one hop.
- Share links and search ask the member. A failing member doesn't fail the search.
- Moving between members is a move between two remotes, as between two rclone remotes today: copy, then
  delete. It isn't one step, so it gets a test of an interrupted move.

### Members (#241)

A cloud is a folder when it's configured, shown in Finder, and not kept on a drive (`DriveAssignments`).
The folder's name is the remote's name.

- Names that differ only in capitals: the first in sorted order is the folder, the others stay separate
  locations. Names starting with `.` stay separate, since Finder would hide them.
- **Leaving:** a cloud missing from one `listremotes` stays a member until it has been missing for
  `staleConfirmationInterval`, as separate locations do. Its folder errors meanwhile; it doesn't disappear.
- **Turning off Show in Finder** removes its folder and what's in it from this Mac. It's refused while the
  folder has edits waiting or failed uploads.

### Pins (#241)

Moved per cloud, whenever it joins or leaves the one location, so hidden clouds' pins stay where they are:

| Own location (`gdrive`) | One location (`#clouds`) |
|---|---|
| `.rootContainer` | `#clouds:gdrive` |
| `gdrive:<path>` | `#clouds:gdrive/<path>` |
| – | `.rootContainer` (all of it) → leaving: `.rootContainer` of each member |

Pins are copied before the new domain is added, and the old file is removed once the old domain is gone.
Copying twice is harmless (a union).

### Switching (#244)

In both directions:

1. **Refuse while edits are waiting,** naming the clouds: an upload the extension is running
   (`UploadsInProgress`), any failed upload (`UploadFailureStore`), any item in the domain's pending set
   (`enumeratorForPendingItems`), or a pending set that can't be read or is capped (`isMaximumSizeReached`).
   Offer Try Again. The pending set alone isn't enough (#269): it leaves out a new file until the provider
   knows it, and the system's other signals don't work from the app (`waitForChanges(below:)` fails with
   an XPC error; `globalProgress(for: .uploading)` read finished during a 300 MB upload).
2. Say that downloaded files are fetched again and Keep Downloaded carries over. Ask.
3. Copy pins, then add the new domain(s). If an add fails, undo what was added and keep the old mode.
4. Save the mode.
5. Remove the old domains with **`.preserveDirtyUserData`**, because an edit can land after step 1 and the
   pending set refreshes with a delay. If macOS returns a location and the folder there holds something,
   show it: "Changes that weren't uploaded were kept in …". (macOS returns a location even when it kept
   nothing, and makes no folder there.)
6. Ask the new domains for their kept files at once and twice more within a minute (#269). Each new
   domain's first working-set listing includes kept items its snapshots don't reach, with the folders above
   them: without that the system doesn't know a kept file in a folder the new location never listed, and
   neither the keep-downloaded policy nor `requestDownloadForItem` does anything for it.

A crash between steps leaves the saved mode and extra domains. Each reconcile works out the wanted domains
from the mode and continues at step 5, with the same checks.

**Reconciler:** `#clouds` isn't a remote: it's left out of the registered, known and stale sets, and is
never removed by the 60 s rule. Going back to an older Nimbus doesn't know that and would remove the
location, waiting edits included. The release notes say to turn the option off first.

### External drives

The one location is on this Mac. Clouds already kept on a drive stay separate and say so in their row.
While Settings › Storage › Location is a drive, the option is off and disabled, with the reason; while the
option is on, choosing a drive is disabled the same way.

### Setting and names

- **Settings › General › Finder**, under Show new clouds in Finder: "Combine clouds into one Finder
  location", off.
- Display name **"All Clouds"**, not localized, so the folder's path never changes. The sidebar reads
  "Nimbus", or "Nimbus - All Clouds" beside a cloud on a drive. Not "Clouds": that's the Combine Clouds
  sheet's default name, and both domains exist during a switch, where `add` fails if the folder is there.
  If a remote already shows as "All Clouds" (ignoring capitals and spaces), "All Clouds 2".

### App (#243)

One resolver from (remote, path) to (domain, path in it), used by `urlForItem`, download state and
eviction, Keep Downloaded, Quick Look, search results, Shortcuts, Settings › Storage, Show in Finder state,
onboarding and failed uploads. `activeDomains` becomes "clouds in Finder", members included. The
materialized cache is keyed by domain and file name only, so in the one location it has to become
member-aware: two clouds often hold a file with the same name.

## Not verified

- An **empty or very short display name** wasn't tried: it needs a signed build that adds a domain to this
  Mac's Finder, and the label rule above makes it unnecessary.
- `#` in a domain identifier is allowed by the header, not tried. First thing to check in #242.
- ~~How `.preserveDirtyUserData` behaves, and how soon the pending set shows an edit.~~ Checked with signed
  builds in #244 and #269: an upload cut off by the switch is kept in a folder beside the location (and is
  not in the cloud); the pending set never listed a new file being uploaded.
- Moves and uploads were tried on local aliases, not on a real cloud.

## Tests

- **#241:** membership (hidden, on a drive, capitals, dot names, briefly missing); pins both ways, root pins,
  hidden clouds, copying twice.
- **#242:** routing for existing domains is unchanged; top level, member root, nested path, unknown member;
  unreadable list isn't an empty one; rules use the member's path; a failing member leaves the others alone.
- **#243:** existing lookups unchanged; members resolve; same file name in two members.
- **#244:** option off leaves the planned domains unchanged; on plans one; `#clouds` is never stale; refusal
  rules; each crash point converges; no config calls.
