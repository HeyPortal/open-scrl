# Advanced seam blending

Date: 2026-11-26 · Scope: Mac app (`macos/`). The web app has no blend tool.

## Problem

A Blend Group join is a band perpendicular to one photo edge. Users can set its width and
position, let it follow detail with a dynamic-programming cut, and choose Clean, Organic
or Glow edges. Results look mechanical:

- **Shape.** The seam is always a near-straight line across the overlap, so every blend
  reads as a vertical or horizontal fade.
- **Natural look.** The transition width is uniform along the seam. It's as wide through
  a face as through open sky, and a silhouette can't sit in front of the other photo's sky.
- **Control.** Only width, position and alignment sliders exist. The amount of overlap,
  which limits every shape, can only be changed by dragging photos.
- **Photo awareness.** Matching aligns detail and colors, but nothing knows about people
  or objects. A seam can cut through a person, or cross-fade one into a ghost.

## Goals

1. Varied seam shapes: tilt, curve, wave and taper, with one-click presets and Flip.
2. More natural transitions: Brush and Grain textures, adjustable roughness, size and
   variation, and a Light and Shadow priority ("Blend If").
3. Fit the blend to a photo: an Overlap control that moves the photo chain.
4. Some photo awareness: protect subjects (Vision foreground instance and person masks),
   route the cut around them, and widen the transition through calm areas.
5. Existing projects keep their look until edited, and the canvas, stills and MP4 export
   stay identical.

## Non-goals (this phase)

- On-canvas seam handles and a seam guide overlay (phase 2).
- Radial/portal shapes and a painted refine mask (phase 3).
- Bringing blends to the web app.
- Running Vision during playback or export. Photo analysis runs once in **Update Match**
  and is saved with the join.
- A torn-paper edge. One was tried during the Blend Group work and removed. A check pins
  saved `"torn"` blends to Clean, and that stays.

## Design

### Model (`Model/SeamBlend.swift`)

New `SeamBlend` fields come after `version`, so the memberwise initializer and checks still
compile. Struct defaults and decoding fallbacks are both neutral, so saved blends are
unchanged. `placedForBlend` turns the photo-aware options on for new joins.

| Field | Range | Default | Meaning |
| --- | --- | --- | --- |
| `tilt` | -1…1 | 0 | Lean as a fraction of the overlap; ±1 runs corner to corner |
| `curve` | -1…1 | 0 | Bow at mid-seam; + bulges the foreground into its partner |
| `wave` | 0…1 | 0 | Wave amplitude, as a fraction of the overlap |
| `waveCount` | 0.5…8 | 2 | Waves along the seam |
| `taper` | -0.9…0.9 | 0 | Width × 2^(1.2·taper·(2·along − 1)); symmetric at both ends |
| `roughness` | 0…2 | 1 | Edge texture strength |
| `textureScale` | 0.25…4 | 1 | Edge texture size; scales with group resizing |
| `seed` | 0…9999 | 0 | Texture variation and wave phase |
| `luminosity` | -1…1 | 0 | +: darker pixel wins near the seam; −: lighter wins |
| `protectSubjects` | Bool | false (new joins: true) | Keep detected subjects whole |
| `adaptiveWidth` | Bool | false (new joins: true) | Widen through calm areas, tighten through detail |

Tilt is a fraction of the overlap, not an angle. A default 18 % portrait overlap is about
7:1, so any angle over roughly 7° would hit the 5–95 % clamp and kink into a dogleg.

`SeamEdgeStyle` gains `brush` and `grain`. `SeamShapePreset` (Straight, Diagonal, Arc,
Wave, Sweep) sets tilt, curve, wave and taper together.

New `SeamAnalysis` fields, also optional when decoding:

- `widthProfile` holds per-row multipliers (0.6…1.6) in `path` order. Each one is the
  square root of median calm detail over the row's detail.
- `subjectWidth`, `subjectHeight` (≤96 on the long side, validated ≤128), and
  `foregroundSubjects` / `partnerSubjects` (`Data`, base64 in JSON): 8-bit coverage in
  normalized foreground layer space, top row first. Normalized storage means `rebased`
  needs no change for group moves and scales.

`isValid` checks sizes and ranges, and `sanitized` clamps the new fields.

### Rendering (`Rendering/SeamBlend.metal`, `SeamGPU.swift`)

The refined graph keeps its shape: prepare → (soft bands) → composite → (glow).

- **Profile texture.** The 1×N path image is now `.RGBAf`: `r` holds the cut offset and `g`
  the adaptive width. Both arrays are resampled to `max(path, widths, 1)` samples.
- **Geometry.** `seamGeometry` returns a `SeamPoint` (d, along, roomPartner, roomFore,
  widthScale). The boundary fraction is
  `position + path − 0.5 + 0.9·tilt·t + 0.4·curve·(1 − 4t²) + 0.25·wave·sin(2π·count·along + phase)`,
  with `t = along − 0.5`, clamped to 0.05…0.95. The analytic slope (zero where clamped)
  normalizes `d` **and** both rooms, so tilted seams keep their true width and never cut
  at an overlap edge. All three refined kernels share it.
- **Edge textures** displace `d` in layer units, so they're stable at every zoom:
  - Organic: fBm, as before.
  - Brush: unrotated, anisotropic octaves, fast along the seam and slow across it.
  - Grain: rotated fine value noise plus coarse value noise, so the specks are rounded and
    off the pixel grid. It still flows through the multi-band blend.
  - Glow: as before.
  The seed offsets the noise domain within a bounded range.
