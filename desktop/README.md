# Open-SCRL for Mac

The Mac app. Its document, history, canvas and input are Rust on [GPUI](https://www.gpui.rs/), and its panels are SwiftUI. The [Mac guide](../docs/mac.md) covers using it; this page is about the code.

![Two photos blended across a pair of slides.](../docs/images/mac-editor.webp)

"The original" below is the earlier SwiftUI app in [`../macos`](../macos), which this one replaced in version 0.7. This app still compiles its renderer, exporter and project code.

## How it fits together

- **Rust (`src/`)** owns the document and the window. GPUI places plain photos itself, including rounded corners and borders, so moving or resizing one costs no rendering.
- **Swift (`native/`)** links the original's own sources from `../macos/OpenSCRL`: project decoding, the Core Image and Metal scene renderer, seam blending, text, snapping and the MP4 exporter. Text, shapes and styled photos are drawn by it once and then moved around by GPUI as images. Movies on their own are GPUI surfaces. Moving a whole blend shifts the picture GPUI already has. While a photo inside a blend changes or a blended video plays, `LiveMetal.swift` and `LiveSeam.metal` draw it, with what lies beneath it, straight into a surface. They repeat the app's blend math, and leave glow, subjects, HDR and styled photos in a blend to the app's renderer, which also draws every still and export.
- **Panels** are SwiftUI over the GPUI canvas in the same window, so the sidebar, toolbar, inspector and filmstrip are real macOS 27 Liquid Glass and refract what GPUI draws. Clicks on bare canvas pass through to GPUI.

| File | Job |
| --- | --- |
| `src/scene.rs` | The document, reading projects, and describing a slide to the renderer |
| `src/main.rs` | Editor state, commands, canvas painting, shortcuts |
| `src/text.rs` | Typing on the canvas, and how text boxes get their size |
| `src/edit.rs` | Shapes, styles, order, backgrounds and other document edits |
| `src/blends.rs` | Joining photos: creating, shaping and matching blends |
| `src/links.rs` | Media linked from Photos or files: importing, fetching, checking and locating originals |
| `src/grids.rs` | Photo grids: cells, filling, swapping and shuffling slots |
| `src/clipboard.rs`, `native/Clipboard.swift` | Copy and paste, in the original's own pasteboard format |
| `src/save.rs` | Save (⌘S), Save a Copy (⇧⌘S), closing, quitting and reverting |
| `src/autosave.rs` | When edits are written without asking, and new projects that were never saved |
| `src/files.rs`, `native/ProjectFiles.swift` | Renaming, moving and duplicating a project |
| `src/window_tests.rs` | Tests of those in windows, with a clock the tests move |
| `src/drag.rs` | Move, resize, rotate and snap |
| `src/frames.rs` | Keeps visible slides drawn, plays movies, limits memory |
| `src/backend.rs` | Calls the renderer, or a small CPU one off the Mac |
| `src/panels.rs`, `native/Chrome.swift` | State out to the panels, commands back as JSON |
| `native/Inspector*.swift` | The inspector: design, slide and layers |
| `native/Images.swift` | Decodes each photo once and shares it between the canvas, filmstrip and library |
| `native/UpdaterCore.swift`, `native/Updater.swift`, `native/UpdateViews.swift` | Checks GitHub Releases for Mac updates, verifies SHA-256 and signatures, and installs them |
| `src/gesture.rs` | Scripted benchmarks and checks |

Photos appear right away from a decoded or embedded preview, and the full size replaces it when it's ready. Photos on other slides load in the background. Moving slides stay on the GPU as video surfaces from the renderer to the window.

`Deck::plan` in `src/scene.rs` decides which of these each layer is. During a drag the panels get nothing, as in the original, and one update when it ends.

The panels attach once the first slide shows, and their thumbnails wait until it is sharp. When another slide is chosen the canvas draws it first and the panels follow a frame later, because laying them out takes longer than drawing the slide.

Layers send the renderer only what the user changed. Untouched layers keep their saved values exactly, which saved seam matches depend on.

Like the original, a selected video plays along with anything it blends with. The Play button plays every video in view.

## Welcome window

Opening the app without a project shows the original's welcome window (`native/Welcome.swift`, ported from `WelcomeView.swift`): the canvas formats, **Open Existing Project…** and the projects this app opened or saved recently. Closing the last project brings it back, and so do **File > New Project… (⌘N)**, **Help > Welcome to Open-SCRL (⇧⌘1)** and the Dock icon. `src/welcome.rs` opens what's picked.

Each project opens in a window of its own, and opening one that's already open brings its window forward. **File > Open Recent** lists the same projects as the welcome window. A project given as an argument, or opened from Finder with **Open With**, skips the welcome window. `SCRL_RECENTS=PATH:PATH` shows those projects as the recent ones and remembers none, for tests.

## Saving

A saved project is written in place about two seconds after an edit, or every 20 seconds while edits don't stop, and closing or quitting writes it first. Writing works like **Save (⌘S)**: a complete package is built beside the project, checked by reading it back and swapped in, and nothing is written if the project changed on disk since it was opened. The app then says so once, and asks when the window closes. A project that takes long to write is written less often. A project that's renamed or moved on its disk while it's open is followed to its new place (`src/follow.rs`).

**File > Rename…**, **Move To…** and **Duplicate** (`src/files.rs`) save first, so what's moved or copied is what's on screen. Moving to another disk copies the project and removes the original, as Finder does. A duplicate opens as a new, unsaved project.

A new project is kept in `~/Library/Application Support/Open-SCRL/Autosave` (`SCRL_AUTOSAVE_DIR` changes that) until it's saved somewhere or closed without saving. If the app crashes, it opens again at the next launch.

Before the first write after opening, after each **Save** and every hour, the project on disk is kept as a version with `NSFileVersion`, where macOS keeps those of other documents. **File > Revert To…** lists them. Scripted runs never save on their own.

## Menus, commands and settings

- **Canvas format:** the slide inspector's **Canvas > Format** menu changes every slide at once. Layers keep their position on their own slide, as in the original, and it's one undo step.
- **Command palette (⌘K):** searches every command, including photo grids and canvas formats. `native/CommandPalette.swift` follows the original's and sends the same commands the panels and menus do.
- **Settings (⌘,)** and **Help > Keyboard Shortcuts (⌘/)** are the original's own views, in windows from `native/AppWindows.swift`. They open without a project too. The General settings go to Rust as a `preferences` command, when the editor opens and when one changes.
- **Share Carousel:** the toolbar's Share button exports every slide to a temporary folder, then opens the system's share menu.
- **Dragging a slide** from the filmstrip to Finder, Messages or another app gives a full-size PNG, drawn when it's dropped. Moving slides give their first frame.
- **Opening photos and videos with the app**, from the Dock or Finder's **Open With**, starts a new carousel in the default format. The items go to the media library, and the carousel keeps its one blank slide.
- **Panels:** ⌘1 to ⌘5 show the sidebar's panels, ⌥⌘L the layers list and ⌥⌘I hides the inspector.
- Exports show their progress on the Dock icon. Ones with video that take over 10 seconds send a notification if you've switched away, using the original's `ExportActivity.swift`.

While a layer moves across the line between two slides, the line is highlighted. Settings can turn that off.

## Trimming videos

Choose **Trim Video…** from the inspector's **Clip** controls, the **Arrange** menu, or a video layer's right-click menu to pick the part of a video that plays. Drag the yellow start and end handles, drag the middle of the window to slide the clip without changing its length, nudge a focused handle with the arrow keys (hold Shift for a second), or type times into **Start**, **End** and **Length**. Press **Space** to play or pause the clip, **Use Full Video** to clear the trim, **Esc** to cancel, or **Return** / **Done** to apply it as one undo step.

The original file is never cut, so you can change or remove the trim at any time, and two layers can trim the same video differently—even on the same slide. The trimmed range sets both canvas playback and the exported MP4's length and frames, and moves with the video when you swap or shuffle photo frames.

## Text boxes

Press T, use the toolbar, or double-click an empty part of a slide, then type. The box fits itself to its words until it fills 90% of the slide, then they wrap. Click a selected box, double-click any box, or press Return to edit it. Esc, ⌘Return or a click elsewhere finishes, and all of it is one undo step. Boxes left empty disappear.

Dragging a side sets a fixed width. Dragging a corner scales the letters. The inspector's Box menu switches between Fits Text, Fixed Width and Shrinks Text. The project format is unchanged: a box counts as fitting its text when its width matches it.

The original's renderer draws the text while it is edited, so nothing shifts when typing starts or ends. `native/Text.swift` reports where each letter sits, and GPUI paints the caret and selection there.

## Selecting, groups and grids

These follow the original. ⇧- or ⌘-click adds a layer, and dragging on an empty part of the canvas selects what it touches. Several layers move, resize, rotate, align and space out together. ⌘G groups them and ⇧⌘G ungroups. Double-click steps into a group and Esc climbs back out.

Clicking a photo that is blended with others selects the whole blend, and makes it a group the first time.

## Blends

⌘B blends the selected photos into a group, or one photo with its nearest neighbor, moving them to overlap if they don't. On a selected blend it separates them. The inspector has the original's controls for each join and for the whole group.

⌥⌘B makes a double exposure instead: a join with the style `doubleExposure`, where both photos show through each other wherever they overlap. It can turn a seam into one, and the inspector turns it back.

A join's `version` is what it's drawn as. Moving a blend keeps its version, and changing a setting brings it up to date, so saved blends don't change on their own. The math both renderers share is in `../macos/OpenSCRL/Rendering/BlendMath.h`.

`src/blends.rs` follows `EditorController+SeamBlend.swift`. The matching itself is the original's own code, run off the main thread by `studio_match_seams`, and it joins the undo step of the edit that asked for it. A match names the exact place of both photos, so `keep_matches` moves it along when a whole blend moves or scales.

Double-click a photo to crop it: drag to move it in its frame, scroll to zoom, Return to finish. Hold Space to move around the canvas. Grids are in the sidebar, and their spacing is in the inspector's Slide tab.

Cut, Copy and Paste work on layers, between projects and with the original, and take pictures, files and text from elsewhere.

## Linked media

As in the original, media on a slide is stored in the project and the rest of the library is links, to files or to the Photos library. The sidebar's **Photos** button opens the system's picker, which needs no permission. macOS asks for Photos access the first time a linked item has to be shown or fetched again.

`src/links.rs` follows `EditorController+LinkedMedia.swift` and `MediaSaving.swift`. A Photos item has no file until a slide uses it. Then it's fetched in the background, three at a time, with the app's own `PhotosLibraryFetcher` (`native/Photos.swift`), and every version of the document in the undo history learns where it is. Saving fetches what slides still need if access was already granted, and never asks. A copy stored in the project is let go only after Photos confirms that it has the item. Items whose original is gone stay in the library, marked; right-click a missing file to locate it, and others from the same folder are found with it.

## The media library

Sorting and the shape filters change only what the sidebar shows. A click adds a photo to the slide, fills or replaces the selected frame, duplicates the photo that's already in it, or joins the selected blend. The rest is in an item's right-click menu.

`src/library.rs` removes items. Frames that showed one keep their crop and blend and wait for another photo. A save leaves the item's file out, and keeps a copy for as long as undo could bring it back. **Remove Unused Copies** is for projects from before linked media, which hold a copy of everything: it can't be undone, so it clears undo.

Linked files are recorded with a bookmark too, so one that's moved or renamed is found again.

## Text, shapes and backgrounds

The sidebar's last three panels start from the original's, and go further with what the project format already holds. Nothing here needs a new field, so the original and the web app open and draw the results the same.

- **Text** (`native/TextPanel.swift`): the original's sizes, which on selected text now change the size and weight and leave the words alone. Effects are measured from each box's own font size and color. "In This Carousel" lists the styles the slides already use. A selected box gets its own card: how it gets its size, its width, case, color, nine places on the slide, and using its look on all other text. **Make Readable** picks white or black from the photo, gradient and shapes behind the box.
- **Shapes** (`native/ShapesPanel.swift`): blocks that go behind a slide's text, shapes over the edge between two slides, a shape behind whatever is selected, and copies on every slide. Page numbers, dots, a progress bar, a swipe arrow and a handle go on every slide at once. They are found again by their layer name, so adding them again replaces them, and a mark shows when the slides have changed since.
- **Background** (`native/BackgroundControls.swift`, also in the inspector): palettes, colors and gradients from the slide's photo, and ways to use a background on other slides. **Continue Across Slides** cuts one linear gradient into a piece per slide. The pieces are exact at any angle, because a slide and the whole carousel measure a gradient along the same direction. There is no mark in the file: the whole is read back from the pieces, and the switch turns off when they no longer fit together. Radial gradients can't be cut this way.

`src/looks.rs` has the commands. The panels decide what a preset looks like and send plain layers, styles and backgrounds, so each click is one undo step.

## Build

Needs Xcode 27, macOS 27 and Rust. Nothing has to be built in `../macos` first, but the build compiles sources from there, so changes to them can break this app.

```bash
cargo test --release
./package-mac.sh dev      # target/release/Open-SCRL Dev.app
./package-mac.sh          # target/release/Open-SCRL.app
./make-dmg.sh             # target/dmg/Open-SCRL-<version>.dmg
```

**Open-SCRL Dev** has its own identifier, so its settings, recent projects and unsaved projects stay apart from an installed Open-SCRL. Use it for development and checks.

A release is built from scratch in a temporary folder with the builder's own folders left out of it, and the script stops if any are still named. The version and build number come from `Cargo.toml`. `licenses.py` collects the licenses of every Rust package in the app for **Help > Third-Party Licenses**. Apps are signed ad hoc with the hardened runtime; `Mac.entitlements` lets the app load its own library, which that kind of signature would otherwise stop.

Other platforms compile with a plain GPUI interface and draw cropped photos only. Linux needs `pkg-config` and fontconfig, or `RUST_FONTCONFIG_DLOPEN=1` to check the code without them.

## Checks

Run these with the bundled executable, `target/release/Open-SCRL Dev.app/Contents/MacOS/Open-SCRL Dev`, called `scrl` here. Keep the window visible, because GPUI stops drawing a covered one.

```bash
scrl --check PROJECT [OUT]          # load, and export to a new folder
SCRL_SAVE_BLENDS=COPY scrl --check PROJECT OUTPUT   # changes and matches every blend, saves a copy and exports it
SCRL_VERIFY_MEDIA=1 scrl --check PROJECT   # videos move, blends have an effect, and both look the same live and exported
SCRL_SAVE_EDITED=COPY.openscrl scrl --check PROJECT OUT   # edit, save a copy and export it
scrl --load PROJECT                 # how soon each slide shows, and is sharp
scrl --gesture SLIDE PROJECT        # drag and resize the middle layer, with timings and redraws
scrl --playback SLIDE PROJECT       # frame rate and CPU for five seconds
scrl --idle SLIDE PROJECT           # what five seconds of doing nothing use
scrl --type SLIDE PROJECT           # time and energy for each letter typed
scrl --snapshot SLIDE OUT.png PROJECT      # a picture of the window
```

The matching benchmark for the original is `macos/Tests/CanvasInteractionPerformance.swift`, with `--project PATH LAYERID [--playback | --load | --idle | --type]`. Scripted runs quit without saving.

`SCRL_PHOTOS_FOLDER=FOLDER` reads Photos items from files in a folder, whose names are their identifiers, so linked media can be checked without anyone's Photos library. The Photos button then adds everything in it.
