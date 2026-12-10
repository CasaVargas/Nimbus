# Google Docs, Sheets and Slides read-only in Finder (#328)

## Problem

A Google Doc, Sheet or Slides file has no file of its own. rclone lists it
as an export (`.docx`, `.xlsx`, `.pptx` by default) with an unknown size
(−1). Since #278 these exports open with their contents in Finder, but the
extension treats them as ordinary files, and every way they can change goes
wrong:

- **A save over the export** is refused by rclone's default config ("can't
  update google document type without --drive-import-formats"). The file
  stays in Finder as not uploaded. On main, a later retry can end as a plain
  copy, "Report 2.docx", next to the document. With `import_formats` set, the
  export is converted back into the document, losing what the export can't
  carry (comments, suggestions, some formatting) and overwriting edits made
  in Google Docs meanwhile.
- **A rename to another extension** (`Report.docx` → `Report.pdf`), in Finder
  or in the browser, can't be done as a rename on Drive. rclone falls back to
  copy and delete: it uploads a plain copy of the export and trashes the
  document. A move between two members of a combine does the same.
- **A delete with `use_trash = false`** removes the document for good, and it
  can't be rebuilt from its export.
- **Google Forms and Sites** have no file export, so rclone hides them.

## Scope

A **Google document** is a file on a `drive` backend that rclone lists with
size −1, or as a link export (`application/x-link-*`) with no MD5. Plain
`.webloc` or `.url` files uploaded by a user carry the same MIME type but
always have an MD5, so MD5 is requested on Drive listings to tell them apart.

The backend is the one a path resolves to through combines, `#clouds`
members and aliases, not the cloud's own type. A Drive inside a combine is
covered; S3 with `decompress`, Google Photos, `http` and every other backend
that lists unknown sizes behave as today.

Dropbox Paper documents (size −1 on a `dropbox` backend) get the same
read-only rules, following rclone's dropbox backend. They can't be tested
without a Paper account; that part rests on reading rclone's source and on
unit tests. "Open in" covers Google only.

## Decisions

1. **Never written back from Finder**, whatever the rclone config says.
   `import_formats` is not taken as permission: people set it for bulk
   uploads, and the round trip is lossy with no merge.
2. **Read-only items.** A Google document has no write and no delete
   capability, and its file is `-r--`. It can be opened, previewed, kept
   downloaded, renamed while keeping its extension, and moved within the
   same cloud. Apps open it locked.
3. **Renames and moves that rclone would turn into copy and delete are
   refused**, in Finder and in the browser. In Finder the item goes back to
   its old name or place, with no error and nothing lost. A refusal with an
   error would show nothing the user can act on, because Finder renames
   locally first. In the browser the rename alert says why.
4. **Finder reaches each Drive cloud through a connection-string override**
   (`remote,key=value:`). The user's rclone config is never edited:
   - `export_formats`: the cloud's own list, followed by rclone's defaults
     (`docx,xlsx,pptx,svg`) and `webloc`, without duplicates. A list that
     already has a link format is kept as it is. The legacy `formats` key is
     cleared, because rclone refuses both. Forms and Sites appear as
     read-only `.webloc` links; Docs, Sheets, Slides and Drawings keep the
     names rclone gives them today.
   - `import_formats` empty: Finder's uploads are never converted. A `.docx`
     copied in stays a Word file.
   - `use_trash = true` for deletes of documents, also through an alias.

   The browser keeps the plain fs and the user's config: it shows the same
   names, and an upload there converts if `import_formats` says so.
5. **Saving over a document replaces it** (Finder's Replace, or an app's
   Unlock and save). If the document is unchanged since Finder's copy, it
   goes to the Drive trash, where it can be restored, and the user's file is
   uploaded in its place. If it changed in Drive since then, the backend
   can't be resolved, or Drive refuses the delete (no permission, a file in
   several folders), both are kept: the user's file is uploaded under a
   free name ("Report 2.docx"). A file moved into a Drive folder onto a
   document of the same name is never uploaded over it.
6. **No permanent deletes of documents.** Finder offers no Move to Trash for
   a document (no delete capability). The delete Finder sends as part of a
   Replace always uses the trash. A folder that holds a document, or that
   can't be fully listed, is handed back instead of being deleted, or copied
   and deleted between combine members.
7. **Open in Google Docs, Sheets, Slides or Drive**, in Finder's context menu
   for one selected document, and in the browser's context menus and File
   menu. It opens the document's own address
   (`docs.google.com/document/d/<id>/edit` and so on, or
   `drive.google.com/open?id=<id>` for Forms and Sites). It never asks Drive
   for a share link, which would change who can see the document. The
   extension opens the address itself. The file ID comes from the stored
   listing, or from one `stat` call to rclone, which wakes Nimbus if needed.

## What the user sees

| The user, in Finder | On Drive | In Finder |
|---|---|---|
| Opens a document | nothing | export downloads, opens locked |
| Saves in place (TextEdit: Unlock, Overwrite, Save) | document to trash, plain file in its place | the plain file, writable |
| Same, but the document changed in Drive meanwhile | document kept, user's file as "name 2" | both |
| Renames keeping the extension | document renamed | renamed |
| Renames to another extension | nothing | old name comes back |
| Moves within the cloud | document moved | moved |
| Moves between two members of a combine on different clouds | nothing | goes back |
| Drags it out (Desktop, another cloud) | nothing | a copy; the original stays |
| Drops a same-named file and picks Replace | as "saves in place" | as "saves in place" |
| Copies a `.docx` in, with `import_formats` set | a plain Word file | the file |
| Deletes a folder holding a document | nothing | the folder comes back |
| Open in Google Docs | nothing | the browser opens the document |

