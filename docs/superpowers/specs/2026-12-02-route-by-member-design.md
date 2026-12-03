# Route Combine Folders to Their Own Cloud: Design

**Date:** 2026-12-02
**Status:** Draft for the first PR of #242 (part C of #205). The approach was chosen with the user on 2026-12-02.
**Builds on:** `2026-12-01-one-finder-location-design.md` (section "Routing (extension, #242)"), #208 (`CombineUpstreams`,
member routing for share links and search), #189 (fixed top level), #224 / #238 (Combine Clouds).

## Why

A combine's Finder location goes through rclone's `combine` backend. rclone creates every member when it creates the
combine, and fails if any one fails. So with rclone 1.76 these each make **every** folder of the location fail, not just
their own:

- a member whose remote was deleted from the config;
- an SFTP server that's away (an 11 s connect timeout on every call, because rclone doesn't cache the failure);
- a Google Drive or OneDrive whose sign-in expired (their setup calls the API).

Measured in `.plans/nested-finder-spike.done.md` R3, and accepted by the maintainer in #205 and #242. The user's goal
is to make combines work well in Nimbus instead of routing around them: a broken member should break only its own
folder.

**Goals**

- A combine's Finder location keeps working when one member is broken. Only that folder fails, with that member's
  error.
- Every extension call for a path inside a member goes straight to the member's own remote, so it uses that cloud's
  own features: share links, hashes, server-side copy.
