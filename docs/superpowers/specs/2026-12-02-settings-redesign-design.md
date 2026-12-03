# Settings Redesign — Design

**Date:** 2026-12-02
**Status:** Direction approved ("just like that"). Mockups: the design canvas "Nimbus Settings Redesign" (https://claude.ai/artifact/Fx1MRLjMKXwb2r4TkB334G, private to the owner).
**Scope:** The Settings window only: its shell, its panes and the two shared form components when they draw inside it. No setting is added or removed. No File Provider or RcloneKit changes.

## Why

Settings was the last screen left on the pre-Stratosphere look: a segmented control over a flat stack of grey rows on the sheet blue. Every other screen has a hero, glass cards and colour. Feedback: "it looks super basic".

## Decision

A sidebar Settings window in the Stratosphere language, matching the main window.

### Shell

- `NavigationSplitView`, like `ContentView`: the backdrop (`StratosphereBackdrop`) behind the whole window, sidebar list with the backdrop showing through, no sidebar toggle. Fixed size 900 × 640 (was 680 × 520).
- Sidebar rows are `SidebarToolLabel`s: an `IconTile` in the pane's colour and its name. Groups: General · Finder, Transfers, Storage · Advanced, About.
- Sidebar footer: app icon, "Nimbus" and the version line. No "up to date" claim: Settings doesn't know that without checking.
- Replaces `GlassSegmented` at the top.

### Panes

Every pane opens with a header: a 46 pt `IconTile` in the pane's colour, the pane name in `pageTitle`, and one sentence. Below it, glass cards.

| Pane | Colour | Contents |
|---|---|---|
| General | settings grey | Appearance as three window previews (System, Light, Dark); Startup (Open at Login, Show in Dock, Run Backups When Nimbus Is Closed); Connection and updates (Disconnect when idle, Check for updates automatically, Check Now) |
| Finder (new) | blue | Your clouds in Finder: each cloud's logo, name and "In Finder", or the one primary "Show in Finder" button; Finder behaviour (Show new clouds in Finder, Open Nimbus when a drive is used in Finder); Network drives (Access as a two-way segmented choice, Connect at login) |
| Transfers | green | Speed (Copies at once, Speed limit, Scheduled backups wait for a regular network); Copying (If a file already exists as a three-way segmented choice); Notifications and activity |
| Storage | orange | Hero: the downloaded total in `hero` type, a bar split by cloud colour, then each drive with its size and Remove Downloads…; Location |
| Advanced | violet | Connection engine status card; rclone; Saved sign-ins; Troubleshooting |
| About | pink | Centred icon, name, version, links; "Nimbus is free. These two pay for it." with the two studio apps side by side |

Moves: Connection's "Open Nimbus when a drive is used in Finder" and "Show new clouds in Finder" leave General; "Network drives" leaves Advanced. All three land in Finder.

### Cards and rows

`FormSection` and `FormRow` take a Settings style when the environment says they are in the Settings window (`isInSettingsWindow`). Elsewhere (sheets, a cloud's settings tab) they are unchanged.

- Card: glass gradient (`glassTop` → `glassBottom`), 1 px `glassBorder`, radius 20, `glassShadow`. Drawn, not material, so snapshots stay stable. Title inside the card, `sectionTitle`. Footer under the rows, inside the card.
- Row: optional 28 pt icon chip (an SF Symbol on `chipFill`), label semibold, help under the label, control trailing and centred. Rows divided by an inset hairline.
- Buttons in Settings: the glass capsule, drawn (`SettingsCapsuleButtonStyle`). At most one primary pill per pane.
- Menus: a capsule showing the current choice with up/down chevrons (`SettingsMenu`). Switches keep the action blue.

### Deliberate differences from the mockups

- **Copies at once** stays a stepper (1–32), drawn as a capsule. A 1/2/4/8/16 segmented control would hide values people have set, such as 3.
- **Speed limit** stays a menu with Custom…, not a slider: rclone takes any rate and the presets already exist.
- **Search** in the sidebar is left out: six panes don't need it, and a search that misses settings is worse than none.
- The Finder pane's sentence is fixed, not a live count.

## Testing

- `SettingsViewTests`: the tab list and titles include Finder; Storage still appears only with a model.
- Settings snapshot fixtures are re-recorded (`NIMBUS_SNAPSHOT_RECORD=1`) and checked by eye; `FormSection-*` fixtures must not change.
- Strings: build Debug, `scripts/sync-catalogs.sh DerivedData`, `scripts/lint-unlocalized.py`.
