# Nimbus marketing site

A single static page: `index.html`, `styles.css` and the images in `assets/`. No
build step, no dependencies, no cookies, and one small inline script: the
download counter under the hero (`#stats`). It reads the DMG download total and
the star count from `stats.json` on the repo's `badges` branch (via
raw.githubusercontent.com), which `.github/workflows/download-badge.yml` rebuilds
every 6 hours with `scripts/site-stats.sh`, so visitors never call GitHub's API
and its 60-an-hour unauthenticated limit can't hide the line. If that file can't
be read, the page falls back to asking the API itself. It shows the line only at
`data-min-downloads` (1,000) or more; stars are added at 100 or more. Without
scripts, or below the threshold, the line stays hidden and the page is unchanged.

The motion (the pinned paragraph whose sentences light in turn, windows that
grow into place, tiles that rise in) is CSS scroll timelines, in the last block
of `styles.css`. It sits inside `@supports (animation-timeline: view())` and
`prefers-reduced-motion: no-preference`, so a browser without scroll timelines,
or a reader who asked for less motion, gets the same page standing still. Keep
it that way: the page above that block must be complete on its own.

App screenshots are rendered from demo data, never from a real configuration:
the previews in `Nimbus/Nimbus/Views/Debug/SiteScreenshots.swift` draw the real
views at 2x, one preview per file name. Render each in Xcode, save the PNG to
`docs/screenshots/`, and convert it for the site with
`cwebp -q 90 -alpha_q 100 name.png -o site/assets/name.webp`.

Contributor avatars in the credits are copied into `assets/people/` (240 px
WebP), so the page makes no request to GitHub. The two alerts in the safety
chapter are drawn in CSS with the app's own words; keep them in step with
`BrowserViewModel` and `KeepEditsAlert`.

Visits are counted by the self-hosted Plausible at `analytics.jonvargas.net`,
under the site `casavargas.app` (filter by page `/nimbus/`). It sets no cookies.
The three download links carry `plausible-event-name=Nimbus+Download` and a
`plausible-event-position` (nav, hero, footer), so a click shows as a
"Nimbus Download" event. Plausible ignores localhost, so this can only be checked
on the live page: a visit should `POST /api/event` and get a 202. The privacy
section says the page does this; keep the two in step.

Preview locally:

```bash
python3 -m http.server 8080 --directory site
```

Deploy by copying the folder anywhere that serves static files (GitHub Pages,
Cloudflare Pages, the casavargas.github.io repo under `/nimbus/`).

Copy rules, carried over from the casavargas.app product page: no price (only the
model), no "sandboxed", no "bundles rclone", no performance numbers, no Mac App
Store, no roadmap item described as if it shipped, no em dashes. The page names no
version: every download link goes to `releases/latest`, so publish the page only
once the latest release has what the page shows.

## Screenshot tour

The hero uses native radios. Keep each input, label and full-size link adjacent
so the checked selector shows one window even without JavaScript. Use the
window-grid and window-transfers previews in SiteScreenshots.swift in addition
to Home, Files, Gallery and Backups. Check arrow keys, full-size links and the
two rows of controls at phone widths. Refresh the Home image in the share card
and the CasaVargas homepage, and the Files image in its Nimbus case study.
