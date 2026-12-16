# The browser keeps its view and sort across clouds

## Problem

The browser's view (list, grid or gallery) and its sort order (field and
direction) reset to list, by name, ascending whenever another cloud is shown.
Set Drive to grid, switch to another cloud and back, and Drive is in list view
again. A `nimbus://show` link from another cloud always lands in list view.

The three values are stored properties of `BrowserViewModel` with fixed
defaults, and `VolumeView` makes a new model for each cloud, so every switch
starts from those defaults.

## Intent

Choose a view and a sort order once, and keep them on every cloud and after
relaunching, the way Finder's default view options work. Finder keeps view
mode and sort order together as one set of view options, so they persist
together here.

## Goals

- View mode, sort field and sort direction are one app-wide setting, the same
  on every cloud and in every browser window.
- They are saved, so they survive relaunching Nimbus.
- Every place that changes them today keeps working and changes the shared
  setting: the toolbar's view picker and Sort By menu, the View menu's
  as List / as Grid / as Gallery (⌘1/2/3), and the list's column headers.

## Non-goals

- Options per folder or per cloud (Finder's per-folder view options).
- A Settings pane control for them. They're changed where they're shown.
- Column widths, icon sizes or other view details.

## Approaches

- **A (chosen): the settings own the values; the model reads and writes
  through them.** `AppSettings` gets three new saved settings, in its existing
  pattern. `BrowserViewModel` is given the `AppSettings` and its `viewMode`,
  `sortField` and `sortAscending` read and write those settings. Callers,
  bindings and `sortedFiles` are unchanged.
- B: take the values off the model; views bind to `AppSettings` and
  `sortedFiles` takes the sort order as an argument. Same behavior, but every
  call site and binding changes, which makes for a harder upstream review.
- Rejected: copy the settings into each new model and write changes back. Two
  copies of the same values that can drift apart.

## Design

- `AppSettings`: three stored, saved properties next to `inspectorVisible`,
  defaulting to today's values (list, name, ascending). The stored strings are
  the enums' raw values (`ViewMode` is `list`/`grid`/`gallery`; `SortField`'s
  raw values are already treated as stored values by `BrowserTextTests`). An
  unknown stored string falls back to the default.
- `BrowserViewModel`: takes the `AppSettings`. Its three properties forward to
  it, so SwiftUI still sees changes (the settings are `@Observable` stored
  properties).
- Production code that makes a `BrowserViewModel` (`VolumeView`, and
  `BrowserView`'s fallback when no model is passed in) passes the
  environment's `AppSettings`.
- Existing tests that make a `BrowserViewModel` don't change, and no test
  writes to the real `UserDefaults`.

## Testing

- `AppSettingsTests`: the three values default to list/name/ascending, are
  saved and read back by a new `AppSettings` on the same defaults, and an
  unknown stored value falls back.
- `BrowserViewModelTests`: two models given the same settings share the view
  mode and sort order (a change made through one is seen by the other), and
  `sortedFiles` follows a sort set through the settings.

## Constraints

- PR #351 (open while this was written, since merged) also edits `BrowserViewModel.swift`, `BrowserView.swift`,
  `BrowserViewModelTests.swift` and the Xcode project. This change must merge
  cleanly with it in either order: no new source files (so the project file is
  untouched), and edits kept away from #351's lines.
- No user-visible strings change, so the string catalogs need no sync.

## Left to the builder

- The `UserDefaults` key names.
- How the model's `AppSettings` parameter defaults for tests, within the
  "never the real `UserDefaults`" rule.
