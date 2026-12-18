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
