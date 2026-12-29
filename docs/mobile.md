# The mobile layout

The web app uses the dark Studio design with a touch-first layout for phones: its own home screen and editor. It uses the same projects and media as the desktop layout in that browser; rotating or resizing the window keeps the current project open. Projects stay on the device and are not synced between browsers or devices. This page describes how the phone layout works.

| Home screen | Editor |
| --- | --- |
| ![Phone home screen with carousel creation and saved projects](./images/mobile-home.webp) | ![Phone editor with photos, text, and touch controls](./images/mobile-editor.webp) |

## When the mobile layout is used

The mobile layout is used when the browser window is 767 px wide or narrower, or when the screen is a touch screen 500 px tall or less (a phone turned sideways). Tablets in portrait, and wider windows, get the desktop editor. The check runs as the window changes size, so rotating a phone switches layouts without closing the open project.

## Home screen

The page shows the Open-SCRL icon and a loading indicator while the app, bundled fonts, and saved projects get ready. The indicator appears before JavaScript downloads, including on slower connections, and respects reduced-motion preferences. Opening the editor shows the same indicator with “Opening editor…” until it is ready.

- **New carousel**: pick a canvas size from the cards (Portrait, Square, Landscape and other Instagram shapes, Story / Reel, TikTok, or Pinterest; swipe sideways for the rest), type a name, and tap **Create carousel**. Once you have projects, the name and a shorter **Create** button share one row. A blank name keeps the project called Untitled. Scrolling past the card shows a floating **New carousel** button above the bottom edge that scrolls back up to it; it hides while the keyboard is open.
- **Start from a grid layout**: expand this section to choose from eight photo layouts, such as a 2 × 2 grid or a 1 + 2 layout. Tapping one creates a project in the chosen size with that grid already placed.
- **Recent projects**: each row shows the opening slides as a small strip (two or three for portrait and story carousels), the name, canvas size, slide count, and when it was last edited ("Edited 2 hours ago"). Tap a row to open it. Sort by last edit, creation date, or name. Use the row’s ⋯ menu to open, rename, duplicate, back up, or delete a project. **Rename** opens a small sheet with the current name filled in. **Delete** names the project, warns that it can't be undone, and offers **Back up first**, which downloads a backup and keeps the sheet open. Copies share photos on this device. Deleting one project keeps media linked to other projects. The sort menu sits beside the project count once there are two projects, and a search box appears once you have more than three projects, with **Clear search** when nothing matches. Previews are drawn on the device only for rows near the screen.
- **Restore backup**: on the empty home screen it sits under "No carousels yet". Once you have projects it moves to the ⋯ menu in the header.

The footer reads "Saved on this device. Nothing is uploaded." Clearing the site's data in that browser deletes them.

## Editor layout

The top bar, slide strip, dock, selection bar and sheets are dark glass islands
on a dotted stage, with teal actions and selection outlines. They stay in flow
so the canvas measures the space available. The home screen uses the Mac app
icon, and format previews and grid diagrams in the icon's teal, blue, coral
and gold.

