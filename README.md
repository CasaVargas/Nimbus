<p align="center">
  <img src="docs/screenshots/app-icon.png" width="128" alt="Nimbus app icon">
</p>

<h1 align="center">Nimbus</h1>

<p align="center">
  A native macOS app for cloud storage: browse, mount and sync 50+ providers through rclone, with Finder integration.
</p>

<p align="center">
  Free and open source, from the studio behind <a href="https://beltr.app/?utm_source=github&utm_medium=readme&utm_campaign=nimbus">Beltr</a> and <a href="https://apps.apple.com/us/app/onescribe-ai-note-scanner/id6756506734">OneScribe</a>.
</p>

<p align="center">
  <a href="https://github.com/CasaVargas/Nimbus/actions/workflows/ci.yml"><img src="https://github.com/CasaVargas/Nimbus/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/CasaVargas/Nimbus/releases"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FCasaVargas%2FNimbus%2Fbadges%2Fdownloads.json" alt="Downloads"></a>
  <a href="https://github.com/CasaVargas/Nimbus/stargazers"><img src="https://img.shields.io/github/stars/CasaVargas/Nimbus?style=flat" alt="GitHub stars"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B-blue" alt="macOS 15+">
  <img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="GPL-3.0-or-later">
</p>

<p align="center">
  <img src="docs/screenshots/window-home.png" width="900" alt="The Nimbus window on Home: a sidebar of clouds with capacity bars, how much is free across all of them, a storage ring, and a card per cloud with its status in plain words. Demo data.">
</p>

<p align="center">
  <img src="docs/screenshots/window-gallery.png" width="900" alt="A folder of photos open in Gallery view: one large picture of hills at dusk over a filmstrip of the folder, with two documents and a video among the photos. Demo data, drawn pictures.">
</p>

<p align="center">
  <img src="docs/screenshots/send-to-nimbus.png" width="440" alt="The Send to Nimbus sheet: three items, 14.2 MB, going to a folder named Inbox in the Personal cloud, with Cancel and Send buttons. Demo data.">
  <img src="docs/screenshots/own-google-sign-in.png" width="400" alt="The sheet for giving a Google Drive cloud its own Google sign-in: five numbered steps with a link each, fields for a client ID and secret, a Choose File button, and Save and Sign In.">
</p>

## Why

**It is a real Mac app.** Nimbus is SwiftUI and AppKit, Swift 6, macOS 15 and up. There is no Electron, no web view, no cross-platform toolkit. Selection, drag and drop, Quick Look, keyboard shortcuts and column sorting behave the way they do in Finder, because the design target is "indistinguishable from Finder at a glance".

**It does not reimplement cloud providers.** Nimbus spawns [rclone](https://rclone.org) as a local daemon and talks to its RC API over loopback. Every backend rclone supports (S3 and compatibles, Google Drive, OneDrive, Dropbox, Backblaze B2, SFTP, WebDAV, crypt, and dozens more) works in Nimbus, with rclone's own config format, so you can keep using the `rclone` command line alongside the app. If you lock your sign-ins with the Keychain, the command line needs one environment variable ([see below](#sign-ins-and-the-keychain)).

**It integrates with the system instead of replacing it.** Remotes show up in Finder's sidebar through a File Provider extension, or as NFS volumes if you prefer a classic mount. There is no account, no sign-in and no telemetry. rclone does all the cloud traffic; Nimbus itself goes online for two things, both only if you ask: to download rclone for you (from rclone.org, checked against rclone's published checksums), and to look for a new version of Nimbus on GitHub (off until you turn it on or choose Check for Updates).

## Install

