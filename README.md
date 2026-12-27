<p align="center">
  <img src="docs/screenshots/app-icon.png" width="128" alt="Nimbus app icon">
</p>

<h1 align="center">Nimbus</h1>

<p align="center">
  <strong>Every cloud you use. One window.</strong><br>
  Browse files in Nimbus or Finder, copy between clouds and schedule backups on your Mac.
</p>

<p align="center">
  <a href="https://github.com/CasaVargas/Nimbus/releases/latest"><strong>Download for macOS</strong></a>
  &nbsp;·&nbsp;
  <a href="#install">Homebrew</a>
  &nbsp;·&nbsp;
  <a href="#what-it-does">Screenshots</a>
  &nbsp;·&nbsp;
  <a href="https://casavargas.app/nimbus/">Website</a>
  &nbsp;·&nbsp;
  <a href="docs/releases/">Release notes</a>
</p>

<p align="center">
  <a href="https://github.com/CasaVargas/Nimbus/actions/workflows/ci.yml"><img src="https://github.com/CasaVargas/Nimbus/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/CasaVargas/Nimbus/releases"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2FCasaVargas%2FNimbus%2Fbadges%2Fdownloads.json" alt="Downloads"></a>
  <a href="https://github.com/CasaVargas/Nimbus/stargazers"><img src="https://img.shields.io/github/stars/CasaVargas/Nimbus?style=flat" alt="GitHub stars"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B-blue" alt="macOS 15+">
  <img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="GPL-3.0-or-later">
</p>

<p align="center">
  <img src="site/assets/window-home.webp" width="900" alt="The Nimbus window on Home: a sidebar of clouds with capacity bars, how much is free across all of them, a storage ring, and a card per cloud with its status in plain words. Demo data.">
</p>

<p align="center">
  Free and open source. From the studio behind <a href="https://beltr.app/?utm_source=github&utm_medium=readme&utm_campaign=nimbus">Beltr</a> and <a href="https://apps.apple.com/us/app/onescribe-ai-note-scanner/id6756506734">OneScribe</a>, which <a href="#support-development">pay for it</a>.
</p>

## What it does

### Every cloud in one window