- **Top bar**: the back chevron returns to the home screen. The project name opens the **Project** sheet, which renames the project, changes its **Slide size** (folded to one row until you tap it), turns haptics on or off, and manages project backups. The line under the name reads "Saved", "Saving…", or a red "Not saved". **Undo**, **Redo**, and **Preview on phone** are icon buttons. **Export** opens the full-screen export page; on screens narrower than 430 px it shows only its icon.
- **Canvas**: the slides sit side by side with the selected one centered. A counter such as "2 / 5" appears below the canvas when there is room. While you are zoomed in or in Wide view, a **Fit** / **Wide** switch appears in the top corner of the canvas, in both orientations.
- **Quick start**: a project with one empty slide shows **Add photos** and **Choose a grid** over the blank canvas. They go away as soon as the slide has a layer, or while a sheet is open.
- **Slide strip**: a thumbnail for each slide, then a + button to add one. See [Slides](#slides).
- **Dock**: six tabs, **Photos**, **Grids**, **Text**, **Shapes**, **Canvas**, and **Layers**. Each opens a sheet. Tap the active tab again to close its sheet.
- **Selection bar**: replaces the dock while a layer is selected. See [Selecting and editing](#selecting-and-editing).

A sheet rises from the dock and the canvas shrinks to make room. The slide strip hides while a sheet is open. Sheets open at half height; drag the handle or title bar up to expand a sheet, or down to collapse it. An expanded sheet still leaves about 160 px of canvas, so a selected layer's handles stay usable. Drag further down, or tap the X, to close it. Tapping the handle or title bar toggles between the two heights. **Export** opens as its own full-screen page above the editor.

The phone's **Back** button or back swipe closes whatever was opened last: a menu, inline text editing (keeping what you typed), a sheet, the phone preview, or the Export page. With nothing open it returns to the home screen, and from there it leaves the app as usual.

## Adding photos, grids, text, shapes, and backgrounds

- **Photos**: the large **Import media** drop zone opens the file picker for images, GIFs, and videos. **One per slide** imports each file onto its own new slide, and panoramas span as many slides as they need. Tap photos to add them to the current slide, one after another. A line above the photos says what a tap will do. The ⋯ button in a photo's corner offers **Add to slide**, **Spread across N slides**, **New slide with this**, and **Remove from project**. When a photo frame is selected, the menu also offers to fill or replace it. Files stay on the device.
- **Grids**: tap a grid to apply it to the current slide. This replaces the slide's layers with empty photo frames; if that removed photos or other layers, a message offers **Undo** until your next edit. The slide's current grid is outlined and checked, and **Edit this slide’s spacing** opens **Slide design** to adjust it without replacing photos. Open **Spacing** (**New grid spacing** when the slide already has a grid) to set the gap and margin the next grid uses. To fill the frames, tap an empty one, which opens **Photos**, and tap a photo; the next empty frame is then selected, so you can keep tapping. **Fill all** uses the first photos in the visible library order and preserves filled frames. Photos you import while an empty frame is selected go straight into it and the empty frames after it.
- **Text**: **Add text box** and the style presets below it close the sheet and open a new box for typing at full canvas size. With a text layer selected, a preset changes that layer's size and weight instead and keeps its words. Inter is bundled with the app, including italics, so it uses the same face while editing and in exported images and videos. Existing Inter text also uses the bundled face; its line wrapping may change from the previous fallback font.
- **Shapes**: tap a shape to add it to the slide. The sheet closes so you can place it.
- **Canvas**: sets the background of the current slide to a color, gradient, photo, or none. **Apply to all N slides** copies it to every slide.

A new photo, text box, or shape lands in the middle of the slide, a step away from any of its kind already there.

In **Photos**, the **Sort and filter** button in the sheet header shows or hides
the sorting and shape controls. A dot marks it while a shape filter is on, and the
controls then open with the sheet. **Sort media** orders filenames naturally or groups files by type.
Combine **Square**, **Vertical**, and **Horizontal** to narrow the library; none
selected shows everything. **Clear filters** keeps the chosen sort. These choices
last for the current app session and do not change your slides or undo history.
See [media sorting and filtering](media-library.md) for details.

<img src="./images/mobile-grid.webp" alt="The Grids sheet below a slide with a three-photo grid." width="320" />

## Selecting and editing

Tap a layer on the canvas to select it. The selection bar starts with a label (Photo, Text, Shape, Group, or the number of layers), followed by five actions and a check button, **Done**, that clears the selection. **Delete** and **More** are always fourth and fifth:

| Selection | Actions |
| --- | --- |
| Photo | Edit, Replace, Duplicate, Delete, More |
| Empty photo frame | Add photo, Edit, Duplicate, Delete, More |
| Text | Edit text, Style, Duplicate, Delete, More |
| Shape | Edit, Duplicate, Lock (or Unlock), Delete, More |
| Several layers or a group | Group (or Ungroup), Edit, Duplicate, Delete, More |

**More** opens a sheet above the bar, or beside it in landscape:

- **Stack** has Front, Forward, Backward, and Back. **Align** has left, center, right, top, middle, and bottom. The sheet stays open after these, so you can step a layer through the stack or line it up both ways.
- The rows below lock or unlock, hide or show, group or ungroup, open **Layers** with your selection intact, or select all editable layers. **Clear photo** empties a frame and preserves its styling, and [**Trim video**](web-export.md#trimming-a-video) sets which part of a video plays. These close the sheet, as do Escape and a tap outside.

<img src="./images/mobile-trim.webp" alt="Trimming a video on a phone, with the kept part marked on the timeline." width="320" />

**Edit text** opens the inline field on the canvas. **Edit**, or **Style** for text, opens a properties sheet. Its controls are the desktop inspector's, with larger targets, grouped into tabs at the top of the sheet. The layer's name, **Lock**, and **Hide** are in **Layout**:

| Selection | Tabs |
| --- | --- |
| Photo | Crop, Shape, Effects, Layout |
| Text | Text, Color, Effects, Layout |
| Shape | Style, Effects, Layout |
| Several layers | Arrange, Layout |

The sheet remembers the tab you were on as you select other layers. **Replace** (or **Choose photo** for an empty frame) in a photo's **Crop** tab opens **Photos**.

For text, **Typography → Manage fonts** imports your own font files or browses
the Google Fonts catalog. Google Fonts requires a configured API key and an
internet connection; its tab is grayed out offline with connection guidance.
Previously imported or downloaded fonts stay available offline. See
[custom fonts](custom-fonts.md) for setup and supported file formats.

To replace a photo, select it and tap **Replace**. The Photos sheet then reads "Tap a photo to replace" the frame. Tapping another photo swaps it in, and so does importing a single photo. Picking a photo on the canvas while the sheet is open targets that one. **Add new instead** goes back to adding.

On the canvas, one finger selects one layer at a time. To select several, open **Layers**, tap **Select**, and tap the layers you want.

## Canvas gestures

- **Tap** a layer to select it. Tap empty canvas to clear the selection and select the slide under your finger.
- **Drag** a layer to move it, with snapping. Dragging an unselected layer selects it first.
- **Drag** empty canvas to pan. At fit zoom, a slow swipe settles on the nearest slide, and a quick flick moves one slide.
- **Swipe past the last slide** on empty canvas at fit zoom to add a blank slide at the end. Keep pulling until “Release to add slide” appears, then lift your finger: the carousel settles onto the new slide. A short pull returns to the last slide. Pinching, moving a selected layer, and zoomed panning do not add slides. The settling animation respects reduced-motion preferences, and **Undo** removes the added slide.
- **Pinch** on empty canvas to zoom around your fingers. Pinching together past the fit view shows several slides side by side. Pinching back to near fit snaps to fit.
- **Two fingers on a selected layer**: if one unlocked layer is selected and your fingers start on or just around it, pinching scales it, twisting rotates it (snapping to 45° when within 4°), and moving both fingers moves it. Releasing commits the whole change as a single undo step. Two fingers that start elsewhere zoom the canvas instead.
- **Tap an empty photo frame** to open **Photos** and fill it. Dragging the frame moves it as usual.
- **Rotate** with the round handle above the selected layer. When a photo fills the slide and leaves no room above it, the handle sits just inside the photo.
- **Double-tap** a text layer to edit it in place. The box grows with the text and stays within the screen above the keyboard. Tap **Done** above it, or tap outside it, to finish.
- **Double-tap** empty canvas while zoomed in to return to the fit view. **Fit** also resets a custom zoom or Wide view.

Touch selection follows the current position, rotation, and stacking order of the visible layers. A title above a photo remains selectable, including after moving layers or reopening a project. Layers moved across slide boundaries can be selected, dragged, and edited where they appear; selecting them keeps the canvas on the slide you are viewing.

The browser's own pinch-zoom is turned off on the canvas, so pinching only changes the canvas.

<img src="./images/mobile-swipe-add.png" alt="Pulling past the last slide reveals a blank slide preview and a Release to add slide cue." width="320" />

After an interrupted touch, you can select or move a layer again without refreshing the page. A handle resize interrupted by the browser keeps its last visible size.

A pan, pinch, two-finger layer change, handle resize, layer drag, or unfinished text edit counts as work in progress: a new version of the app waits to be offered until it finishes (see [web updates](./web-updates.md)). Interrupted drags and two-finger transforms are discarded. Text typed in place is kept when you tap **Done** or elsewhere; a hardware **Escape** key, or opening another project, discards it.

Swiping to add a slide keeps this update hold through the settling animation.

## Haptics

Mobile touch feedback uses [web-haptics](https://github.com/lochie/web-haptics).
Turn **Haptics** on or off in the **Project** sheet; the preference stays on this
device across projects and reloads, and turning it off stops any active feedback.

- A soft tick marks layer or slide selection, opening a tool or slide menu, and changing a sheet's size.
- A crisp tick marks a new alignment guide or equal gap while moving or resizing, a 45° rotation stop during a twist, or snapping the canvas back to fit. Holding the same snap point stays quiet.
- Swiping past the last slide gives one readiness pulse when the add threshold is reached, then a firmer confirmation when the slide is added. Short or canceled pulls do not confirm an addition.
- Lifting a slide to reorder it gives a confirmation pulse, and each place it passes gives a soft tick.
- Adding, duplicating, rearranging, grouping, applying grids, and replacing photos get a confirmation pulse after the change. Deleting gets a stronger pulse; Undo and Redo have their own softer pulse.
- Export gives a start pulse, two taps when the download is ready, or three taps if it fails. Canceling an export stays quiet.

Panning, scrolling, typing, continuous sliders, autosave, and disabled actions stay
quiet. Feedback stops when the app loses focus and only runs in the mobile layout.
The library uses Android's Vibration API and an iOS switch fallback. What you feel
depends on the browser, device, and system haptic settings; unsupported devices
keep the same visual feedback. Simulators cannot verify the physical feel.

<img src="./images/mobile-haptics.png" alt="The Project sheet with the saved Haptics toggle enabled." width="320" />

## Slides

- **Select**: tap a thumbnail. The strip keeps the selected one centered. Every thumbnail shows its number, slides with a GIF or video show a play mark, and the selected one shows a ⋯ mark because tapping it again opens its menu.
- **Add**: the + at the end of the strip adds a blank slide after the selected one and selects it.
- **Slide design** opens from the selected thumbnail’s menu. Toggle **Wide view** to see the whole carousel. Shuffle photos, change live grid spacing, link gap and margin, reattach slots, or apply spacing across slides.
- **Reorder**: hold a thumbnail until it lifts, then drag it. A line marks where it will land, and holding it near an end of the strip scrolls. A quick swipe still scrolls the strip.
- **Duplicate, move, or delete**: tap the selected thumbnail to open its menu with **Duplicate**, **Move left**, **Move right**, and **Delete**. Move left and Move right are dimmed at the ends, and Delete is off when only one slide is left.

## Layers

The **Layers** sheet lists the current slide's layers, top layer first. Tap a row to select it, and drag its grip to reorder. Each row shows a thumbnail, the layer's name, a lock badge when it is locked, and a visibility button. The row's ⋯ menu has **Edit properties**, **Rename**, **Duplicate**, **Lock** (or **Unlock**), and **Delete**. Group rows have a chevron to expand or collapse them. The **Select** button in the sheet header turns on multi-select; the selection bar stays available below the sheet to act on everything you picked.

## Export and phone preview

**Export** in the top bar opens a full-screen export page over the editor, sharing the same
[export settings](./web-export.md) and on-device rendering as desktop. Project backup and restore live in the **Project** sheet under **Backup**.

- The header shows the project name, slide count, and canvas format, a close button on the left, and a **Preview** pill on the right. **Preview** opens the full-screen phone preview below. Closing it returns to Export with your choices intact.
- The carousel appears as a large continuous panorama at the top. Slides left out of the export are dimmed.
- Choose **All** (downloads a ZIP), **This slide** (saves one file), or **Choose** (tap slides in the panorama, with **Select all** and **Clear**, keeping their original numbers).
- Pick **PNG**, **JPEG**, or **HDR** (disabled when the browser does not support HDR), a **1×** or **2×** size showing the resulting pixel dimensions, and **Quality** for JPEG. Animated slides offer **MP4** or **Still**; MP4 keeps the original canvas size.
- Expand **More options** to edit the **File name**.
- The sticky footer shows a one-line output summary and the primary export button. While running, it shows progress and **Cancel export**.
- After export completes, the file downloads and the footer switches to a result card with **Share images** (**Share image** for a single file) when the browser supports file sharing, so you can save to Photos or share straight to Instagram, alongside **Done** to close the page.

<img src="./images/mobile-export.webp" alt="The phone export page with panorama preview, slide scope, format tiles, and resolution controls." width="320" />

### Phone preview

Tapping **Preview** in the **Export** header opens an edge-to-edge Instagram-style preview sized 1:1 to your phone's screen—with no device bezel or fake status bar—following your system light or dark appearance:

- **Feed & Story**: slides render at full viewport width (feed formats clamped between 1.91:1 and 3:4; tall story formats open in a full-bleed Story view with top progress bars). Swipe between slides with 1:1 tracking; the `1/N` counter pill fades out after swiping. Tap the heart or double-tap a post to preview the like interaction.
- **Profile grid**: use the bottom **Home** and **Profile** tabs to switch between the post (or story) and a three-column 3:4 profile grid showing the first slide's cover crop.
- **Full screen**: tap the expand button in the top bar for an immersive black canvas that fits each slide edge to edge without cropping or chrome. Single-tap to show or hide **Exit full screen**, swipe with auto-hiding indicators, or press **Escape** to return to the feed. On browsers that support it (such as Android Chrome), full screen also uses the browser's native fullscreen mode.
- **Closing**: tap the back chevron (or close button on Story), or press **Escape** from the feed or profile view.

## Landscape

On a phone turned sideways, bottom sheets open as a panel on the right, about 46% of the screen width and no wider than 380 px, with the canvas on the left. The dock and selection bar become a rail on the left, and the slide strip becomes a column on the right, which gives the canvas the full height under the top bar. A sheet takes the column's place while it is open, and sheets have one size, so they have no drag handle. The full-screen **Export** page splits into two columns, with the panorama preview and slide scope on the left and settings and footer on the right. **Phone preview** opens straight into the immersive view filling the screen height with a dismissable hint to rotate back to portrait for the feed. The top bar shrinks, and the slide counter is hidden because there is no room for it.

## Known limitations

- Browsers without file sharing download exports as files instead of offering **Share images** to save directly to Photos.
- Two-finger transform works on one unlocked layer at a time. With several layers selected, two fingers zoom the canvas.
- Selecting several layers on touch is done through the **Layers** sheet, not by dragging a box on the canvas.
