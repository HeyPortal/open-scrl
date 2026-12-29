# Changelog

Every release of Open-SCRL for Mac, newest first. Each version is published on the
[Releases page](https://github.com/HeyPortal/open-scrl/releases) with its disk image,
checksums, and a copy of this changelog.

## 0.8.0 — 2026-12-29 (build 12)

Show two photos through each other with Double Exposure, blend with better light and color, start from four more Instagram sizes, and type without doubled letters.

### Typing

- Each key now types once. In 0.7.0, letters, Backspace, arrow keys, and paste could all happen twice in text boxes, the inspector's fields, and the command palette. Check text you wrote in 0.7.0 for doubled letters.

### Double Exposure

- Select two photos or videos and choose **Arrange ▸ Double Exposure** (**⌥⌘B**) to show them through each other. **Film**, **Screen**, **Lighten**, **Multiply**, and **Overlay** each combine them differently.
- **Mix** favors one photo, **Silhouette** gathers the top one in the dark shapes of the one beneath, **Top Photo Color** goes down to black and white, and **Fade Edges** softens the edges.
- **Show Top Photo** can keep the top photo inside the people and objects in the photo beneath, or only around them.
- Switch any join between **Seam** and **Double Exposure** in the inspector. Exposures with a video play on the canvas and export as MP4.

### Blends

- **Match Light** brings the light and color of two photos together near the seam, without lifting blacks or dimming whites.
- A new **Light Leak** edge adds warm light along the seam, and **Brush** and **Glow** are redrawn.
- Blends you've already made look the same until you change one of their settings.

### Sizes and importing

- New canvas sizes for Instagram: **3:4** (1080 × 1440), **4:3** (1080 × 810), **3:2** (1080 × 720), and **16:9** (1080 × 608). The phone preview shows 3:4 posts in full.
- Photos and videos opened from the Dock or with Finder's **Open With** go to the Media sidebar instead of each making a slide.

### Before you update

- Earlier versions of Open-SCRL draw a double exposure as an ordinary blend.
- Post 3:4 slides from the Instagram app. Scheduling tools may only accept shapes up to 4:5.

[Changes since 0.7.0](https://github.com/HeyPortal/open-scrl/compare/macos-v0.7.0...macos-v0.8.0)

## 0.7.0 — 2026-12-22 (build 11)

Open-SCRL for Mac is rebuilt on a new, much faster canvas. It saves as you go, opens each project in its own window, trims videos, and goes further with text, shapes, and backgrounds.

### A new canvas

- Moving and resizing stay smooth in large projects. On a 20-slide test project, resizing a photo runs at 120 frames a second instead of about 60, and the app uses about half the memory.
- Photos appear right away and sharpen when their full size is ready.
- Blends update live while you move or resize a photo inside them, or play a video in one.
- The panels, exports, and shortcuts follow 0.6.0, and the app opens the same `.openscrl` projects.
- A new icon: one picture across two slides.

### Saving and projects

- Edits are saved about two seconds after you make them. **File ▸ Revert To…** lists earlier versions and goes back to one.
- A new project you haven't saved yet is kept too, and opens again if the app or the Mac stops unexpectedly.
- **File ▸ Save a Copy…** writes a copy somewhere else and keeps you in the original.
- If a project changes on disk while it's open, Open-SCRL tells you and never writes over it without asking.
- **⌘K** opens a command palette that searches every command, grid layout, and canvas size.

### Video trimming

- Choose **Trim Video…** in the inspector, the **Arrange** menu, or a video's right-click menu to pick the part that plays. Drag the handles, slide the whole clip, or type exact times.
- The original is never cut. **Use Full Video** brings the rest back, and each layer keeps its own trim.

### Text boxes

- A new box fits its words as you type, then wraps before it runs off the slide. Drag a side to set its width, or a corner to scale the letters.
- Switch a box between **Fits Text**, **Fixed**, and **Shrinks** in the sidebar or inspector.
- The **Text** panel adds one-click effects, colors from your slides, nine places to put a box, and **Use on All Text**. **Make Readable** picks the text color that shows up best on what's behind it.

### Shapes and backgrounds

- **Shapes** adds blocks that sit behind a slide's text, shapes across the edge between two slides, and page numbers, dots, a progress bar, or a swipe arrow on every slide at once.
- **Background** suggests colors and gradients from the slide's photo, and **Continue Across Slides** runs one gradient through the whole carousel.

### Before you update

- Save any untitled project in 0.6.0 first. The new app doesn't pick up projects that were never saved.
- macOS asks for access to your Photos library again if a project links to it.
- On a disk that isn't in a Mac format, such as ExFAT, projects save normally but keep no earlier versions.

[Changes since 0.6.0](https://github.com/HeyPortal/open-scrl/compare/macos-v0.6.0...macos-v0.7.0)

## 0.6.0 — 2026-12-07 (build 10)

Export HDR photos with their highlights intact, keep projects small with linked media, shape photo-aware seam blends, and arrange slides faster with equal-spacing snapping and library filters.

### Adaptive HDR still export

- Turn on **Keep HDR highlights** in the export sheet or **Settings ▸ Export** when **Still slides** is set to JPEG or HEIC. Exported stills preserve the bright highlights of HDR photos while keeping the regular standard-range export as their base.
- Masks, text, shapes, borders, and blended seams stay aligned with the highlights, and opaque overlays cover HDR highlights beneath them.
- The export sheet shows how many slides contain HDR photos, and the completion message reports which slides exported as HDR. The same preference applies to carousel export, single-slide export, and **Share Carousel**.
- In mixed carousels, slides without HDR photos export as standard images and animated slides export as MP4. HDR applies to JPEG and HEIC stills only (not PNG or MP4), the editor canvas stays a standard preview, exporting with HDR turned on requires at least one still slide with an HDR photo, and HDR output has not been tested through Instagram.

### Linked media and smaller projects

- Importing photos and videos from a folder or drive now links to the original files instead of copying everything into the project.
- Saving stores only the media used on slides (including slide backgrounds and hidden layers) inside the `.openscrl` file, so projects still open on another Mac and share over AirDrop. Unused items stay linked and take no space in the project.
- Photos-library imports link to Photos. Open-SCRL asks for Photos access the first time it needs to show or reload one; links to Photos work only on the Mac where they were created. Pasted images and files dragged from temporary places are kept only while they are on a slide.
- Media tiles show a link badge for linked items and a warning when an original cannot be found, such as on a disconnected drive. Right-click a tile for **Show in Finder** or **Locate Original…**; locating one file also relinks other matching missing files in that folder, and re-importing an original relinks it too.
- Projects saved by earlier versions keep all their previously copied media. When unused copies exist, the Media sidebar shows their size and offers **Remove Unused Copies…** to free space without touching files elsewhere on your Mac. Earlier versions of Open-SCRL show linked-only items as missing, and saving there drops the links while keeping used slide media intact.

### Shaped, photo-aware seam blends

- Shape Blend Group joins with **Straight**, **Diagonal**, **Arc**, **Wave**, or **Sweep** presets, then adjust **Tilt**, **Curve**, **Wave**, **Taper**, and **Flip Shape**. Use **All Shapes** to apply one shape across a whole Blend Group, and **Overlap** to shift the photo (and later photos in the blend) for more room and re-match in one undo step.
- Two new textured edge styles — **Brush** (dry-brush streaks) and **Grain** (fine dissolve) — join **Clean**, **Organic**, and **Glow**, with **Roughness**, **Texture Size**, and **Vary Texture** controls. Textured edges fade cleanly before either photo's edge.
- Three photo-aware options run during **Update Match**: **Protect People and Objects** keeps people and foreground subjects whole and routes the cut around them; **Adaptive Width** widens the transition through calm areas like sky or water and tightens it over detail; and **Light and Shadow** lets darker or brighter areas win near the seam.
- New blends turn on **Protect People and Objects** and **Adaptive Width** by default. Existing saved blends keep their original appearance until you edit their blend settings or geometry, or choose **Update Match**.

### Equal spacing and Media sorting

- Moving or resizing a layer snaps it so its gap to a neighbor matches another gap on the slide, or centers it between two neighbors. Pink measurements mark every equal gap while the snap holds and fade when you let go.
- Equal spacing uses the same snap distance as alignment guides, and the nearer snap wins. Hold **⌘** or turn off snapping in Settings to place layers freely.
- Sort the Media sidebar by filename (**Filename A→Z** or **Filename Z→A**, with `IMG_2` before `IMG_10`) or group it by **File type**. The default keeps import order.
- Filter Media by shape (**Square**, **Vertical**, **Horizontal**). Filters combine, **Clear Filters** keeps your sort, and the Blend Group media menu follows the chosen sort.

[Changes since 0.5.6](https://github.com/HeyPortal/open-scrl/compare/macos-v0.5.6...macos-v0.6.0)

## 0.5.6 — 2026-10-08 (build 8)

Fine-tune photo grid spacing before and after adding your photos.

- Set the gap between photos and the outer margin around a grid in Photo Grids, then adjust them later in the slide inspector's Photo Grid section without replacing your photos.
- Link gap and outer margin to keep them equal. Spacing adjusts to fit each layout, and undo keeps the link control in step with the saved spacing.
- Apply a slide's grid spacing to every grid slide in one undo step. Each slide keeps its own layout.
- Photo frames moved or resized by hand stay where you put them when grid spacing changes. Choose **Re-attach Moved Slots** to return them to the grid and have them follow the spacing controls again.
- Grid settings survive saving, reopening, and duplicating slides.

[Changes since 0.5.5](https://github.com/HeyPortal/open-scrl/compare/macos-v0.5.5...macos-v0.5.6)

## 0.5.5 — 2026-10-08 (build 7)

Smoother scrolling and zooming on the canvas.

- The canvas no longer flashes white at the edges of slides while you scroll or zoom.
- Photos stay in place under slide outlines, slide headers, and selection handles while the canvas moves, instead of shifting against them.
- Scrolling and zooming keep up on large projects. On a 20-slide project of 13-megapixel photos, the canvas skipped about a third of its frames while scrolling zoomed in; it now draws nearly all of them.
- Blend Groups whose photos only touch at an edge no longer slow down every frame, and blend seams no longer shift slightly with each zoom step.
- Dragging a photo in a Blend Group is more responsive.

Exports are unchanged.

[Changes since 0.5.0](https://github.com/HeyPortal/open-scrl/compare/macos-v0.5.0...macos-v0.5.5)

## 0.5.0 — 2026-10-07 (build 6)

- Replace or fill any existing photo frame from Media or by dropping a photo onto it. The frame keeps its size, rotation, styling, and lock, and the crop resets.
- Drop several photos onto a frame to replace that photo and fill the slide's other visible empty frames in order. Extras stay in Media, and the placement message reports how many fit. Dropping onto empty canvas adds new photo layers.
- Use **Shuffle Photos** in the slide inspector to rearrange the current slide's visible filled frames. Duplicate photos are supported; the button is disabled when there is no different arrangement.
- Select two frames to **Swap Photos**, or choose a partner from a photo's inspector. Partners can be on another slide; choosing an empty frame moves the photo and leaves the source empty.
- Replacement, batch placement, shuffle, swap, and move each use one undo step. Frame locks and styling stay attached to their frames.
- Replacing a member of a Blend Group keeps its joins and clears the previous matching analysis. Blend Group members are excluded from shuffle and swap.

Addresses [#21](https://github.com/HeyPortal/open-scrl/issues/21), [#20](https://github.com/HeyPortal/open-scrl/issues/20), and [#22](https://github.com/HeyPortal/open-scrl/issues/22) through explicit swap and move controls. Long-press dragging and edge auto-scroll remain deferred.

[Changes since 0.4.1](https://github.com/HeyPortal/open-scrl/compare/macos-v0.4.1...macos-v0.5.0)

## 0.4.1 — 2026-10-07 (build 5)

### Blend several photos into one composition

- Select two or more photo or video layers and choose **Arrange ▸ Blend Photos** to create a Blend Group. Move or resize the photos together, add another photo, or tune an individual join from the inspector.
- **Automatic** chooses a blend style for you. **Seamless** aligns shared scene detail and matches colors near the join; **Soft** creates a gentler transition while preserving each photo's colors.
- Give a join a **Clean**, **Organic**, or **Glow** edge, then adjust its width, position, color matching, and alignment.
- Crop or replace one photo without losing the group. **Separate Photos** restores independent layers in one undo step.

### Style more, arrange less by hand

- Edit several layers at once: Shift-click or drag a selection box, then move, resize, rotate, duplicate, align, or distribute the selection. Group layers with **⌘G** and double-click a group to work on one member.
- Add outlines, shadows, highlights, and gradient fills to text, or use shrink-to-fit for longer captions.
- Frame photos with masks such as arches, blobs, stars, and hearts, with borders and shadows.
- Use radial or multi-stop gradient backgrounds, a photo background with blur and dim controls, or export a PNG with a transparent background.

### See the post before you publish it

- Open **Phone Preview** with **P** or **⌥⌘P** to see the carousel in a phone feed, a story layout for tall formats, or a profile grid with the 3:4 crop. Swipe or use the arrow keys to check each slide; press **F** for full screen.

### A smoother Mac workflow

- GPU-accelerated rendering powers the canvas, photo effects, and exports. Dragging, resizing, rotating, and cropping use a live preview, and each gesture is one undo step.
- Drag a slide from the filmstrip into Finder, Messages, or Mail as a full-resolution PNG. Animated slides use their first frame.
- Feel alignment snap into place with trackpad haptics.
- Follow longer exports with progress on the Dock icon, and optional notifications when a video export finishes in the background.

[Changes since 0.2.0](https://github.com/HeyPortal/open-scrl/compare/macos-v0.2.0...macos-v0.4.1)

## 0.2.0 — 2026-10-02 (build 2)

- Add, duplicate, and delete slides right on the canvas. **New Slide After**, **Duplicate**, and **Delete** buttons sit next to each slide's number above the canvas, on the selected slide and on any slide you point at. On a slide that's partly scrolled out of view, they stay at the visible edge; when you're zoomed out too far for them to fit, only the slide number shows.
- Deleting a slide you aren't editing keeps the slide you're working on selected.

[Changes since 0.1.0](https://github.com/HeyPortal/open-scrl/compare/macos-v0.1.0...macos-v0.2.0)

## 0.1.0 — 2026-10-01 (build 1)

The first release of the native Mac app.

- **Projects are files.** Each project is a single `.openscrl` file that holds its photos and videos. Autosave, Revert To, Open Recent, and Finder previews work like any Mac document.
- **Made for macOS 27.** A Liquid Glass toolbar and floating filmstrip, a tool sidebar for grids, media, text, shapes, and backgrounds, an inspector with **Design** and **Layers** tabs, full menu-bar commands, and a **⌘K** command palette.
- **Edit on the canvas.** Move, resize, and rotate with smart guides and slide-seam indicators. Option-drag to duplicate, double-click text to type in place, and double-click a photo to reposition its crop. Pinch or ⌘-scroll to zoom.
- **Carousels in seconds.** Drop photos or videos on the Dock icon to start a carousel with one slide per item. Panoramas spread across slides automatically. Choose from 25 photo grid layouts, and import from your Photos library, including HEIC photos.
- **Export and share.** Export every slide in posting order to a folder or ZIP, as PNG, JPEG, or HEIC at 1× or 2×. Slides with GIFs or videos become H.264 MP4s. **Share Carousel** sends every slide with AirDrop, Messages, or Mail.
