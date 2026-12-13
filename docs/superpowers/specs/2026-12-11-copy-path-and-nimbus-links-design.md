# Copy Path and Nimbus links

Status: approved approach, short design (small change).

## Why

Copy Path copies the rclone path (`gdrive:foo/bar.txt`). Few people can use
that. What people mostly do with a copied path is paste it into a note to
themselves or into Terminal. A note needs something that leads back to the
item, and Terminal needs a real filesystem path.

## Goals

- **Copy Path** copies the item's filesystem path when its cloud is shown in
  Finder: the File Provider location under `~/Library/CloudStorage/…`.
- **Copy Nimbus Link** copies a link that, when clicked, shows the item in
  Nimbus's browser. It works whether or not the cloud is in Finder.
- **Copy rclone Path** keeps today's `remote:path` text for people who use the
  rclone CLI.

## Non-goals

- Provider web links (such as a Google Doc's `docs.google.com` address) or
  public share links. A Drive-only "Copy Google Docs Link" could come later as
  a separate item.
- Links that work on another Mac. A Nimbus link names a local remote, so it
  only works where a remote of that name exists.

## Anti-goals

- One command whose output changes with Finder state. Each title always says
  exactly what it copies.
- A link that does anything to the file. Any web page or app can open a
  `nimbus://` URL, so a link can only navigate and select. It never
  downloads, opens or runs the file.

## Approaches considered

- **A. One menu item with two alternates**: Copy Path, ⌥ Copy Nimbus Link,
  ⌥⇧ Copy rclone Path. It keeps the menu to one line. But two of the three
  commands are hidden, and ⌥ means different things depending on Finder state.
- **B. The two paths paired, the link on its own line.** ⌥ always means "the
  rclone version", and only one thing is ever behind it. But that alternate
  moves from Copy Path to Copy Nimbus Link when the cloud leaves Finder.
- **C. rclone path behind the link, always (chosen).** Like B, but Copy rclone
  Path is always the ⌥ alternate of Copy Nimbus Link. The menu has the same
  shape in both states, and Copy Path simply appears or not, like Show in
  Finder. It pairs the two Finder-independent ways of naming the item. It costs
  one more menu line when the cloud is in Finder.

## Menu (owner's decision: C)

```
Cloud shown in Finder:  Copy Path
                        Copy Nimbus Link   ⌥ Copy rclone Path
Cloud not in Finder:    Copy Nimbus Link   ⌥ Copy rclone Path
```

This applies wherever Copy Path is offered today, all through
`FinderIntegration`: the browser's context menu (`FileContextMenu` and the
table's `NSMenu` in `FileTableCoordinator`), the File menu (`AppCommands`),
search results (`SearchResultsView`) and the inspector (`FileInspector`).
"In Finder" is the same condition that shows Show in Finder today. The `NSMenu`
alternates use `isAlternate` with `keyEquivalentModifierMask = .option`. The
SwiftUI menus use `modifierKeyAlternate(.option)` (macOS 15).

Copy Path resolves the location with `FileProviderBridge.urlForItem`, which is
async. If no location comes back (for example while macOS is still adding the
cloud), nothing is copied, just as Show in Finder does nothing in that case.

## Link format (owner's decision)

`nimbus://show/<remote>:<path>`, for example `nimbus://show/gdrive:foo/bar.txt`.
`nimbus://show/gdrive:` is the cloud's root.

- The host is the action, as in the share extension's existing
  `nimbus://send?inbox=<uuid>`. The remote can't be the host: hosts are
  case-insensitive, remote names aren't, and a remote named `send` would
  collide.
- The link carries the rclone path as it is, so people who know rclone can
  read it. rclone remote names can't contain `:`, so the remote is everything
  up to the first colon.
- Characters outside the URL path set (spaces, `?`, `#`, `%` and the like) are
  percent-encoded. `/` and `:` are not, so ordinary paths stay readable and
  apps make the link clickable.

## Handling a link

- `AppDelegate.handleURLEvent` already receives `nimbus://` URLs. Add the
  `show` host next to `send`, and leave `send`'s strict parsing unchanged.
- Refuse a link unless the remote is configured in Nimbus. Refuse rclone's
  on-the-fly remotes (anything starting with `:`, or containing `,` or `=` in
  the remote part), empty remotes, and any query or fragment. Refusing does
  nothing visible.
- A file link routes to `AppRouter.Route.browse(cloud:path:select:)` with its
  parent folder and the file selected. A folder link browses that folder. If
  the item no longer exists, the browser shows the nearest existing folder
  above it.
- The link never starts a download, an open, a Quick Look or any write.

## Left to the builder

- Where the link builder and parser live. A small type in `Shared/` next to
  `ShareInbox` is a reasonable home. Keep one place that knows the scheme.
- How to tell a file from a folder when handling a link: a stat through
  RcloneKit, or listing the parent.
- Tests: link round-trips (spaces, unicode, `#`, `?`, `%`, the root), the
  refusal cases, and the menu titles and alternates in both Finder states
  (extending `ItemFinderActionsTests`). New strings ("Copy Nimbus Link",
  "Copy rclone Path") go through the catalogs, with comments ("rclone" stays
  as is).
