# Google documents as links in Finder

Follows the read-only work of #328
(`2026-12-10-google-docs-read-only-design.md`), whose "Out of scope" names
this spec.

## Problem

Since #328, a Google Doc, Sheet, Slides file or Drawing shows in Finder as a
read-only export (`.docx`, `.xlsx`, `.pptx`, `.svg`). The cloud is safe:
nothing is written back over the document. But an export on the Mac still
behaves like a file the user owns, and some of its traps can't be closed:

- **Duplicate, or a drag out of the cloud,** makes a detached `.docx`. It
  looks like the document, but it stops changing when the document changes.
- **An app's Save As** puts a plain file next to the document, with nearly
  the same name.
- **Downloaded exports go stale** in Spotlight and Time Machine, which keep
  showing an old version.
- **Replace** (decision 5 of #328) sends the document to the Drive trash. It
  can be restored, but the user rarely meant it.

Google's own Drive for desktop shows Google documents as links that open in
the browser, so people already know that model. A link has no contents to
go stale, copy or save over.

## Scope

A **Google document** is what #328 calls one: a file on a `drive` backend,
reached through combines, `#clouds` members and aliases. Dropbox Paper isn't
covered: rclone's dropbox backend exports only `html` and `md`, with no link
format.

A **location** is a row in Settings > Finder: a cloud shown in Finder. In
the one Finder location (#205), each member cloud's folder is its own
location and follows its own row. The setting applies to every Drive the
location reaches: a Drive cloud, a combine with Drive members, an alias of
a Drive.

## Decisions

1. **Each location shows Google documents as copies or as links.**
   - *Copies* is #328's behavior: read-only exports.
   - *Links* shows every Google document as a read-only `.webloc` file,
     "Report.webloc" for the Doc "Report". Double-clicking it opens the
     document in the default browser.
   - The choice shows in Settings > Finder as a pop-up menu, "Google
     documents: Links / Copies", under the cloud's name on each row that is
     in Finder and reaches a Drive. Other rows show nothing. It stays apart
     from Show in Finder: taking a cloud out of Finder stays on the cloud's
     own page, and the choice means nothing while the cloud isn't shown.
     Picking the other value asks for confirmation (decision 4).
2. **The default keeps what people have.** At the update, each location that
   is in Finder and reaches a Drive is recorded as *copies*. Every other
   location gets *links*: one added later, one removed from Finder and added
   again, and one that only reaches a Drive later (a combine that gains a
   Drive member, say).
3. **A one-time tip** tells existing Drive users that links exist and why
   they're safer. It shows once after the update, only if some location was
   recorded as *copies*: as a notice in Settings > Finder until it's
   dismissed or that location switches, and as one message in the app's main
   window. It isn't a system notification.
4. **Switching a location** works like the Finder mode switch of #244:
   - A confirmation names the location and what changes, for example:
     "Google documents in "Work" will show as links. The 3 downloaded copies
     of them are removed. The documents stay in Google Drive. Finder reloads
     this location." The count is left out when there are none. Switching
     back to copies says the documents will show as read-only copies.
   - It's refused while the location has uploads in progress, failed or
     pending, as #244 refuses.
   - The location reloads in place, without removing it from Finder.
     Downloaded copies of Google documents are removed, not kept: once the
     names change, the old items no longer exist in the cloud's view, and
     keeping their copies would mean leaving detached `.docx` files outside
     the cloud with no way to let them go.
   - A document set to Keep Downloaded stays kept under its new name.
5. **Links are rclone's.** In a *links* location, Finder's connection-string
   override (decision 4 of #328) sets `export_formats=webloc`, whatever the
   cloud's own list says. rclone then lists every Google type (Docs, Sheets,
   Slides, Drawings, Forms, Sites, My Maps) as `<name>.webloc` with a known
   size, and serves a link file pointing at the document's own web address
   (`webViewLink`). That address is never a share link, so nobody's access
   changes. `import_formats` stays empty and `use_trash` stays forced, as in
   *copies*.
6. **#328's read-only rules carry over unchanged.** A link is a Google
   document (a link export with no MD5), so it has no write or delete
   capability, renames that keep `.webloc` rename the document, renames to
   another extension are refused, and Replace follows decision 5 of #328.
   A drag out of the cloud makes a copy of the link, which still opens the
   document. Duplicate, copy and paste, or an Option-drag inside the cloud
   uploads that copy as a plain `.webloc` file (it has an MD5, so it's an
   ordinary file, not a document), just as Duplicate of an export in
   *copies* uploads a plain `.docx` today. No new guard in `createItem`.
7. **Export As…** gets a file out of a document on demand:
   - **In Finder,** for one selected Google document in a *links* location.
     Nimbus opens (it's woken if needed) and shows a save panel.
   - **In the browser,** for one selected Doc, Sheet, Slides file or
     Drawing, in the context menus and the File menu, whatever the
     location's setting (the browser has none). There it takes Download…'s
     place, so the two never show together; a selection of several items
     still offers Download…, which exports each Google document in the
     format the cloud is configured to export.
   - The save panel has a format menu with the formats Google offers for
     that kind (table below). It starts on the cloud's own `export_formats`
     match for that kind, else `docx`, `xlsx`, `pptx` or `svg`. The name
     field is the document's name with the chosen extension, and changes
     with the format.
   - rclone writes the export to the chosen place. The export is never
     saved next to the document or anywhere else in the cloud unless the
     user picks such a folder in the panel; a file saved into a Finder
     location then uploads as any plain file would.
   - The export shows in Transfers like a download, and can be canceled
     there.
   - Forms, Sites and My Maps have no file export. In the browser they don't
     offer Export As…; in Finder, where a link doesn't say which kind of
     document it is, choosing it says the document can't be exported and
     offers Open in Google Drive.
8. **Browser paths map to Finder names.** Show in Finder, Keep Downloaded
   and Copy Path (#342) in the browser name a Google document by its export
   name ("Report.docx"). In a *links* location the Finder item is
   "Report.webloc", so these map the name before asking Finder. The mapping
   stands alone: it works from the item's export name and needs neither
   #341 (the browser showing documents by their titles) nor #342. If #342
   merges first, 2b applies the mapping to its Copy Path; if 2b merges
   first, #342 does.

### Formats in Export As…

Drive's documented exports, limited to extensions rclone maps
(`_mimeTypeToExtension`). The builder checks the list against a live Drive's
`about.exportFormats` and drops what isn't offered.

| Kind | Formats |
|---|---|
| Doc | Word (`.docx`), OpenDocument Text (`.odt`), Rich Text (`.rtf`), PDF, Plain Text (`.txt`), Web Page (`.zip`), EPUB, Markdown (`.md`) |
| Sheet | Excel (`.xlsx`), OpenDocument Spreadsheet (`.ods`), PDF, Web Page (`.zip`), CSV (first sheet), TSV (first sheet) |
| Slides | PowerPoint (`.pptx`), OpenDocument Presentation (`.odp`), PDF, Plain Text (`.txt`) |
| Drawing | PDF, JPEG, PNG, SVG |

## What the user sees

| The user | In Finder (*links*) | On Drive |
|---|---|---|
| Opens "Report.webloc" | the browser opens the document | nothing |
| Quick Look | the link's address | nothing |
| Renames to "Plan.webloc" | renamed | document renamed "Plan" |
| Renames to "Report.docx" | old name comes back | nothing |
| Drags it out of the cloud | a copy of the link | nothing |
| Duplicates it in the cloud | "Report copy.webloc" | a plain `.webloc` file |
| Export As… → PDF on the Desktop | a PDF on the Desktop, in Transfers | nothing |
| Switches the location to copies | "Report.docx", read-only, as in #328 | nothing |
| Opens "Report.docx" in the browser and picks Show in Finder | "Report.webloc" selected | nothing |

## Approaches

**Who makes the links (owner's pick: rclone).**

- **rclone (chosen).** `export_formats=webloc` on the override fs. #328's
  1c already lists Forms and Sites this way, so downloads, the fallback
  rules and the read-only rules are in place and tested. A *links* location
  needs its own fs string, so rclone caches it as a separate Fs, as it
  already does for the #328 override.
- **Nimbus.** List as in *copies*, rename each document to `.webloc` in the
  extension and write the link file from the file ID. It duplicates what
  rclone does, needs a web address per kind, and adds a second naming rule
  for decision 8 to follow.

**Where the setting lives (Claude's call).** A small JSON file in the app
group container, written by the app and read by the extension, cached by
mtime like `capabilities.json`. Not a field in `capabilities.json`: the app
rebuilds that file from the rclone config, and a user setting there could be
lost.

**How Export As… reads the document (Claude's call).** `operations/copyfile`,
async, with the source fs set to the leaf Drive with
`export_formats=<chosen>`, and the source path the document's path with the
chosen extension (rclone matches a document only when the export name equals
the leaf, `getRemoteInfoWithExport`). It reuses copying, job tracking in
Transfers and `MemberRouter`'s routing through combines. Before copying, one
`stat` on that fs checks that the path resolves to the document's file ID:
Drive allows a plain "Report.pdf" next to the Doc "Report", and the copy
would otherwise take the plain file. When it doesn't, Export As… says so and
copies nothing. The alternative, `backend/command copyid` by file ID, avoids
that check but bypasses rclone's job stats for Transfers.

**How Finder learns a link's kind (Claude's call).** A link export's MIME
type is `application/x-link-webloc`, so a *links* listing doesn't say
whether a document is a Doc or a Form. Listing with metadata
(`content-type` carries Google's own MIME type) would, at the cost of a
larger listing for every item on every *links* location. Instead, Finder
offers Export As… on every Google link, and the app learns the kind with one
`stat` with metadata when the user picks it. Open in Google… shows as "Open
in Google Drive" for links, as #328 does for Forms; a double-click already
opens the right app.

## Storage and upgrade

- The file holds each location's mode, keyed by the cloud's name, and its
  existence marks that the update's record is done. Until the app has
  written it, the extension treats every location as *copies* (today's
  behavior), so nothing changes before the record is complete. Once it
  exists, a location without an entry is *links*.
- The app writes the record once, after the capabilities record of #328 is
  complete, from the locations in Finder at that moment.
- Removing a location from Finder removes its entry. Switching the one
  Finder location (#244) keeps entries, since they're keyed by cloud.
- Switching renames every Google document in the location, which gives each
  a new item identifier. Keep Downloaded entries (`PinStore`) move to the new
  identifiers before the reload; `DownloadedSizeStore`, `SyncSnapshotStore`
  and `UploadFailureStore` entries for the old ones are dropped. Which
  identifiers are documents comes from the stored snapshots, which keep MIME
  type and file ID for documents since #328.
- The reload is `reimportItems(below:)` on the location's top folder: the
  domain's root, or the member's folder in the one Finder location.

## Known traps

- `rc-serve` (`downloadFile`) refuses connection-string parameters. A
  `.webloc` that exists only through the override must be read through the
  staged `copyFile`; `DownloadFallback` already refuses the HTTP fallback for
  link exports the override added. Thumbnails must not try to render links.
- Server-side move and copy need the same fs string on both sides
  (`SameConfig`). Both sides of a move within one location carry the same
  override, but a move between a *links* and a *copies* member of a combine
  has different ones; #328 already refuses cross-member moves of documents.
- The Export As… fs is one more cached Fs per format used, evicted by
  rclone's fs cache expiry.

## Pull requests

Each is releasable on its own and never worse than main.

### 2a: Export As… in the browser

Decision 7 in the browser, with the format table and the file-ID check.
Useful without links: a PDF or an `.odt` of a document without opening
Google.

Unit tests: the format list and initial format per kind and per
`export_formats`; the source fs and path for a plain Drive, a combine member
and an alias; the file-ID check refusing a same-name plain file; the menu
item for one document, none for Forms, plain files or several items.

Needs a real Drive (scratch folder): each kind to each format; a same-name
plain file beside a document; cancel in Transfers; a document inside a
combine.

### 2b: groundwork for links

The mode file and its reader in the extension, the *links* override in
`DriveFinderFS` (decision 5), and the browser-to-Finder name mapping
(decision 8). The app doesn't write the mode file yet, so every location
stays on *copies* and nothing changes for users.

Unit tests: the mode file (missing file, missing entry, a *links* entry);
the override for *links* through a plain Drive, a combine and an alias; the
read-only rules of #328 on link exports; the browser-to-Finder name mapping
in both modes.

Needs a real Drive (scratch folder, every other write refused, the mode file
written by hand in a test build): links for each Google type, opening each;
renames; Duplicate in the cloud and drag-out; Show in Finder, Keep
Downloaded and Copy Path from the browser in a *links* location.

### 2c: links in Finder

Decisions 1 to 4 and decision 7 in Finder: the Settings > Finder menu, the
switch, the update record and the default for new locations, the tip, and
Export As… in Finder.

Unit tests: which locations the record marks *copies*; entries added and
removed with locations; the switch's refusal, pin moves and store cleanup;
the confirmation's count; the Finder action's activation; the tip's
conditions.

Needs a real Drive (scratch folder, every other write refused): switching
both ways with downloaded and kept documents, and refused with a pending
upload; a member of the one Finder location switching alone; a new location
getting links; Export As… from Finder with Nimbus running and quit, and on a
Form; the update record and tip on a Mac with an existing Drive location.

## Out of scope

- Links for Dropbox Paper (no link export in rclone's dropbox backend).
- A per-Drive choice inside a combine; the location decides for all of its
  Drives.
- Same-name documents and plain files beyond the Export As… check (as in
  #328).
- **Documents of different kinds with the same title in one folder.** A Doc
  "Budget" and a Sheet "Budget" are "Budget.docx" and "Budget.xlsx" in
  *copies*, but both "Budget.webloc" in *links*. Finder then shows one of
  them, and rclone resolves the path to whichever it lists first, so a
  rename, an open, Keep Downloaded or Replace can act on the other document
  (a Replace's trash can be restored). This is accepted, as two Docs named
  "Budget" already collide in *copies* today. Telling them apart would mean
  addressing documents by file ID instead of by path.
