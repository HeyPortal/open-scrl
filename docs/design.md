# Studio web design

Studio is the web app’s design on desktop and phones: a deep dark dotted
stage, teal controls and floating glass panels. The colors come from the app
icon: teal from its background for buttons, selection and focus, and blue,
coral and gold from its waves and sun for format previews, grid starters and
fallback project covers. Canvas alignment guides are coral, so they never read
as part of a teal selection.

Three teals do different jobs. `accent` is the bright one for controls on dark
panels, with `accent-ink` for text on it. `accent-hover` is its lighter hover and
press color. `accent-strong` is deeper, for outlines over photos and white
slides and for switches that are on: it keeps 3:1 against both white and the
dark stage. `success` is a leafy green so "Saved" stays apart from the accent.
`canvasTheme.test.ts` checks these contrasts and that Konva uses the same colors.

Controls share a few rules:

- Primary buttons are flat `accent` plus `--sheen-accent` and `--shadow-accent`.
  One per screen area; everything else is `btn-secondary` or `btn-ghost`.
- Hover changes the surface, press shrinks the control a little (not under
  reduced motion), and keyboard focus adds a 2px outline. Hover styles apply only
  where a pointer can hover, so tapped tiles don't stay lit on phones.
- Anything revealed on hover also shows on keyboard focus and on touch screens.
- The chosen part of a segmented control uses `bg-raised`. Drop-downs use the
  shared `--chevron`. Sliders fill from the left, or outward from zero when
  their range crosses it.

Soft modern typography uses self-hosted Bricolage Grotesque for the Open-SCRL
wordmark, Onest for interface text and headings, and Instrument Serif for
saved-project titles. The phone wordmark is 28px. Instrument stays at weight
400 without synthesized bold. Document text keeps its bundled Inter face;
changing interface fonts does not change saved text layers or exports.

Text box side handles rewrap at the current font size while dragging; their
height follows the text. The opposite top corner stays in place, including
on rotated layers. Hold Alt/Option to resize around the center. Shrink-to-fit
boxes retain all resize handles and recompute their fitting font size during
the drag. Text handles snap only the moving edge; rotating text keeps its
center fixed. Releasing a handle saves the preview as one undo step, and
losing window focus discards an unfinished resize. Wheel zoom uses the canvas
origin at the new zoom to preserve the point under the cursor within the
available scroll bounds.

Moving or resizing a layer also snaps to equal spacing: when a gap between the
layer and its neighbour comes within the snap threshold of another
layer-to-layer gap on the same slide, or the layer would sit centred between
two neighbours, it snaps there. Gold measure markers label every equal gap
while the snap holds and fade out on release. Only the part of a layer on the
slide counts, so a layer over a seam is measured by its on-slide portion. The
threshold is the same as for alignment, and the nearer of the two snaps wins.

Typography's **Manage fonts** dialog imports
local font files and downloads Google Fonts families into a shared local
library. The Google Fonts tab is disabled offline; saved fonts remain usable.
See [Custom fonts](custom-fonts.md) for setup and storage behavior.

The home screen is one calm column on desktop and phones: a format row with
name and Create, expandable grid starters, then recent projects shown as
strips of their opening slides. A soft brand glow replaces the dotted stage
there; there is no marketing hero.

`src/index.css` imports `src/styles/studio/` directly. `tokens.css` defines
all global `:root` values and `color-scheme: dark`; `chrome.css`, `panels.css`,
`inspector.css`, `landing.css` and `mobile.css` style their respective areas.
Tailwind retains `bg`, `ink`, `accent`, `accent-ink`, `line`, `canvas-bg`,
`canvas-dot`, `rounded-panel`, `rounded-control` and `shadow-panel` names.
Alpha-bearing colors multiply the token’s base opacity by utility opacity.
Keep the single `canvasTheme` object aligned with these CSS tokens; Konva
uses its stable values without reading computed CSS during rendering.
Document colors, presets and simulated feeds are content; changing the shell
palette must not recolor them. Fallback project covers use brand tokens.

`AppLogo` uses `public/app-icon.png`, the same artwork as the Mac app and
GitHub README (`docs/images/logo.png`): one picture, a sun over the sea, laid
across two slides. Its source is `macos/Design/AppIcon.icon`, an Icon Composer
document. When it changes, render the PNGs from it with Icon Composer's
`ictool`. The Apple touch icon and maskable PWA icon fill their whole square,
because phones crop them to a shape; the maskable one keeps its slides inside
the central safe circle.

Give the favicon, touch icon and `pwa-*` files new names whenever the artwork
changes, and update `index.html` and `vite.config.ts`. Chrome treats a web app's
icon address as permanent and keeps the old picture for people who installed the
app if only the file behind it changes. An iPhone keeps the icon it saved until
the app is removed from the Home Screen and added again.

`App.tsx` keeps independent lazy desktop, phone editor and phone home
entries. The desktop editor has a command island for project name, format,
undo/redo and action search, plus a save/preview/export island. The tool dock
opens a library card; its active button or Escape closes it. Selection opens
Properties with Design and Layers tabs. With no selection, Layers and Slide
design open that card. Closing Properties clears selection. The timeline
provides slide previews, animated badges, sorting and slide actions, plus
zoom, fit, wide view and quick Slide PNG export. The top-bar Export button
opens shared [export settings](web-export.md) in a desktop dialog; on phones
they appear in a full-height sheet with a fixed action footer.

Cards occupy measured flex space rather than covering the fitted canvas. The library card animates its width open and closed, so the canvas frame narrows and refits smoothly instead of jumping; while closing it is inert.
`useStageMeasurement` observes the canvas frame; each editor mounts shared
shortcuts, drag/drop fallback and `EditorShellServices` once. The desktop
selection toolbar follows rotated world bounds, owning slides, scrolling
and zoom, hides during editor activity or offscreen, and uses shared actions.
Its geometry assumes the canvas’s 32px desktop inset and leaves room for
the Transformer rotation handle above a layer.

The phone editor wraps the shared touch layout with glass islands in flow.
Keep safe areas, sheet geometry, synchronous remeasurement and all gesture,
hit-testing, draft and activity lifecycles intact. Photos uses the import
drop zone in both the desktop library and phone sheet. See [mobile.md](mobile.md)
for the touch workflow and [AGENTS.md](../AGENTS.md) for implementation rules.

The desktop and phone home screens follow [studio-home.md](redesign/studio-home.md);
the [polish follow-ups](redesign/follow-ups.md) remain separate work.