Connect Google Drive, OneDrive, Dropbox, S3, your NAS and [more than 50 providers through rclone](https://rclone.org). Home adds up your free space and shows which accounts need attention. The sidebar keeps each cloud’s capacity and connection status visible as you browse.

[Browse files](#a-browser-that-behaves-like-finder) · [Follow transfers](#copy-between-clouds) · [Open in Finder](#your-clouds-in-finder) · [Preview a backup](#backups-you-can-check-first)

**Forgot where you saved a file?** Search once to see matches grouped by cloud.

<p align="center">
  <img src="site/assets/search.webp" width="760" alt="Search results grouped by cloud: two files named Lease in Personal, one in Dropbox, Photo Archive still searching, and Work asking for a sign-in before it can be searched. Demo data.">
</p>

### A browser that behaves like Finder

Sort by name, modification date or size. The **On this Mac** column tells you which files are already local. Type to jump to a file, press Space for Quick Look or drag a selection onto another cloud in the sidebar.

<p align="center">
  <img src="site/assets/window-files.webp" width="900" alt="Personal at 64% capacity in the sidebar, with a PDF selected in Files and its cloud status visible. Demo data.">
</p>

<details>
<summary><strong>Grid</strong> · Find a file by its icon</summary>

<img src="site/assets/window-grid.webp" width="900" alt="Blue folders, green spreadsheets, red PDFs and purple photos in a grid. Demo data.">

</details>

<details>
<summary><strong>Gallery</strong> · Flip through a folder of photos</summary>

<img src="site/assets/window-gallery.webp" width="900" alt="A landscape preview above a filmstrip of images, documents and a video. Demo data.">

</details>

### Copy between clouds

Choose **Copy To** on a cloud or start **Copy Between Clouds** from Home. Open **Transfers** to follow each job by source, destination and progress while you keep browsing.

<p align="center">
  <img src="site/assets/window-transfers.webp" width="900" alt="A photo folder copying to Photo Archive, a presentation uploading and a video downloading. Each transfer has its own progress bar. Demo data.">
</p>

### Your clouds in Finder

Each cloud can appear in Finder's sidebar, or all of them under one All Clouds location. Files download when you open them, Keep Downloaded pins the ones you need offline, and photos and PDFs get thumbnails before they are downloaded. Prefer a classic mount? NFS network drives are there too.

<p align="center">
  <img src="docs/screenshots/finder-thumbnails.png" width="640" alt="A Finder window on Nimbus - Personal in the sidebar: folders, photos and documents with thumbnails, each with a cloud mark showing it has not been downloaded. Demo data, drawn pictures.">
</p>

<p align="center">
  <img src="docs/screenshots/settings-finder.png" width="640" alt="Settings, Finder pane: each cloud with whether it is shown in Finder, switches for showing new clouds in Finder and opening Nimbus when a drive is used, and the defaults for network drives. Demo data.">
</p>

### Backups you can check first

Back up a folder or a cloud to another cloud on a schedule. Before the first run, a preview lists what will be copied, replaced and removed. A versions folder keeps what a backup replaces, and a removal limit stops a run that would delete more than you expect.

<p align="center">
  <img src="site/assets/window-backups.webp" width="900" alt="The Backups screen: four backups, one running at 45 percent, two finished, and one waiting for its preview to be approved. Demo data.">
</p>

<p align="center">
  <img src="site/assets/backup-preview.webp" width="560" alt="A backup's preview before its first run: 12 files will be copied, 2 replaced and 1 removed, with the list of files and buttons to approve. Demo data.">
</p>

### Add a cloud without reading rclone's docs

Pick a service, answer the questions rclone asks, sign in. Nimbus drives rclone's own setup, so a backend that rclone adds works without an app update. Guided setups cover an encrypted folder inside any cloud, combining clouds into one, and your own Google sign-in for Google Drive.

<p align="center">
  <img src="site/assets/add-cloud.webp" width="400" alt="The Add Cloud sheet: three steps, a search field over 73 services, Popular tiles for Google Drive, OneDrive, Dropbox, iCloud Drive, Box, pCloud, Proton Drive and MEGA, then S3, Backblaze B2, SFTP and WebDAV, above the full list.">
  <img src="site/assets/encrypted-folder.webp" width="378" alt="The New Encrypted Folder sheet: a cloud and folder to encrypt, a name, a password entered twice, and a warning that nobody can recover the files if the password is forgotten. Demo data.">
</p>

### Private by design

No account, no sign-in to Nimbus, no telemetry. rclone does all the cloud traffic, straight from your Mac to your provider. Nimbus itself goes online for two things, both only if you ask: to download rclone for you (from rclone.org, checked against rclone's published checksums), and to look for a new version on GitHub.

<details>
<summary><strong>The full feature list</strong></summary>

<br>

Nimbus speaks English, Spanish and German, and follows your Mac's language.

**Browse**

- List, icon and Gallery views, Finder-style multi-select, column sorting, type-to-select, Quick Look, drag and drop within and across clouds
- Search file names across every cloud at once
- Compare two folders and see what is only on one side or different
- Version history in the inspector for S3 and Backblaze B2, with restore and download
- Home: free space across all your clouds and each cloud's status in plain words
- Deleting asks first, and renaming to a name that is taken is refused instead of replacing the other file

**Clouds**

- Guided Add Cloud driven by rclone's own config state machine, so new backends need no app changes
- Combine Clouds: merge clouds you already have into one, with a folder for each
- New Encrypted Folder: a guided setup for an encrypted folder inside any cloud
- Your own Google sign-in for Google Drive, with a step-by-step setup, so folders stop timing out on rclone's shared ID
- Sign-ins locked with the Keychain (opt-in, [see below](#sign-ins-and-the-keychain))

**Finder**

- Finder integration through the File Provider extension (requires a signed build): files download on demand, Keep Downloaded pins them, photos and PDFs get thumbnails before they are downloaded, and changes made elsewhere show up within about a minute in folders you are working in (about ten minutes elsewhere)
- One Finder location for all your clouds, with a folder for each, or one location per cloud
- Keep Finder drives' downloaded files on an external encrypted APFS drive instead of your Mac's disk
- See how much space downloads take on each Finder drive, and remove them by hand or by rule: files unused for 7, 30 or 90 days, or a size limit per drive
- Copy Share Link in Finder and the inspector, with expiry and Stop Sharing where the service supports them (rclone 1.76 or later)
- Finder badges for pinned files and failed uploads; Spotlight finds cloud files by name in the folders you have opened
- Deleting in Finder spares a file that changed on another device since this Mac last saw it
- Finder's `.DS_Store`, `._` and `.localized` files stay on your Mac instead of cluttering your clouds
- NFS network drives with auto-mount and restore on launch, if you prefer a classic mount

**Backups and transfers**

- Backups on a schedule, from a folder or a cloud to another cloud or folder, with a preview before the first run, exclude lists, a versions folder for replaced and removed files, and a removal limit
- Backups that keep running while Nimbus is closed (opt-in)
- On an iPhone hotspot or in Low Data Mode, scheduled backups and kept-downloaded folders wait for a regular network
- Copy and sync between any two clouds or local folders, with a transfer queue, history, bandwidth limit and notifications; transfers say whether rclone verified them by checksum or only by size
- Open restic repositories on any of your clouds: browse snapshots by date, computer or folder and restore files from them. Read-only, and needs [restic](https://restic.net) 0.17 or later (`brew install restic`)
- Sync stops before removing more than 100 files unless you raise the limit, and follows your choice for existing files: Keep Both, Skip or Replace

**On your Mac**

- Menu bar panel, launch at login, and a menu-bar-only mode with no Dock icon
- Disconnect when idle; opening Nimbus or one of its drives in Finder connects again
- Send to Nimbus in other apps' Services menus, Nimbus in their Share menus, and Share… for cloud files in the browser
- Shortcuts actions: Run Backup, Copy Share Link, Keep Downloaded
- Updates from inside the app, signed and opt-in
- Downloads the official rclone build for you when none is installed
- Diagnostics: copy a sanitized system report, open the app's logs in Console

**Not done yet** (tracked in [issues](https://github.com/CasaVargas/Nimbus/issues)): column view, tabs and dual pane in the browser.

</details>

## Install

Download the latest signed and notarized DMG from the [Releases](https://github.com/CasaVargas/Nimbus/releases/latest) page (`Nimbus-<version>.dmg`, with a `.sha256` beside it), open it, and drag Nimbus to Applications.

Or with [Homebrew](https://brew.sh), which installs that same DMG:

```bash
brew trust --tap casavargas/tap && brew tap CasaVargas/tap && brew install --cask nimbus
```

`brew trust` is Homebrew 7's one-time approval for a tap outside Homebrew's own. Nimbus updates itself once you turn that on, so `brew upgrade` leaves it alone.

**Requirements**

- macOS 15 (Sequoia) or later, Apple Silicon or Intel
- rclone: Nimbus uses your Homebrew rclone (`brew install rclone`) if you have one, or offers to download the official build on first launch (the path is configurable in Settings > Advanced)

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

## Already use rclone?

Nimbus does not reimplement cloud providers. It starts your own rclone as a local daemon and talks to its RC API over loopback, with rclone's own config format. The remotes you already have show up when you open the app, and you can keep using the `rclone` command line alongside it.

### Sign-ins and the Keychain

rclone keeps sign-in tokens and access keys in `rclone.conf`, in plain text. Settings > Advanced > **Lock with Keychain** encrypts that file with rclone's own config encryption. The password is random, lives in your login Keychain (item `app.casavargas.nimbus`, account `rclone-config`) and is handed to rclone as a command, so it never appears on a command line or in an environment.

It is off by default. Once it is on, the `rclone` command line needs this, for example in `~/.zshrc`:

```sh
export RCLONE_PASSWORD_COMMAND='/usr/bin/security find-generic-password -s app.casavargas.nimbus -a rclone-config -w'
```

Turning it off decrypts the file again. Keep the Keychain item while the file is locked: without it, the file can't be opened.

## Under the hood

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

One third-party Swift package: [Sparkle](https://sparkle-project.org), for updates. A pre-build lint fails the build if another is added. Design specs live in [`docs/superpowers/specs/`](docs/superpowers/specs/).

<details>
<summary><strong>Build from source</strong></summary>

<br>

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

</details>

## Support development

Nimbus costs nothing: not the source, not the signed app, and that will not change. It is built by [Casa Vargas](https://casavargas.app), which pays for the time with two apps, each bought once and kept. If Nimbus is useful to you, the best way to say thanks is to try one of them:

- **[Beltr](https://beltr.app/?utm_source=github&utm_medium=readme&utm_campaign=nimbus)**: karaoke from the music you already own, on your TV, with every phone in the room as a mic and remote. Mac, Windows and Linux. $19.99 once, five songs free to try.
- **[OneScribe](https://apps.apple.com/us/app/onescribe-ai-note-scanner/id6756506734)**: a document scanner for iPhone and iPad that reads what it scans, with the AI running on the device. Free to scan; Pro is $9.99 once.

Stars, bug reports and pull requests are welcome too.

Also free and open source from Casa Vargas: [Deckle](https://github.com/CasaVargas/deckle), a morning newspaper for your Kindle, Kobo or reMarkable, built on your own computer; [DebridDownloader](https://github.com/CasaVargas/DebridDownloader), a desktop client for Real-Debrid, TorBox, Premiumize and AllDebrid; and [Unanchored](https://github.com/CasaVargas/Unanchored), which keeps a stock AnkerMake M5 3D printer usable without the vendor's servers (experimental).

## Thanks

Nimbus is better for the people who build it with us:

- [@mgrupenhoff](https://github.com/mgrupenhoff): Combine Clouds, and making combine remotes work everywhere in the app and in Finder
- [@sklahr](https://github.com/sklahr): the German translation, external drive storage, waiting on hotspots, and the review of 1.9.0 behind the safeguards in 1.9.1
- [@TrueBlueRoo](https://github.com/TrueBlueRoo), [@vikr01](https://github.com/vikr01) and everyone who files issues: reports and ideas that became fixes and features

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) for the build setup, test commands and the spec-first workflow, and [SECURITY.md](SECURITY.md) for how to report vulnerabilities privately. Participation is covered by the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

Nimbus is licensed under the GNU General Public License, version 3 or later (`SPDX-License-Identifier: GPL-3.0-or-later`). See [LICENSE](LICENSE). Copyright Casa Vargas LLC.

The original Tauri (Rust + React) build is end-of-life. Its sources were removed from `main` in November 2026; the last state is kept in the history at [`legacy/tauri` as of `f29ec38`](https://github.com/CasaVargas/Nimbus/tree/f29ec387a461518a1ed05575968f131a9b73d422/legacy/tauri). See [`DEPRECATED.md`](DEPRECATED.md).
