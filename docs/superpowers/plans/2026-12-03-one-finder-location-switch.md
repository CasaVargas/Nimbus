# One Finder Location: the switch (#244)

**Spec:** `docs/superpowers/specs/2026-12-01-one-finder-location-design.md` (Switching, External drives,
Setting and names). **Builds on:** #241 (`OneLocationMembership`, `OneLocationPins`), #243 (`FinderLocation`).
**Waits on:** #242 (the extension serving `#clouds`, being built by mgrupenhoff). Until it lands, the setting
stays off and isn't shown, and nothing here registers `#clouds`.

## Phases (one PR each)

### 1. Planning (pure, no UI)

- [x] The saved mode, off. Not in Settings yet. (Phase 2 moved it from `AppSettings` to `FinderModeStore` in the
      app group, so the extension reads the same value.)
- [x] Reconciler: `#clouds` isn't a remote. It's left out of `registered`, `known` and `pendingStale`, never
      removed by the 60 s rule, never added by it.
- [x] `FinderModePlanner.plan(mode:remotes:disabled:assigned:membership:)` → the wanted domains: off, the
      reconciler's per-cloud set unchanged; on, `#clouds` plus each separate cloud (on a drive, `.` names,
      capital clashes), and no own domain for a member.
- [x] Tests: off leaves the planned domains unchanged; on plans one; `#clouds` is never stale; hidden clouds
      are neither.

### 2. The switch (pure planner + bridge steps)

- [x] `FinderModeSwitch` decides each step from the state it finds, so a crash anywhere converges:
      1. refuse while edits are waiting, naming the clouds (pending set non-empty, unreadable or capped;
         any failed upload);
      2. copy pins (`OneLocationPins`), then add the new domain(s); a failed add undoes what was added and
         keeps the old mode;
      3. save the mode;
      4. remove the old domains with `.preserveDirtyUserData`, reporting any location macOS returns.
- [x] Membership saved in the app group after each plan; `FinderLocation.current` reads it with the saved mode
      (still `.separate` while the setting is off), so the app and extension agree.
- [x] The bridge applies `FinderModePlanner` after the reconciler (its adds; `retiring` goes to the switch).
- [x] Each reconcile works out the wanted domains from the saved mode and continues at step 4, same checks.
- [x] Old pin files are removed once their domain is gone.
- [x] Tests: refusal rules; each crash point converges. No config calls: the switch takes no rclone client
      (`FinderModeHost` has none), so it can't make one.

### 3. Settings and drives (UI, after #242 lands)

- [ ] Settings calls `FileProviderBridge.switchFinderMode(to:)` and words each `FinderModeSwitch.Outcome`
      (refused: name the clouds, offer Try Again; kept edits: "Changes that weren't uploaded were kept in …").

- [ ] Settings › General › Finder: "Combine clouds into one Finder location", under Show new clouds in Finder.
      The confirmation says downloaded files are fetched again and Keep Downloaded carries over.
- [ ] Off and disabled, with the reason, while Settings › Storage › Location is a drive; choosing a drive is
      disabled while it's on. Clouds already on a drive say they stay separate.
- [ ] Display name "All Clouds" (not localized), "All Clouds 2" if a remote already shows as that.
- [ ] Release notes: turn the option off before going back to an older Nimbus.

### 4. Manual (signed build, needs the maintainer)

- [ ] On, off and on again in Finder, with pins and a pending upload. `.preserveDirtyUserData` keeps the edit.