- The same routing serves `#clouds` in the second PR. That PR only adds a member source.
- The routing for user combines can be switched off at one point. Once rclone ships `allow_unavailable`
  (rclone/rclone#10526), Nimbus may choose to rely on rclone instead.

**Non-goals**

- `#clouds` itself (the second PR, after #241).
- The app side: the browser, transfers, backups, network volumes. They keep using rclone's combine.
- Changing identifiers, pins, snapshots or failed uploads. Item identifiers stay `"<remote>:<path>"`.

**Anti-goals: failures even if it works**

- An empty listing where Nimbus couldn't read the members. Finder takes that as "everything was deleted".
- A write landing in a different cloud than the folder shows.
- Any change in behavior for clouds that aren't combines.

## Approaches

1. **A domain client in the extension, on a pure router (chosen).** A pure `MemberRouter` in `Nimbus/Shared` maps a
   domain path to a route. A small `DomainFS` in the extension wraps `RcloneClient` with domain-relative calls, routes
   each one, and maps result paths back in one place. Call sites change from `rclone.x(fs: "\(remoteName):", remote:
   p)` to `domainFS.x(p)`. This matches the merged spec, leaves the app untouched, and gives one bypass point.
2. **Rewriting inside RcloneKit.** Rewrite `fs`/`remote` at the request choke point, and the paths in list and stat
   results and job results on the way back. Fewest call-site changes, but it's hidden behavior in a general library,
   it would also change the app, and it departs from the spec. Rejected.
3. **The router at each call site, without a wrapper.** The same as 1, but each of ~50 sites maps results back itself.
   One missed mapping gives wrong identifiers without any error. Rejected.

The user chose 1 after asking which approach would be easiest to bypass or remove once rclone has the fix. 1 keeps
`DomainFS`, which `#clouds` needs anyway, and puts the "route this combine?" decision in one function.

## Design

### Member source (decided)

The app already publishes each combine's members in `capabilities.json` (`CloudCapabilities.Entry.memberRemotes`:
folder → remote name). It's rewritten by `CloudMonitor.recordCapabilities` on every refresh: after the app's own
config writes (`.nimbusRemotesChanged`), every 10 minutes, and when a drive mounts.

- Add `memberTargets: [String: String]?` to `Entry`: folder → the member's full target exactly as configured
  (`gdrive:Work`, `/Volumes/x/dir`, `:s3,provider=AWS:bucket`, `inner:`). It's set for every member, including local
  and on-the-fly targets. `memberRemotes` stays as it is, because share links and the app's intent use it.
- The extension never asks rclone for a combine's config.
- **No entry, or `memberTargets == nil`** (an older capabilities file, or a combine the app hasn't seen yet): the
  combine is routed as a whole, exactly as today.
- **Freshness:** Nimbus's own edits reach the extension at once. An edit made outside Nimbus reaches it at the next
  app refresh, within 10 minutes. Until then, a folder repointed to another cloud still routes to the old target.
  Accepted.

### Routing (pure, `Nimbus/Shared/MemberRouter.swift`)

`MemberRouter(remoteName:, entries:)` (entries = the capabilities snapshot) with `route(path) -> Route`:

- `.whole(fs: "<remote>:", remote: path)`: not a combine, or no published targets. This is today's behavior.
- `.root`: `path == ""` on a routed combine.
- `.topLevel(folder:)`: a top-level folder of a routed combine (`path == "docs"`). Known folders only.
- `.member(fs: target, remote: rest, prefix: "docs")`: `"docs/a/b"` → fs `gdrive:Work`, remote `a/b`. Results map
  back by putting `"docs/"` in front of the path rclone returns relative to that fs.
- `.unknownFolder`: a first path component that isn't a member. It fails as `noSuchItem`.

**Nested combines:** if a member's target is itself a combine with published targets (target `inner:` or
`inner:sub/...`), the router resolves through it, up to 4 hops. Each hop extends the prefix, and a path at an inner
combine's top level is `.topLevel` too, so it's protected the same way. Past 4 hops, or on a cycle, the target is
routed as a whole member. That's the same as today, and safe.

**Bypass point:** `MemberRouter.routesMembers(of:entries:)` is the single function that decides whether a combine is
routed. Today it returns true whenever `memberTargets` is present. Later it can also consult "rclone has
`allow_unavailable`".

### Extension (`Nimbus/FileProviderExtension/DomainFS.swift`)

`struct DomainFS { rclone, remoteName, router }`, built per call from the current capabilities snapshot. It has a
domain-relative method for each RcloneKit call the extension makes:

- list, item (stat), download, upload / copy-in, copy, file move, folder move, purge, delete, mkdir, search, public
  link;
- each method routes the path, calls RcloneKit, and maps every returned `FileItem.path` back to the domain path.

Behavior by route:

- **`.root` listing:** built from the member folders, with fixed dates (as `FixedTopLevelPolicy` stores them today).
  No rclone call.
- **`.topLevel` stat:** a folder item from the member list. No rclone call.
- **Writes at `.root` / `.topLevel`** (create, rename, move, delete, trash): refused with the existing fixed-top-level
  refusal, before any rclone call. This replaces the `rclone.hasFixedTopLevel(fs:)` config lookup for routed combines.
  For `.whole` combines, the lookup stays as it is.
- **Moves within one member:** as today, on the member's fs.
- **Moves between members:** files use `operations/movefile` with different `srcFs`/`dstFs`. Folders use `sync/move`
  with `srcFs: "<targetA>/<rest>"` and `dstFs: "<targetB>/<rest>"`. These worked in the spike (R6). The existing
  resume logic (`PendingFolderMoveStore`, `alreadyMoved`) works on domain paths, so it doesn't change. This needs a
  test of an interrupted move between members.
- **Search:** each member is searched on its own fs, as #208 does today. A failing member doesn't fail the search.
- **Share links:** these route to the member directly, which replaces `publicLinkLocation`'s one-hop config lookup for
  routed combines.
- **Download URL** (`--rc-serve`): the member target is the fs.

Identifiers, `PinStore`, `UploadFailureStore`, `SyncSnapshotStore`, `PendingFolderMoveStore` and working-set
enumeration all keep using domain paths and don't change.

### Errors (decided with the user)

`mapToFileProviderError` turns a 403 into `.notAuthenticated` and most failures into `.serverUnreachable`. Those are
errors File Provider treats as resolvable. macOS may pause the **whole domain** on them until
`signalErrorResolved` is called, and Nimbus never calls it. For a combine, that would let one broken member hold up
every folder again.

1. **Check first.** The plan's first step is a signed-dev-build check, like the #205 spike: a combine of two local
   folders and one broken member, with routing in place. Does an error from the broken folder pause listing,
   opening or writing in the healthy folders?
2. **If it does:** errors from a `.member` route on a routed combine go to macOS as a non-resolvable error for that
   folder's items (a plain `NSError` carrying the `UserFacingError` text), not as `.notAuthenticated` or
   `.serverUnreachable`. Then only that folder fails. The app still shows the member's sign-in state, as it does
   today. There's no Finder "Sign in" banner for the combine location. `.whole` routes and non-combine domains keep
   today's mapping.
3. **If it doesn't:** the mapping stays as it is.

`AppWaker.connectionFailed` stays as it is: a broken member wakes the app the way a broken cloud does today.

## Tests

- **`MemberRouter`, pure:**
  - whole, root, top level, member and nested path;
  - subpath targets, and local and on-the-fly targets;
  - unknown folder;
  - nested combine, the hop limit and cycles;
  - no published targets, giving `.whole`;
  - non-combines unchanged.
- **`DomainFS` with a fake client:**
  - every method's request rewriting and result path mapping;
  - root and top-level answered without rclone;
  - top-level writes refused;
  - a move between members as two remotes, and an interrupted one resuming.
- **Capabilities:** `memberTargets` written by `recordCapabilities` and decoded with and without the key.
- **Unchanged:** the existing extension tests pass, so non-combine domains behave exactly as before.
- **Live check (manual, signed dev build):** a combine of two local folders and one broken member (missing remote).
  The healthy folders list, open and accept writes, and only the broken folder errors. Compare with main, where the
  whole location fails.

## Calls made in the design (not asked)

- **Nested combines: refusal only.** Writes at an inner combine's top level are refused, but Finder may still offer
  Rename and Delete there. Changing the item capabilities (`Item.swift`'s `isTopLevel`, the metadata markers) and
  share links past one hop (`CloudCapabilities.canShare`) is a follow-up. Nested combines are rare, and the follow-up
  would make Finder re-read items people already have.
- **A folder dropped from a combine disappears at the next scan, as it does today.** Removing a cloud in Nimbus
  already warns about edits that weren't uploaded (#238). The "leaving" grace period in the one-location spec is for
  `#clouds` only, where clouds leave because of a setting.

## Left to the builder

- Method names and signatures on `DomainFS`.
- How `DomainFS` is threaded through `Extension`, `Enumerator`, `ContentTransfer`, `SearchSupport`,
  `ShareLinkAction` and `ThumbnailProvider`.
- Which existing helper stores the fixed top-level dates for the synthesized root listing.
