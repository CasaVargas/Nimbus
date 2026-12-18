# Finder transfer follow-up to #362

Keep Wolfgang Reitbauer’s feature commit intact. Treat the app-group ledger as
an inbox. Consume a terminal record after its history snapshot reaches disk,
or immediately after importing it into memory for Until Nimbus quits. Leave
active and unmerged records alone, including runs temporarily deemed stale.
Use a UUID index for batches and avoid scanning history on empty polls.

Record the resolved destination of creates, moves and conflict copies without
changing the item returned to Finder. Show direction and operation in the
toolbar and use a neutral count for mixed batches. Verify ledger consumption,
failed writes, stale recovery, collision paths and labels with macOS tests.

## Cancellation and success counts

A Nimbus cancellation of a Finder download must stop the running job and
prevent the immediate repeat fetch observed after Finder’s Download Now. Reject
the same item's automatic replay before starting rclone or creating another row.
Scope suppression to the affected domain and item, bound it in time, and allow
a subsequent explicit download. Do not suppress uploads, change pin state,
evict local data, or delay unrelated items.

Completed counts only successful transfers matching the current cloud and
filter. Recent keeps cancelled and failed attempts visible. Verify with unit
tests and a signed local Finder location using Download Now, the Transfers
context menu, an idle observation period, and a fresh download of the same file.
