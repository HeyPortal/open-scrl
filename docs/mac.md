# Open-SCRL for Mac: the details

The longer version of the [README](../README.md)'s Mac section: installing and building,
how seam blending and rendering work, and the scripts that check both.

## Installing

Download `Open-SCRL-<version>.dmg` from [Releases](https://github.com/HeyPortal/open-scrl/releases)
and drag the app to Applications. It needs macOS 27 on Apple silicon. Builds are
ad-hoc signed and not notarized, so macOS blocks the first launch: click **Open Anyway** in
**System Settings ▸ Privacy & Security**, or run:

```bash
xattr -dr com.apple.quarantine /Applications/Open-SCRL.app
```

### Updates

Open-SCRL checks [GitHub Releases](https://github.com/HeyPortal/open-scrl/releases) for new
Mac builds when the app opens and every 24 hours while it stays open, and shows a banner when
one is ready. Choose **Open-SCRL ▸ Check for Updates…** (or search for it in `⌘ K`) to check
at any time, or turn automatic checks off in **Settings ▸ Updates**.

Before installing, Open-SCRL verifies the downloaded disk image against the release's
`SHA256SUMS.txt`, checks the app's bundle metadata and code signature, saves any open
projects, and relaunches into the new version. If the running app can't be replaced in place
(for example on a read-only volume or in a dev build), Open-SCRL saves the verified disk
image to Downloads so you can drag it to Applications yourself. Update checks only fetch
public GitHub Release metadata and never upload project data.

### Coming from 0.6 or earlier

Version 0.7 replaces the earlier app and keeps its settings. Save any untitled project before
you update, because projects that were never saved aren't carried over. macOS asks for access
to your Photos library again the first time a project needs it.

## Building

Requires macOS 27, Xcode 27 with its Metal toolchain
(`xcodebuild -downloadComponent MetalToolchain`), and [Rust](https://rustup.rs).

```bash
cd desktop
./package-mac.sh dev   # target/release/Open-SCRL Dev.app
./package-mac.sh       # target/release/Open-SCRL.app, built from scratch for a release
./make-dmg.sh          # target/dmg/Open-SCRL-<version>.dmg
```

**Open-SCRL Dev** keeps its settings, recent projects, and unsaved projects apart from an
installed Open-SCRL, so use it while you work on the code.
[`desktop/README.md`](../desktop/README.md) describes the code.

## Working in the app

- Each project is an `.openscrl` package you can rename, move, back up, or share, even while
  it's open. **Rename…**, **Move To…**, and **Duplicate** are in the **File** menu. The
  `project.json` inside uses the same schema as the web app.
- Each project opens in its own window, and edits are saved about two seconds after you make
  them. **File ▸ Revert To…** lists earlier versions, which macOS keeps on Mac-format disks.
  A project you haven't saved yet opens again if the app stops unexpectedly.
- `⌘ K` opens the command palette, which searches every command, grid layout, and canvas size.
- Move, resize, and rotate with smart guides. Option-drag duplicates. Double-click text to
  type in place, or a photo to reposition its crop. Pinch or `⌘`-scroll to zoom, Space-drag
  to pan. Copy and paste layers and images, and drag photos in from Finder.
- Drop photos or videos on the Dock icon to start a carousel with them in the
  sidebar's media library, ready to place on slides.
  Import straight from your Photos library, HEIC included.
- Export to a folder or ZIP as PNG, JPEG, or HEIC at 1× or 2×. Slides with GIFs or videos
  render to H.264 MP4 faster than real time. **Share Carousel** sends every slide with
  AirDrop, Messages, or Mail.
- Trim a video to the part you want: select it and choose **Trim Video…** in the inspector,
  right-click menu, or **Arrange** menu. Drag the handles, slide the whole clip, or type exact
  times. The original isn't cut, so **Use Full Video** brings the rest back, and each layer
  keeps its own trim. Projects use the same trim on the web and the Mac.
- Dragging a filmstrip slide into Finder, Messages, or Mail creates a full-resolution PNG;
  animated slides use their first frame. Moving and resizing snap to alignment guides and to
  equal gaps between layers, with labelled markers on the equal gaps. Snapping gives a trackpad
  haptic tap. Exports show progress on the Dock icon, and long video exports can notify you
  when they finish in the background. Notification permission is requested the first time you confirm a video
  export or share.
- Shortcuts are in the menu bar and in **Help ▸ Keyboard Shortcuts** (`⌘ /`). `⌥ ⌘ P` opens
  the phone preview and `⇧ ⌥ ⌘ P` opens it full screen.

Set **Gap between photos** and **Outer margin** in Photo Grids before choosing a layout.
After adding photos, select the slide and use the inspector's **Photo Grid** section to
adjust the spacing. The link control makes gap and margin equal, with a limit that fits
the layout. **Apply to All N Slides** copies the spacing to every slide with a grid while
keeping each slide's layout. Frames moved or resized by hand stay in place; choose
**Re-attach Moved Slots** to return them to their grid cells. Grid settings are saved with
the project, and spacing changes support undo.

The **Media** sidebar can sort filenames naturally or group by file type. Combine
**Square**, **Vertical**, and **Horizontal** to filter by shape; no shape selected
shows everything. The sort and filters stay in the current window's session,
without changing the project or undo history. See [media sorting and filtering](media-library.md).

## Media storage

Importing doesn't copy your photos. The media library links to the originals, and a
project stores only what it needs:

- Photos and videos on a slide (in a layer or a slide background, hidden or not) are saved
  inside the `.openscrl` file, so the project opens anywhere and shares with AirDrop.
- Everything else in the library is saved as a link to the original. Links follow files
  you move or rename on the same disk.
- Items from your Photos library link to Photos. Open-SCRL asks for Photos access the first
  time it needs to show or reload one; links to Photos only work on the Mac they were made
  on.
- Pasted images and files dragged in from temporary places, such as a browser or Mail,
  have no original to link to. They're kept only while they're on a slide.

Media tiles show a link badge for linked items and a warning when an original can't be
found, for example on a disconnected drive. Right-click a tile to **Show in Finder** or
**Locate Original…**; locating one also relinks other missing files from that folder when
their contents match. Importing an original again relinks it too.

When a photo leaves your slides, its stored copy is removed at the next save, as long as
the original can be found. If it can't, the copy stays.

Projects from earlier versions keep every copied photo. When some aren't on a slide, the
Media sidebar shows their size and a **Remove Unused Copies…** button. Removing them
can't be undone; files elsewhere on your Mac aren't affected. Earlier versions of
Open-SCRL show linked items as missing, and saving there drops the links.

## Seam blending

Select two or more photo or video layers and choose **Arrange ▸ Blend Photos**, or choose a partner
in a photo's **Seam Blend** inspector. The photos become a **Blend Group** with a join
between each neighboring pair. Touching layers get a small overlap without changing
their aspect ratios. **Automatic** chooses **Seamless** for shared scenes or **Soft** for
different scenes; either style can be selected manually. Seamless aligns and color-matches
regions along the join, while Soft blends several levels of detail and keeps each photo's
colors away from the join. Its **Match Light** setting brings the photo's light and color
toward its partner's near the seam, without lifting blacks or dimming whites. The original
media is never changed.

Click a blend to select and move or resize the whole group. Its inspector includes a photo
strip, **Add Photo**, group style controls, and a **Photo Pair** chooser for tuning one join
while keeping the group selected. Select a photo in the strip to crop or replace it; press
Escape to return to the group. **Separate Photos** removes the effects and ungroups the
photos in one undoable step. Existing adjacent linked photos become a blend group when selected.

Each join has its own controls:

- **Shape.** Pick **Straight**, **Diagonal**, **Arc**, **Wave**, or **Sweep**, then fine-tune
  **Tilt**, **Curve**, **Wave**, and **Taper**. Shapes are measured against the overlap, so a
  full tilt always runs corner to corner. **Overlap** moves the photo, and every later photo
  in the blend, to give a shape more room, then matches the join again in the same undo
  step. **Flip Shape** mirrors the tilt, curve, and taper. A Blend Group's **All Shapes**
  applies one shape to every join.
- **Edge.** Choose **Clean**, **Organic** (drifts like mist), **Brush** (dry, bristly
  strokes), **Grain** (a fine dissolve), **Glow**, or **Light Leak** (warm light along the
  seam, like film that was opened early). Textured edges have **Roughness**,
  **Texture Size**, and **Vary Texture**, which draws a new variation of the texture and
  wave. Textures stay attached to the photo at every zoom and export size.
- **Photo Aware.** **Protect People and Objects** keeps subjects found by **Update Match**
  whole, in the photo they belong to. The cut also routes around them. **Adaptive Width**
  widens the transition through calm areas, like sky and water, and tightens it through
  detail. **Light and Shadow** lets darker areas win near the seam, so a silhouette stands in
  front of the other photo's sky, or lets brighter areas win.
- **Match.** Width and position sit with the blend style. **Color and Alignment** holds the
  blended side, color strength, detail following, and alignment. Seamless can match colors
  **Near Seam** or across the **Whole Photo**.

New blends turn on both photo-aware options. Matching runs Vision's subject and person
segmentation once, on each photo in its own frame, and saves small masks with the join.
Playback and export never run Vision. Existing saved blends keep their original appearance
until the blend settings or either photo's geometry are edited, or **Update Match** is
used. Blends from 0.4 to 0.7 keep their Brush and Glow when they only move. The oldest open with a straight seam and photo awareness off. The upgrade and edit undo
together. Keep the foreground directly above its partner in Layers for the new effects; an
intervening visible layer uses the original feather to preserve it.

### Double exposure

Select two photos or videos and choose **Arrange ▸ Double Exposure** (`⌥ ⌘ B`), or switch a
join from **Seam** to **Double Exposure** in its inspector. Photos that don't share most of
their area are lined up in one frame first. Doing it again on a double exposure separates it.

- **Film** adds the light of both photos, **Screen** brightens, **Lighten** keeps the lighter
  photo at every point, **Multiply** darkens, and **Overlay** adds contrast.
- **Mix** favors the top or bottom photo. **Silhouette** deepens the photo beneath, so the top
  one gathers in its dark shapes. **Top Photo Color** goes down to black and white, and
  **Fade Edges** softens the edges of the area they share.
- **Show Top Photo** limits the top photo to the people and objects in the photo beneath, or to
  everything around them. They're found when the photos are joined, and stay with their photo
  when either one moves.
- **Line Up** gives the top photo the frame of the one beneath, and **Swap** trades their places.

Select one photo to move, resize or crop it inside the exposure. Older versions of Open-SCRL
draw a double exposure as an ordinary blend.

### Matches

Moving the whole group preserves its matches; uniform group resizing also scales them.
Choose **Update Match** after changing an individual photo's placement, crop, or mask.
**Update All Matches** analyzes every join together. Automatic alignment needs
shared scene detail; **Align X/Y** provides manual adjustment. Video matching uses the
opening frames and holds the correction steady during synchronized preview and MP4 export.
It does not track moving objects. The settings are saved with the project and are undoable.

Replacing a member of a Blend Group keeps its joins. Blend Group members are excluded from
**Shuffle Photos** and **Swap Photos**.

Seam feathering, regional alignment, color correction, and edge effects run through
Metal-backed Core Image kernels. Cached source pixels and partner coverage are reused
during slider changes. The original CPU renderer remains a fallback.

## Text boxes

A new box fits its words as you type and wraps before it runs off the slide. Drag a side to set a
fixed width, or a corner to scale the letters. **Fits Text**, **Fixed**, and **Shrinks** in the
**Text** panel switch between the three ways a box gets its size.

The panel's styles and effects apply to the selected text. **Place on Slide** moves a box to one of
nine places with a margin, **Make Readable** picks white or black from what's behind the box, and
**Use on All Text** copies a box's look to the rest of the slide or carousel.

## GPU rendering

[GPUI](https://www.gpui.rs/) draws the canvas with Metal. It places plain photos itself, so moving
or resizing one costs no rendering. A shared Core Image graph draws the rest: photo fitting,
cropping, masks, rotation, opacity, seam correction, shadows, and blurred photo backgrounds. Text,
shapes, and styled photos are drawn once and then moved as pictures. Blends that are changing, or
that contain a playing video, are drawn live by a small Metal shader that repeats the same math.
Video preview and MP4 export keep decoded frames in pixel buffers, and export renders directly into
the encoder's IOSurface-backed buffers. Still exports use the same composition. Embedded image
color profiles, video orientation, and white compositing for MP4 are preserved.

The canvas draws only when something changes and limits how much memory its pictures use. Each
gesture is one undo step. Core Graphics remains available when Metal is unavailable or rendering
fails.

On an M5 Pro, a six-photo scene with masks, crop, rotation, borders, and shadows rendered
in 5.9 ms versus 56.2 ms at 1080 × 1350, and 16.8 ms versus 325.6 ms at 2160 × 2700.
This measures completed composition, including graph construction; media decoding, video
encoding, disk writes, and editor controls are excluded. Results depend on the scene and
hardware.

## Adaptive HDR still export

The native export pipeline supports an opt-in adaptive HDR option for JPEG and HEIC.
It reads original photos with Core Image's HDR expansion (including supported Apple and
ISO gain maps), renders the same scene geometry with extended-range pixels, and pairs that
image with the normal SDR export as its base. The positive difference between expanded
and SDR scene passes is transferred in linear light, so SDR overlays cancel out, including
wide-gamut photos; gamut alone cannot create an HDR boost. Opaque text, shapes, frames and photos cover
HDR highlights; partial opacity attenuates them. The editor remains an SDR preview.
Photo-aware seam placement uses the SDR guide so expanding highlights does not move joins.
Seam alignment, color matching, multi-band blends and glow retain extended-range values.

Mixed carousels keep SDR-only slides as ordinary images. Fully covered or dimmed HDR photos
also produce SDR when no highlights remain. Reports identify source HDR and actual HDR
output by slide. Explicit HDR export of an SDR-only still selection gives a clear error;
PNG and MP4 retain their existing behavior. Encoded HDR output is checked for a gain map
and headroom before it replaces the destination. No project schema change is involved.
These files have not been tested through Instagram.

A **Keep HDR highlights** toggle is available in the carousel export sheet and in
**Settings ▸ Export** when **Still slides** is JPEG or HEIC. It's off by default.
The export sheet counts the slides that contain HDR photos, and the message after an export says
which slides kept their highlights. The setting isn't part of the project.

## Checks and benchmarks

`cargo test --release` in `desktop/` tests the document, history, saving, and input code, and the
app's `--check` runs compare what it draws and exports with the shared renderer. See
[`desktop/README.md`](../desktop/README.md#checks).

These scripts cover the Swift code in `macos/`, which the app shares for drawing, exporting, and
reading projects. Some build the earlier SwiftUI app to do it:

| Script | What it does |
| --- | --- |
| `zsh macos/Scripts/test-hdr-export.sh` | Synthetic gain-map JPEG/HEIC export, SDR base, overlay suppression, mixed SDR output, and cross-slide HDR geometry |
| `zsh macos/Scripts/test-seam-blend.sh` | Seam blending regression checks |
| `zsh macos/Scripts/test-linked-media.sh` | Linked media: importing, what saves store or link, reopening, Photos links, and older projects |
| `zsh macos/Scripts/benchmark-seam-blend.sh` | Compares the original blend paths and benchmarks the newer styles |
| `zsh macos/Scripts/test-gpu-rendering.sh` | Rendering and MP4 parity checks between the Metal and Core Graphics paths |
| `zsh macos/Scripts/benchmark-gpu-rendering.sh` | Optimized composition benchmark |
| `zsh macos/Scripts/test-canvas-rendering.sh` | Canvas rendering checks against a Debug build (`macos/Tests/CanvasRenderingChecks.swift`) |
| `zsh macos/Scripts/benchmark-canvas-interaction.sh` | Run after a Debug build. Measures native drag and resize work in the full SwiftUI editor and checks that geometry changes and GPU frames keep completing during each gesture. Loop timings include a fixed 8 ms event-processing wait, so they aren't display FPS. |
| `bash macos/Scripts/check-features.sh` | Native selection, equal-spacing snapping, the New Slide box, the video trimmer, PNG drag delivery, Dock lifecycle, and offscreen preview renders |
| `desktop/make-dmg.sh` | Packages the app as `desktop/target/dmg/Open-SCRL-<version>.dmg` with a branded install window |

## Under the hood

| Area | Implementation |
| --- | --- |
| Canvas and document | Rust on GPUI: the document, undo history, input, and what's on screen |
| Panels | SwiftUI in the same window: the toolbar, sidebar, inspector, filmstrip, and settings |
| Projects | `.openscrl` packages, saved whole and swapped into place, with macOS file versions and Quick Look thumbnails |
| Rendering | Metal-backed Core Image composition, with Core Graphics and Core Text as the fallback and for text layout |
| Media | ImageIO (including HEIC and animated GIF, PNG, and WebP) and AVFoundation |
| Export | AVFoundation H.264 MP4, ImageIO PNG, JPEG, and HEIC, and system ZIP archives |

The project signs to run locally and doesn't use the App Sandbox. The app icon's source is
[`macos/Design/AppIcon.icon`](../macos/Design/AppIcon.icon), an Icon Composer document; the
bundled icon set is rendered from it with Icon Composer's `ictool`.