Download the latest signed and notarized DMG from the [Releases](https://github.com/CasaVargas/Nimbus/releases/latest) page (`Nimbus-<version>.dmg`, with a `.sha256` beside it), open it, and drag Nimbus to Applications. You can also build from source (below).

Or with [Homebrew](https://brew.sh), which installs that same DMG:

```bash
brew trust --tap casavargas/tap && brew tap CasaVargas/tap && brew install --cask nimbus
```

`brew trust` is Homebrew 7's one-time approval for a tap outside Homebrew's own. Nimbus updates itself once you turn that on, so `brew upgrade` leaves it alone.

### Requirements

- macOS 15 (Sequoia) or later, Apple Silicon or Intel
- rclone: Nimbus uses your Homebrew rclone (`brew install rclone`) if you have one, or offers to download the official build on first launch (the path is configurable in Settings > Advanced)

### Sign-ins and the Keychain

rclone keeps sign-in tokens and access keys in `rclone.conf`, in plain text. Settings > Advanced > **Lock with Keychain** encrypts that file with rclone's own config encryption. The password is random, lives in your login Keychain (item `app.casavargas.nimbus`, account `rclone-config`) and is handed to rclone as a command, so it never appears on a command line or in an environment.

It is off by default. Once it is on, the `rclone` command line needs this, for example in `~/.zshrc`:

```sh
export RCLONE_PASSWORD_COMMAND='/usr/bin/security find-generic-password -s app.casavargas.nimbus -a rclone-config -w'
```

Turning it off decrypts the file again. Keep the Keychain item while the file is locked: without it, the file can't be opened.

### Build from source

You need Xcode 27 or later (earlier Xcode releases crash in IRGen while compiling this project), XcodeGen and rclone.

```bash
brew install xcodegen rclone
git clone https://github.com/CasaVargas/Nimbus.git
cd Nimbus

# Optional: your Apple Developer team for a signed build (needed for Finder integration).
cp Nimbus/Local.xcconfig.example Nimbus/Local.xcconfig   # then set DEVELOPMENT_TEAM

cd Nimbus && xcodegen generate && cd ..
git checkout -- Nimbus/FileProviderExtension/Info.plist   # xcodegen rewrites it; keep the committed one

# Either open Nimbus/Nimbus.xcodeproj in Xcode, or build from the CLI:
xcodebuild -project Nimbus/Nimbus.xcodeproj -scheme Nimbus -destination 'platform=macOS' build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO     # drop these two if you set a team
```

Release packaging:

```bash
bash scripts/build-release.sh      # Release .app in Nimbus/build/Build/Products/Release/
bash scripts/package-release.sh    # dist/Nimbus-<version>.dmg (+ .sha256)

# Signed and notarized DMG (maintainer release):
NIMBUS_SIGN_IDENTITY="Developer ID Application: ..." \
NIMBUS_NOTARY_PROFILE="<notarytool keychain profile>" \
bash scripts/package-release.sh
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for running the tests.

## How it works

```
SwiftUI app (Nimbus/Nimbus/) ──▶ RcloneKit ──HTTP──▶ rclone rcd (127.0.0.1) ──▶ Cloud providers
                                     ▲
                                     │
File Provider extension (Nimbus/FileProviderExtension/) ──────────────▶ Finder
```

| Layer | What it is |
|-------|------------|
| App | SwiftUI, Swift 6 strict concurrency, `@Observable` view models, AppKit where SwiftUI falls short (the file table) |
| RcloneKit | Local Swift package: a typed HTTP client for rclone's RC API, used by both the app and the extension |
| File Provider extension | `NSFileProviderReplicatedExtension` that enumerates remotes into Finder; shares the daemon port with the app through an app group |
| NFS mounts | `rclone serve nfs` plus `mount_nfs`, managed in-process; survives app restarts and cleans up on quit |
| Updates | Sparkle, opt-in. The feed is the appcast attached to the latest GitHub release; updates are EdDSA-signed |
| rclone | Your installed binary, started as `rclone rcd` on loopback. Nimbus never bundles or patches it; it can download the official build for you |

One third-party Swift package: [Sparkle](https://sparkle-project.org), for updates. A pre-build lint fails the build if another is added.

## Status

Nimbus 1.0 shipped on November 11, 2026, and 1.7 three weeks later. It has passed 1,000 downloads, and two outside contributors have each landed more than ten pull requests ([thanks](#thanks)). What changed in each version is in [`docs/releases/`](docs/releases/). Bugs and requests go in [issues](https://github.com/CasaVargas/Nimbus/issues).

Nimbus speaks English, Spanish and German, and follows your Mac's language.

**Browse**

- List, icon and Gallery views, Finder-style multi-select, column sorting, type-to-select, Quick Look, drag and drop within and across clouds
- Search file names across every cloud at once
- Compare two folders and see what is only on one side or different
- Version history in the inspector for S3 and Backblaze B2, with restore and download
- Home: free space across all your clouds and each cloud's status in plain words

**Clouds**

- Guided Add Cloud driven by rclone's own config state machine, so new backends need no app changes
- Combine Clouds: merge clouds you already have into one, with a folder for each
- New Encrypted Folder: a guided setup for an encrypted folder inside any cloud
- Your own Google sign-in for Google Drive, with a step-by-step setup, so folders stop timing out on rclone's shared ID
- Sign-ins locked with the Keychain (opt-in, [see below](#sign-ins-and-the-keychain))

**Finder**

- Finder integration through the File Provider extension (requires a signed build): files download on demand, Keep Downloaded pins them, photos and PDFs get thumbnails before they are downloaded, and changes made elsewhere show up within about a minute in folders you are working in (about ten minutes elsewhere)
- Keep Finder drives' downloaded files on an external encrypted APFS drive instead of your Mac's disk
- See how much space downloads take on each Finder drive, and remove them
- Copy Share Link in Finder and the inspector, with expiry and Stop Sharing where the service supports them (rclone 1.76 or later)
- Finder badges for pinned files and failed uploads; Spotlight finds cloud files by name in the folders you have opened
- Finder's `.DS_Store`, `._` and `.localized` files stay on your Mac instead of cluttering your clouds
- NFS network drives with auto-mount and restore on launch, if you prefer a classic mount

**Backups and transfers**

- Backups on a schedule, from a folder or a cloud to another cloud or folder, with a preview before the first run, exclude lists, a versions folder for replaced and removed files, and a removal limit
- Backups that keep running while Nimbus is closed (opt-in)
- On an iPhone hotspot or in Low Data Mode, scheduled backups and kept-downloaded folders wait for a regular network
- Copy and sync between any two clouds or local folders, with a transfer queue, history, bandwidth limit and notifications; transfers say whether rclone verified them by checksum or only by size

**On your Mac**

- Menu bar panel, launch at login, and a menu-bar-only mode with no Dock icon
- Disconnect when idle; opening Nimbus or one of its drives in Finder connects again
- Send to Nimbus in other apps' Services menus, Nimbus in their Share menus, and Share… for cloud files in the browser
- Shortcuts actions: Run Backup, Copy Share Link, Keep Downloaded
- Updates from inside the app, signed and opt-in
- Downloads the official rclone build for you when none is installed
- Diagnostics: copy a sanitized system report, open the app's logs in Console

Not done yet (tracked in [issues](https://github.com/CasaVargas/Nimbus/issues); how Nimbus compares feature by feature is in the [parity report](docs/superpowers/reports/2026-11-11-feature-parity.md)):

- Column view, tabs and dual pane in the browser
- One Finder location for all your clouds ([#241](https://github.com/CasaVargas/Nimbus/issues/241)–[#244](https://github.com/CasaVargas/Nimbus/issues/244))

Design specs and per-phase exit gates live in [`docs/superpowers/specs/`](docs/superpowers/specs/).

## How it compares

Facts only, checked against vendor pages on 2026-11-11; "unverified" means we did not confirm it. Corrections welcome. The full comparison, against 15 apps, is in the [parity report](docs/superpowers/reports/2026-11-11-feature-parity.md).

| | Nimbus | Mountain Duck | ExpanDrive | Cyberduck | rclone |
|---|---|---|---|---|---|
| Price model | Free, source and signed builds alike | One-time license per major version; subscription on the Mac App Store | Free for personal use; subscription for business | Free (donations; paid on the Mac App Store) | Free |
| Open source | Yes, GPL-3.0-or-later | No | No | Yes, GPL-3.0 | Yes, MIT |
| UI | Native SwiftUI/AppKit | Native Cocoa over a Java core (unverified) | Unverified | Native Cocoa over a Java core (unverified) | Command line, plus `rclone gui` in a browser tab |
| Finder / mount | File Provider and NFS | File Provider and NFS | File Provider | No mounting; transfer client | FUSE (macFUSE) or NFS via `rclone mount` / `serve nfs` |
| Providers | Everything rclone supports (50+) | 19 protocols | 15 | About 15 protocols | 50+ |
| Reuses your rclone config | Yes | No | No | No | n/a |
| Scheduled backups with a preview | Yes | No | No | No (sync preview, no schedule) | With your own cron and `--dry-run` |

## Support development

Nimbus costs nothing: not the source, not the signed app, and that will not change. It is built by [Casa Vargas](https://casavargas.app), which pays for the time with two apps, each bought once and kept. If Nimbus is useful to you, the best way to say thanks is to try one of them:

- **[Beltr](https://beltr.app/?utm_source=github&utm_medium=readme&utm_campaign=nimbus)**: karaoke from the music you already own, on your TV, with every phone in the room as a mic and remote. Mac, Windows and Linux. $19.99 once, five songs free to try.
- **[OneScribe](https://apps.apple.com/us/app/onescribe-ai-note-scanner/id6756506734)**: a document scanner for iPhone and iPad that reads what it scans, with the AI running on the device. Free to scan; Pro is $9.99 once.

Stars, bug reports and pull requests are welcome too.

## Thanks

Nimbus is better for the people who build it with us:

- [@mgrupenhoff](https://github.com/mgrupenhoff): Combine Clouds, and making combine remotes work everywhere in the app and in Finder
- [@sklahr](https://github.com/sklahr): the German translation, external drive storage, and waiting on hotspots
- [@TrueBlueRoo](https://github.com/TrueBlueRoo), [@vikr01](https://github.com/vikr01) and everyone who files issues: reports and ideas that became fixes and features

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the build setup, test commands and the spec-first workflow, and [SECURITY.md](SECURITY.md) for how to report vulnerabilities privately. Participation is covered by the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

Nimbus is licensed under the GNU General Public License, version 3 or later (`SPDX-License-Identifier: GPL-3.0-or-later`). See [LICENSE](LICENSE). Copyright Casa Vargas LLC.

Nimbus is free, source and signed builds alike. Development is paid for by Casa Vargas's other apps; see [Support development](#support-development).

### Legacy

The original Tauri (Rust + React) build is end-of-life. Its sources and last working state are frozen on the [`tauri-eol`](https://github.com/CasaVargas/Nimbus/tree/tauri-eol) branch. See [`DEPRECATED.md`](DEPRECATED.md).
