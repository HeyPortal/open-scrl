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

![The Open-SCRL web editor with a Florida carousel open.](docs/images/web-editor.webp)

A free, open-source alternative to [SCRL](https://scrl.com), available as a web app for
desktop and phones and a native Mac app.
Lay your photos out across a row of slides, then export one file per slide in posting order.
The web editor uses Studio’s dark stage, floating tool and Properties cards,
lilac selection controls, and slide timeline on desktop, with touch sheets
on phones. It's early, so expect rough edges.
Create a carousel or pick up a saved project from the [home screen](docs/images/web-home.webp).

[Open the web app](https://heyportal.github.io/open-scrl/).

![The six slides exported from the sample project.](docs/images/export-strip.webp)

<sub>Slides 4 and 5 are one photo. Wide shots can span slides and line up at the seams.</sub>

- 25 grid layouts, with gap and margin you can change after the photos are in
- Text with outlines, shadows, gradients, and highlight boxes, in bundled,
  [imported, or Google fonts](docs/custom-fonts.md)
- Photo masks, borders, and blurred-photo backgrounds
- [Video trimming](docs/web-export.md#trimming-a-video) that keeps the original file whole
- Alignment and equal-spacing snapping while you drag
- [Media sorting and shape filters](docs/media-library.md) for finding photos in larger libraries
- [Export settings](docs/web-export.md) for PNG/JPEG, resolution, slide selection, and MP4 animations
- [HDR export](docs/web-photo-export.md) that keeps the bright highlights of iPhone and other HDR photos
- [Project backups](docs/web-photo-export.md) you can restore on another browser or device
- A phone preview of the feed, story, and profile grid crop

<table>
  <tr>
    <td width="62%"><img src="docs/images/web-grids.webp" alt="The photo grids panel." /></td>
    <td width="38%"><img src="docs/images/web-preview.webp" alt="The phone preview." /></td>
  </tr>
</table>

## What's new

[Open-SCRL 2.1 for Web](https://github.com/HeyPortal/open-scrl/releases/tag/web-v2.1.0):

- **HDR export.** Choose **HDR** in Export to keep the highlights of iPhone HEIC and
  HDR JPEG photos. It runs in the browser, including on GitHub Pages; nothing is
  uploaded. Slides without HDR photos save as standard JPEGs and animations as MP4.
- **Project backups.** **Backup project** saves an editable `.openscrl` file with
  your original photos; **Restore backup** on the home screen (in its ⋯ menu on a phone) opens it as a new project.
- **Fonts.** Import your own font files or download Google Fonts.
- **Faster MP4 export**, equal-spacing snapping, media sorting and filters, and
  haptics and swipe-to-add slides on phones.

[Open-SCRL for Mac 0.6.0](https://github.com/HeyPortal/open-scrl/releases/tag/macos-v0.6.0)
adds HDR export, links imported media instead of copying it, and brings shaped,
photo-aware seam blends, equal-spacing snapping, and media sorting. The
[2.0 release](https://github.com/HeyPortal/open-scrl/releases/tag/web-v2.0.0) was the
web redesign.

## On your phone

The web app has its own phone home screen and editor, with photo and grid tools in
bottom sheets. Drag layers to arrange them, pinch to zoom, use two fingers to scale
and rotate a selected layer, and double-tap text to type in place. Turn the phone
sideways to put the tools beside the canvas.

<table>
  <tr>
    <td width="50%"><img src="docs/images/mobile-home.png" alt="Phone home screen with carousel creation and saved projects." width="300" /></td>
    <td width="50%"><img src="docs/images/mobile-editor.png" alt="Phone editor with photo layers, text, and touch controls." width="300" /></td>
  </tr>
</table>

Export one slide or a whole carousel as downloaded files, or share them straight
from the export sheet where the browser supports it. Pull past the last slide to
add a new one, and feel light haptics as layers snap and select. The app saves
projects in the browser and waits for unfinished edits before offering an update.
[Mobile controls and limitations](./docs/mobile.md).

## Mac app

![A Florida carousel in Open-SCRL for Mac.](docs/images/mac-editor.webp)

A separate SwiftUI app in [`macos/`](./macos). Projects are `.openscrl` files, and it adds
Photos import, AirDrop sharing, Blend Photos for shaped, photo-aware joins between pictures,
and [HDR export](docs/mac.md#adaptive-hdr-still-export) to JPEG and HEIC.
[More details](./docs/mac.md).

[Download the latest DMG](https://github.com/HeyPortal/open-scrl/releases/latest) (macOS 27,
Apple silicon). Builds aren't notarized yet, so allow the first launch in
**System Settings ▸ Privacy & Security**.

[`desktop/`](./desktop) holds a prototype of the same app on [GPUI](https://www.gpui.rs/), with
its canvas and editing in Rust. It opens and saves the same projects, but isn't released yet, so
back up a project before trying it.

## Your data

The web app saves everything in your browser. **Clearing the site's data deletes your
projects**, so use **Backup project** in Export to keep a copy. The Mac app saves each
project in an `.openscrl` file with the photos and videos on its slides; the rest of its media library links to your original files
([media storage](docs/mac.md#media-storage)). Web backups and Mac projects both use
`.openscrl`, but the two apps can't open each other's files yet.

## Development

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

### Mac app

Open `macos/OpenSCRL.xcodeproj` in Xcode 27 on macOS 27 and run it, or build from the
command line:

```bash
cd macos
xcodebuild -project OpenSCRL.xcodeproj -scheme OpenSCRL -configuration Release -derivedDataPath build build
Scripts/make-dmg.sh   # package the build as macos/build/dmg/Open-SCRL-<version>.dmg
```

For a phone preview on the same network, open the Network URL printed by Vite.
Image imports and project storage also work at this HTTP preview address.

See [web updates and offline tools](docs/web-updates.md) for reload and caching behavior.
[AGENTS.md](./AGENTS.md) has a tour of the code. The [changelog](./CHANGELOG.md) lists
every Mac release, and web release notes are on the
[Releases page](https://github.com/HeyPortal/open-scrl/releases).

## Credits

The web screenshots use Florida photos from Wikimedia Commons, with
[photographer credits, source links, and licenses](docs/screenshot-credits.md).

The Mac screenshot uses Florida photos from Unsplash by
[John Maldonado](https://unsplash.com/photos/cATp9I27xsU),
[Jota](https://unsplash.com/photos/q5kqK2HHdfw),
[PhotoHound](https://unsplash.com/photos/zNR0WdLZ6vU),
[eileen byrne](https://unsplash.com/photos/fO6XJydV_tU),
[Edgar Serrano](https://unsplash.com/photos/DOqtBkdGCxg),
[Mark Jacquez](https://unsplash.com/photos/H9Tfe4uNJC8),
[Tom Forrest](https://unsplash.com/photos/cACNO2_m_ao),
[Younho Choo](https://unsplash.com/photos/dd7wQyXMKfo),
[Alexander Raissis](https://unsplash.com/photos/wVc2MReIMoU), and
[London Bridges](https://unsplash.com/photos/u4eO1h-n_TY).

## License

[MIT](./LICENSE); [screenshot imagery has separate licenses](docs/screenshot-credits.md).
The web app's HDR export loads libheif and libde265 (LGPL-3.0) on demand; their notices
ship in [`public/licenses/hdr-codecs.txt`](public/licenses/hdr-codecs.txt).
Not affiliated with SCRL or Instagram.