## Upgrade

- Items carry the document kind, and stored snapshots keep the MIME type and
  file ID for documents. The working-set anchor format goes from 4 to 5, so
  each existing location re-lists its working set from stored snapshots once
  after the update (a few minutes on a Drive with tens of thousands of
  items).
- Finder waits until the app has recorded each cloud's backend data, with a
  marker that the record is complete, before deciding anything per backend.
  If an older Nimbus is still running after the update (a bundle replaced
  without quitting), Finder pauses updates for every location until Nimbus
  is quit and reopened. Nothing is deleted meanwhile, and the
  extension logs why. The release note says to quit and reopen.

## Pull requests

Each one is releasable on its own and never worse than main. The overrides
(decision 4) don't reach Finder before the read-only rules and Replace exist.

### 1a: resolve each Finder path's cloud and backend in one place (#329)

Groundwork; no new text, same names and capabilities.

- RcloneKit parses and formats rclone connection strings with rclone's
  quoting rules.
- List, stat and search can ask for hashes; MD5 only where it comes from
  Drive.
- `MemberRouter` resolves a path through combines, `#clouds` members and
  aliases in one walk and gives the leaf remote and backend. The hop limit
  goes from 4 to 8.
- The app writes each cloud's backend data to `capabilities.json`, with a
  completeness marker.
- `DriveFinderFS` builds the override of decision 4, not applied yet.
- Thumbnails render from the staged download copy.

Checked by unit tests (`RcloneConnectionStringTests`, `MemberLeafTests`,
`CapabilitiesSnapshotTests`, `DriveFinderFSTests`, `DomainFSTests`,
`ThumbnailBatchTests`): connection strings against rclone's own test cases;
a combine member and an alias resolve to `drive`, other remotes to their own
backend; the capabilities record and marker; the override string.

### 1b: Google documents read-only in Finder

Decisions 2 and 3 in Finder, without the overrides, plus the anchor bump
and the wait for the capabilities record (see Upgrade). A save over a
document is refused and stays local as not uploaded, so it never reaches
rclone. Replace and the folder-delete guard come in 1c: with 1b alone, a
Replace and a folder delete take main's delete path.

Checked by unit tests (`ServiceDocumentPolicyTests`,
`ServiceDocumentModifyTests`): which items are documents (size −1, link
exports with and without MD5, Drive vs other backends, unresolved combines);
their capabilities and flags; renames that keep or change the extension;
moves within one member and across members; search results and stored
snapshots classify the same way.

Needs a real Drive (done on a test folder, every other write refused):
Finder shows documents `-r--`, offers no Move to Trash, and turns a drag out
into a copy; renames and moves reach Drive with the same file ID; TextEdit
asks to unlock and its save stays local; a nested combine lists documents
read-only; an upgrade under a running old Nimbus waits, then recovers after
quit and reopen. Finder search never reached the extension on the test Mac,
so search rests on unit tests.

### 1c: Drive overrides, Replace and trash-only deletes

Decisions 4, 5 and 6.

Checked by unit tests (`ServiceDocumentReplaceTests`,
`ServiceDocumentRemovalTests`, `DownloadFallbackTests`, `ErrorSignalsTests`,
and additions to `ServiceDocumentModifyTests` and `WriteConflictsTests`):
when a save replaces and when it keeps both; the delete error classes (gone,
transient, refused) and which retry; folder scans that find a document or
can't finish; the trash forced through an alias; uploads never converted;
downloads of link files that exist only through the override.

Needs a real Drive (done): which Google types appear and as what (Docs,
Sheets, Slides and Drawings as before; Forms, Sites and My Maps as `.webloc`
links); Replace of an unchanged and of an edited document; TextEdit's
unlock-and-save; Replace on a cloud with `use_trash = false`; Replace with a
200 MB file killed mid-upload; Replace while offline; a folder delete and a
cross-member folder move with a document inside; a location turned off and
on (no new copies). Not reached live: offline, macOS held the delete until
the network came back, so the transient-error handling rests on unit tests;
and turning a location off removes its local copies, so a re-import that
keeps downloaded copies rests on unit tests.

### 1d: Open in Google…, and the browser's guards

Decision 7, and decision 3 in the browser. The browser asks for MD5 on Drive
listings and lists a folder again, once, when updated capabilities first ask
for it.

Checked by unit tests (`ServiceOpenTests`,
`BrowserServiceDocumentGuardTests`, `BrowserMenuStateTests`,
`BrowserViewModelTests`): the address
for each kind, and that only a valid Drive ID builds one; the menu item for
one document, none for a plain `.webloc` or several items; the rename guard
before any rclone call; overlapping listings, and the one extra listing
when MD5 is first asked for.

Needs a real Drive (done): Open in from Finder for each kind, with Nimbus
running and quit; Open in from the browser's list, grid and gallery; a
rename to `.pdf` refused in the browser. Forms and Sites don't appear in
the browser unless the cloud's own `export_formats` has a link format,
because rclone's plain listing hides them; Finder shows them through the
override.

## Out of scope

- A per-cloud choice to show documents as links (`.webloc`) instead of
  exports, with an "Export as…" action. A later spec.
- Drive allows a document and a plain file with the same name side by side
  (`Report` and `Report.docx`).
- Google types rclone doesn't recognize stay hidden unless the user sets
  `show_all_gdocs`.
- Dragging within the browser between combine members isn't wired yet; the
  guard is in place for when it is.