- **Guide.** A new color kernel `seamGuide` writes `r` = 0.5 + 0.5·(luma(partner) −
  luma(fore)), with 0.5 where either photo is missing, then `g` and `b` for the subjects.
  Subjects upload as RGBA8 gray images and are clamped, scaled and blurred to the local
  extent. The guide is the composite's tenth sampler and is built only when the join uses it.
- **Light and Shadow** pushes `d` by `luminosity · 2.5·W · (lb − la)`. It fades to zero
  within one width of either overlap end, measured from the undisplaced distance.
- **Subject protection** is applied after the multi-band loop as an override, not as a
  displacement. A large push would leave halos and clip subjects at the overlap ends.
  Each subject fades out before its own photo ends, and the foreground wins a tie:
  `result = mix(mix(result, back, bgP), fore, fgP)`, with `mask` updated to match.

### Matching (`SeamRenderer.analyze`, `SeamRegions.make`, `SeamSubjects.swift`)

- `SeamSubjects.detect` rasterizes each photo **in its own frame** at ≤512 px, so a partner
  isn't judged by the sliver inside the foreground. It runs
  `VNGenerateForegroundInstanceMaskRequest` and `VNGeneratePersonSegmentationRequest(.balanced)`
  in separate `perform` calls. It drops an instance mask covering over 60 % of the photo
  (scenery), takes the max of the two masks, and ignores detections under 0.5 %.
- The mask is drawn into the foreground's space with the same transform as the partner
  raster. That happens twice: at the analysis size for cut costs, and at storage size.
- A `SeamSubjects.Cache` per matching run means a photo shared by two joins runs Vision once.
- Subject cells add `6 × coverage` to both cut costs, so seams route around people.

### Controller and UI

- `applySeamShape`, `applyBlendGroupShape` (one undo step), `flipSeamShape` and
  `varySeamTexture`.
- `setSeamOverlap` moves the foreground and every photo chained above it by one delta. The
  existing rebase in `perform` keeps the other Blend Group joins' matches.
  `finishSeamOverlap` rematches stale joins through the `completingCreation` path, so the
  drag and the match are one undo step. Overlap needs both photos unrotated and the chain
  unlocked.
- `GestureSlider` gains `onEnd`.
- Inspector sections: **Seam Blend** (partner, style, width, position), **Shape**,
  **Edge** (texture controls only for textured styles), **Photo Aware** (with match-state
  captions), and **Match** (Update Match / Remove, plus a collapsed
  **Color and Alignment** group).

### Compatibility

- `schemaVersion` is unchanged. The web app never reads `seamBlend`.
- Saved projects decode the new keys as neutral, so their pixels are identical. With
  neutral settings the shader math reduces to the previous expressions.

## Review notes

Gemini 4 Neon reviewed the first draft. Adopted:

- tilt as an overlap fraction;
- normalized rooms and zero slope where clamped;
- subject override after the bands;
- separate Vision runs and the scenery filter;
- per-photo detection in its own frame, with a cache;
- neutral struct defaults;
- symmetric taper;
- a single undo step for Overlap, and chain moves;
- the second review's fixes: re-matching only after a drag that changed something, a
  clamped slider value, saving only subjects that reach the overlap, accurate captions, and
  the new file added to the benchmark scripts' file lists;
- texture scale following group resizing;
- Flip;
- collapsed match details.

Declined:

- **Reviving Torn** under a new raw value. It was removed before, and the request is for
  natural blends.
- **Cutting Grain.** It displaces `d` like the other textures, so it doesn't bypass the
  multi-band blend.

## Verification

There's no Mac on the authoring host, so the user builds. `Tests/SeamBlendChecks.swift`
adds checks for:

- neutral decoding, and photo-aware new blends;
- a full tilt running corner to corner, Flip, and the direction of a positive curve;
- every edge style with a wave never exposing the canvas;
- Light and Shadow in both directions;
- a partner subject staying visible, with an asymmetric mask that catches a vertical flip,
  and pixels outside it unchanged;
- rejection of malformed masks and profiles;
- subject masks and all new settings surviving saves;
- Overlap: one undo step, partner fixed, and later photos moving with their overlap kept;
  a no-op drag registers nothing, and a real drag plus its re-match undo together;
- `widthProfile` matching the path length and range.

The Metal file was first type-checked with libclang against a Core Image/Metal shim on
Linux. The branch was then built and checked on an Apple M5 Pro Mac (macOS 27.3,
Xcode 27.0): `test-seam-blend.sh` (147 assertions), `test-gpu-rendering.sh` (179),
`test-canvas-rendering.sh` (35), `check-features.sh` (138) and both benchmarks pass.

A demo on real beach photos with lifeguard towers drove `SeamRenderer.analyze` and the GPU
renderer directly:

- Vision traced each tower closely. Matching with subject detection took 0.7–1.7 s per
  join, and a 1200×800 render about 35 ms.
- Protect People and Objects kept a tower whole in the foreground and in the partner.
- Adaptive Width widened through sky and sand (up to about 1.6×) and tightened to 0.6×
  through the towers.
- No render exposed the canvas within the photos.

The demo led to two changes:

- Grain first used a raw per-cell hash, which rendered as hard 3 px squares. It now uses
  rotated value noise.
- The Wave preset was raised from 0.35 to 0.7. At 0.35 a wave moved the seam only about
  ±12 px at the default overlap, which was hard to see under the soft transition.

Shapes are bounded by the overlap. At the default 18 % overlap, Diagonal and Arc read
clearly, while waves need a larger overlap or a narrower width.
