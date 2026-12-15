# Refresh the folders open in Finder

Date: 2026-12-14
Status: proposed

## Problem

A change made elsewhere can take up to ten minutes to show in a folder the
person just opened. A replicated File Provider extension is never told that
Finder shows a folder (`2026-11-11-faster-remote-changes-design.md`), so "hot"
is a proxy: folders recently listed, opened from or written to, at most 50
per cloud. A folder listed last week and opened now is not hot, and waits for
the full scan.

## Idea

The extension can't see Finder's windows. The app can ask Finder for them,
with one Apple event:

    URL of target of every Finder window

Opt-in (Settings › Finder, off by default), because macOS asks the person to
allow Nimbus to control Finder.

## Design

### App

- `FinderWindowQuery` sends the Apple event with a short timeout, off the main
  thread. It builds the event directly: `NSAppleScript` is main-thread only,
  and a stalled Finder must not stall Nimbus.
- `OpenFolderRefresher` asks every 2 seconds, maps each URL to its File
  Provider item (`getIdentifierForUserVisibleFile`) and keeps the Nimbus ones.
- `OpenFolderSchedule` (pure) decides which clouds need a request: at once
  when a folder newly appears, then every 20 seconds while it stays open. A
  request always names all open folders of that cloud, so a later one never
  drops an earlier one that wasn't read yet.
- A request is a file next to the cloud's snapshots
  (`FileProviderSync/<cloud>/open-folders`), followed by a working-set signal.
  Same shape as `FullScanRequest`.
- A newly opened folder wakes a sleeping rclone, as opening a drive does.
  The 20-second repeats don't, so an open window alone doesn't hold it awake.

### Extension

- `RemoteChangeCadence` gets a scope `.open`: an unread request younger than
  60 seconds wins over the full and hot scans, so what the person looks at is
  listed first. The next tick runs whatever else is due.
- The pass lists only the requested folders, with the existing
  `RemoteChangeScanner.scan(containers:)`. They don't count against the
  50-folder cap and have no backoff. They are also marked active, so they
  stay hot for a while after the window closes.
- An open scan leaves the hot backoff and the full-scan clock alone.

A folder Finder has never listed has no snapshot and is skipped: Finder lists
it fresh anyway.

## Cost

Setting off: nothing. On: one local Apple event every 2 seconds, and one
listing per open Nimbus folder every 20 seconds.

## Limits

- Only Finder windows (the front tab of each). Open and Save panels of other
  apps aren't seen.
- Nimbus has to be running.
- The system runs working-set passes one at a time per domain, so a long full
  scan delays the request behind it. To be measured on large clouds.

## Not in scope

- rclone `ChangeNotify`.
- Accessibility APIs, which need a much broader permission.

## Verification

- Unit tests: scope decision for open requests (fresh, read, stale), backoff
  and full-scan clock untouched, request round trip, schedule (new folder,
  repeat interval, close and reopen), refresher with a fake Finder (non-Nimbus
  folders ignored, permission denied, wake only for new folders).
- Live (signed build): leave a folder alone for 30 minutes, change it on the
  server, open it in Finder; the change shows within a minute. Once more while
  a full scan is running.
