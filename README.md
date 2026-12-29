<p align="center">
  <img src="./docs/images/logo.png" alt="Open-SCRL logo" width="100" height="100" />
</p>

<h1 align="center">Open-SCRL</h1>

<p align="center">
  Photo carousels and grids for socials, made on your own device.<br />
  No account, no subscription, nothing uploaded.
</p>

<p align="center">
  <a href="https://github.com/HeyPortal/open-scrl/actions/workflows/ci.yml"><img src="https://github.com/HeyPortal/open-scrl/actions/workflows/ci.yml/badge.svg" alt="CI status" /></a>
  <a href="https://github.com/HeyPortal/open-scrl/releases"><img src="https://img.shields.io/github/v/release/HeyPortal/open-scrl?include_prereleases&filter=web-v*&label=web%20release" alt="Latest web release" /></a>
  <a href="https://github.com/HeyPortal/open-scrl/releases"><img src="https://img.shields.io/github/v/release/HeyPortal/open-scrl?include_prereleases&filter=macos-v*&label=mac%20release" alt="Latest Mac release" /></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-8b5cf6.svg" alt="MIT license" /></a>
</p>

![Two photos blended across a pair of slides in Open-SCRL for Mac.](docs/images/mac-editor.webp)

A free, open-source alternative to [SCRL](https://scrl.com). Lay your photos out across a
row of slides, then export one file per slide in posting order. There's a Mac app, and a
web app for everything else, phones included. It's early, so expect rough edges.

| | |
| --- | --- |
| **Mac** | [Download Open-SCRL for Mac](https://github.com/HeyPortal/open-scrl/releases/tag/macos-v0.8.0). Needs macOS 27 and Apple silicon. |
| **Web and phones** | [Open the web app](https://heyportal.github.io/open-scrl/). Nothing to install, and it works offline after the first visit. |

![Seven slides exported from the sample project.](docs/images/export-strip.webp)

<sub>Slides 2 and 3 are one photo. Wide shots can span slides and line up at the seams.</sub>

- 25 grid layouts, with gap and margin you can change after the photos are in
- Text with outlines, shadows, gradients, and highlight boxes
- Photo masks, borders, and blurred-photo backgrounds
- Video trimming that keeps the original file whole
- Alignment and equal-spacing snapping while you drag
- PNG, JPEG, and HDR photos, and MP4 for slides that move
- A phone preview of the feed, story, and profile grid crop

## Mac app

The canvas is built in Rust on [GPUI](https://www.gpui.rs/), under Liquid Glass panels. It
opens the projects you already have.

- **A faster canvas.** On a 20-slide test project, resizing a photo runs at 120 frames a second
  instead of about 60, and moving one takes about a sixth of the processor time.
- **It saves as you go.** Every project has its own window, **File ▸ Revert To…** goes back
  to an earlier version, and unsaved work comes back after a crash.
- **Blend Photos** joins pictures across slides, matching their light and color and keeping
  people whole. **Double Exposure** shows two photos or videos through each other.
- **At home on a Mac.** Import from Photos, share with AirDrop, and export
  [HDR](docs/mac.md#adaptive-hdr-still-export) JPEG and HEIC.

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-text.webp" alt="The Text panel beside a slide with a large title over palm trees." /></td>
    <td width="50%"><img src="docs/images/mac-grids.webp" alt="The Photo Grids panel beside a three-photo grid of Miami Beach hotels." /></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/images/mac-welcome.webp" alt="The welcome window with canvas sizes and recent projects." /></td>
    <td width="50%" align="center"><img src="docs/images/mac-preview.webp" alt="A slide in the phone preview." width="300" /></td>
  </tr>
</table>

Builds aren't notarized yet, so allow the first launch in
**System Settings ▸ Privacy & Security**. The [Mac guide](docs/mac.md) covers installing,
blending, and where your media is kept.

## Web app

![The web editor with one photo spanning two slides.](docs/images/web-editor.webp)

The [web app](https://heyportal.github.io/open-scrl/) runs entirely in your browser. It has the
same grids, text, masks, and video trimming, plus
[imported and Google fonts](docs/custom-fonts.md), [HDR export](docs/web-photo-export.md),
and [backups](docs/web-photo-export.md) you can restore in another browser.

<table>
  <tr>
    <td width="68%"><img src="docs/images/web-grids.webp" alt="The photo grids panel." /></td>
    <td width="32%"><img src="docs/images/web-preview.webp" alt="The phone preview." /></td>
  </tr>
</table>

### On your phone

Phones get their own home screen and editor. Drag layers to arrange them, pinch to zoom, use
two fingers to scale and rotate, and double-tap text to type in place. Turn the phone
sideways to put the tools beside the canvas.

<table>
  <tr>
    <td width="25%"><img src="docs/images/mobile-home.webp" alt="Phone home screen with saved projects." /></td>
    <td width="25%"><img src="docs/images/mobile-editor.webp" alt="Phone editor with the slide strip and tools." /></td>
    <td width="25%"><img src="docs/images/mobile-grid.webp" alt="Choosing a photo grid on a phone." /></td>
    <td width="25%"><img src="docs/images/mobile-export.webp" alt="The phone export page." /></td>
  </tr>
</table>

Export downloads your slides, or shares them straight to another app where the browser
supports it. [Mobile controls and limitations](docs/mobile.md).

## What's new

**[Open-SCRL for Mac 0.8.0](https://github.com/HeyPortal/open-scrl/releases/tag/macos-v0.8.0)**
adds Double Exposure, better blends, and 3:4, 4:3, 3:2, and 16:9 canvas sizes, and fixes keys
typing twice. Every Mac release is in the [changelog](./CHANGELOG.md).

**[Open-SCRL 2.2 for Web](https://github.com/HeyPortal/open-scrl/releases/tag/web-v2.2.0)**
trims videos and overhauls the phone editor: a full-screen export page, an edge-to-edge
preview, slide design with live grid spacing, and renaming, duplicating, and backing up
projects from the home screen. Older notes are on the
[Releases page](https://github.com/HeyPortal/open-scrl/releases).

## Your data

Nothing is uploaded, so your projects are only where you made them.

- **Mac:** each project is an `.openscrl` file with the photos and videos on its slides. The
  rest of its library [links to your original files](docs/mac.md#media-storage).
- **Web:** projects live in your browser. **Clearing the site's data deletes them**, so use
  **Backup project** in Export to keep a copy.

Web backups and Mac projects both end in `.openscrl`, but the two apps can't open each
other's files yet.

## Development

[AGENTS.md](./AGENTS.md) has a tour of the code.

### Web app

You need [Bun](https://bun.sh) 1.4 or later and Node 22.12 or later. Bun installs
packages and runs the scripts; Vite, Vitest, and Playwright still run on Node.

```bash
git clone https://github.com/HeyPortal/open-scrl.git
cd open-scrl
bun install
bun run dev        # http://localhost:5173
```

To build and check the production app:

```bash
bun run build      # typecheck and build into dist/
bun run preview    # serve dist/ locally
bun run verify     # typecheck, lint, unit tests, build, and bundle size check
```

Browser tests use Playwright with Chromium. Install the browser once, then run them:

```bash
bunx playwright install --with-deps chromium
bun run test:e2e   # editor tests against the dev server
bun run test:pwa   # production offline and update checks
```

See [Browser testing](docs/testing.md) for focused runs, stress checks, reports,
and viewing failure traces with Bun.

See [Hosting](docs/hosting.md) for GitHub Pages deployment and other static hosts.

Run unit tests with `bun run test`, not `bun test`: the latter starts Bun's own test
runner instead of Vitest.

HDR export works entirely in the browser. On macOS, `bun run dev` also mounts an
optional Swift helper for the few HDR formats the browser can't read; check it with
`bun run test:hdr`. Hosted builds never call it. See [Photo export](docs/web-photo-export.md).

For a phone preview on the same network, open the Network URL printed by Vite.
Image imports and project storage also work at this HTTP preview address.
See [web updates and offline tools](docs/web-updates.md) for reload and caching behavior.

### Mac app

You need macOS 27, Xcode 27 with its Metal toolchain, and [Rust](https://rustup.rs).

```bash
cd desktop
cargo test --release
./package-mac.sh dev   # target/release/Open-SCRL Dev.app, with its own settings
```

[`desktop/`](./desktop) holds the app. It also compiles Swift files from
[`macos/`](./macos), the earlier SwiftUI app, for drawing, exporting, and reading projects.
[How it fits together](desktop/README.md).

## Credits

The Mac app's canvas runs on [GPUI](https://www.gpui.rs/) by Zed Industries.

The screenshots use Florida photos by the National Park Service, the U.S. Fish and Wildlife
Service, the USDA, Carol M. Highsmith, Diana Feil, and Elbert Hampton, all in the public domain or
CC0. [Each photo and its source](docs/screenshot-credits.md).

## License

[MIT](./LICENSE). The Mac app includes the licenses of the Rust packages it's built with, under
**Help ▸ Third-Party Licenses**. The web app's HDR export loads libheif and libde265 (LGPL-3.0)
on demand; their notices ship in
[`public/licenses/hdr-codecs.txt`](public/licenses/hdr-codecs.txt).
Not affiliated with SCRL or Instagram.
