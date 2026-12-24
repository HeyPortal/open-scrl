# AGENTS.md

Guidance for coding agents (and humans) working in this repository. `CLAUDE.md` just imports this file.

Open-SCRL is a local-first photo grid / social carousel maker. The repo holds two independent codebases: a React PWA (repo root, `src/`) and the Mac app (`desktop/`), whose canvas and document are Rust on GPUI and whose panels are SwiftUI. They share only the on-disk project JSON schema (`ProjectDocumentV2`); there is no shared code. `macos/` is the earlier SwiftUI Mac app. It's no longer released, but `desktop/` compiles part of `macos/OpenSCRL` for drawing, exporting and reading projects, so keep it building.

## Web app commands

Bun 1.4+ is the package manager and script runner (`bun.lock`; don't add a `package-lock.json`). Node 22.12+ is still required because Vite, Vitest, tsc and Playwright run on Node through their bin shebangs. Path alias `@/*` → `src/*`.

```bash
bun install                # --frozen-lockfile in CI
bun run dev                # Vite dev server on :5173
bun run verify             # typecheck + lint + vitest + build + bundle:check
bun run test               # vitest run (jsdom, or Node for files marked `@vitest-environment node`; setup in src/test/setup.ts)
bunx vitest run src/core/scene/compileScene.test.ts   # single test file
bunx vitest run -t "name"  # single test by name
bun run test:e2e           # Playwright (Chromium only); auto-starts or reuses dev server on :5173
bun run test:pwa           # production Chromium offline/update lifecycle checks
bunx playwright test e2e/smoke.spec.ts
```

- Use `bun run test`, never bare `bun test`: the latter starts Bun's own test runner, which doesn't load the Vitest config, jsdom environment or setup file.
- `verify` does **not** run the Playwright tests; CI runs it alongside four editor shards (`test:e2e --fully-parallel --shard=1/4` through `--shard=4/4`) and separate root/Pages PWA jobs. Each editor runner keeps two workers; each PWA runner keeps one. The final `verify` job gates all results. Run `bunx playwright install --with-deps chromium` once first.
- CI runs the full `test:pwa` suite with both `/` and `SCRL_BASE_PATH=/open-scrl/`, then publishes GitHub Pages only after all verification succeeds on `main`. `SCRL_BASE_PATH` sets the Vite base and PWA launch URL/scope; leave it unset for root hosting. See `docs/hosting.md`. Root and Pages PWA builds both write `dist/`, so run them sequentially within one checkout; CI uses separate runners.
- Browser specs import `test` and `expect` from `e2e/fixtures/test.ts`; its automatic fixture checks uncaught errors across all tabs. Browser specs and both Playwright configs are included in `typecheck`. Keep layout assertions retryable through transitions; animation tests should sample controlled progress instead of counting rendered frames. See `docs/testing.md` for focused runs and Bun trace commands.
- `bundle:check` fails if the initial entry chunk exceeds 120 KiB gzip, so heavy deps must stay in lazy chunks/workers (see `src/app/` lazy boundaries).

## Mac app commands

Requires Rust and Xcode 27 with its Metal toolchain on macOS 27. The document, history and input code also builds and tests on Linux.

```bash
cd desktop
cargo test --locked --release
cargo clippy --locked --all-targets
./package-mac.sh dev   # target/release/Open-SCRL Dev.app, with settings and projects of its own
./package-mac.sh       # target/release/Open-SCRL.app, the app that's released
./make-dmg.sh          # package that as target/dmg/Open-SCRL-<version>.dmg
```

Use the `dev` app for testing, so checks never touch the settings, recent projects or unsaved projects of an installed Open-SCRL. The version and build number live in `desktop/Cargo.toml`.

The earlier SwiftUI app has no test target. Build it when you change `macos/`:

```bash
cd macos
xcodebuild -project OpenSCRL.xcodeproj -scheme OpenSCRL -configuration Release -derivedDataPath build build
```

## Web architecture

Layering, from framework-independent to UI:

- `src/types.ts` + `src/core/` — pure document and scene model, no React. `core/document` holds the schema, `migrations.ts` (always upgrade old persisted docs through `migrateDocument`), selectors, coordinates, and the `EditorCommand` type. `core/scene/compileScene.ts` turns a document into a flat list of positioned `SceneItem`s in a single pass.
- **Coordinate model:** all slides sit side by side on one continuous horizontal canvas; a layer's world x is `slideIndex * format.width + layer.x`. Panoramas/seam-spanning layers (`slideSeams`) and viewport culling both rely on this.
- `src/editor/documentStore.ts` — Zustand store owning the document. **Every mutation is an `EditorCommand`** (`command(label, draft => …, mergeKey?)`) applied through Immer `produceWithPatches`; history stores patches/inverse patches (80 entries / 32 MiB cap, 750 ms merge window for entries sharing a `mergeKey`) and supports transactions for drags. `sessionStore.ts` holds non-document UI state; `persistenceController.ts` handles autosave with retry. `src/store/*` are mostly compatibility re-exports of `editor/`.
- `src/storage/` — IndexedDB (via `idb`) for project documents with a transaction helper; `src/assets/` — media metadata in IndexedDB, blobs in OPFS with IndexedDB fallback, content-hash dedup, per-project association with shared media.
- `src/workers/asset.worker.ts` — import/thumbnail/HEIC work off the main thread. `src/render/resources/` — shared decoded-image cache with memory-budget eviction.
- `src/export/` — one Canvas 2D renderer (`canvas2d/render.ts`) used by `export.worker.ts` (falls back to main-thread canvas); `video.ts`/`timeline.ts` render animated slides to H.264 MP4 via WebCodecs + `mp4-muxer`; `ExportController.ts` orchestrates and zips (Zip.js). Static slides → PNG, animated → MP4. `src/lib/export.ts` is the facade the UI calls.
- **Studio UI:** `App.tsx` lazy-loads `src/app/EditorShell.tsx`, `MobileEditorShell.tsx` and `MobileHome.tsx` directly. Desktop command islands, library dock, Properties card, selection toolbar and timeline compose shared panels and commands. Supporting widgets live in `src/app/shells/studio/`; stage measurement, shortcuts and overlay services live in `shells/shared/`.
- **Theme:** `src/styles/studio/{tokens,chrome,panels,inspector,landing,mobile}.css` are imported directly by `src/index.css`. Studio tokens are the global `:root` values with a dark color scheme; Tailwind colors retain their CSS-variable contract. `src/components/canvas/canvasTheme.ts` supplies the single stable Konva palette. Keep it aligned with the CSS tokens, and preserve component overrides over Tailwind utilities when changing selectors. See `docs/design.md`.
- `src/components/` — UI; the Konva/`react-konva` canvas is in `components/canvas/`. `src/app/EditorShell.tsx`, `actions.ts`, `menus.ts` wire UI actions to store commands.
- `src/lib/` — formats, grids, snapping, GIF parsing, ids; some files are compatibility facades over `core/`/`export/`.
- **Fonts:** self-hosted from Fontsource (no CDN) in `src/fonts.css`, Latin and Latin Extended subsets only. Soft modern UI text is Onest (`'Onest Variable'`, Tailwind `font-sans`); the Open-SCRL wordmark uses Bricolage Grotesque (`'Bricolage Grotesque Variable'`). UI headings use the sans via `heading-lg/md/sm`; `heading-hero` uses Bricolage. Instrument Serif (`@fontsource/instrument-serif`, Tailwind `font-display`) is reserved for project titles and occasional display accents at 19px or larger, weight 400 with `font-synthesis: none`; never add semibold/bold to Instrument. Keep small text, controls and numbers in Onest. Never register a face named plain `'Inter'`: text layers keep that portable document name, and `src/render/fonts/families.ts` maps it to the bundled `'Inter Variable'` face for canvas rendering and editing. `loadInterFonts` loads normal and italic faces before the app mounts and independently in export workers; keep its files and unicode ranges in step with `src/fonts.css`. The interface also waits for Onest and Bricolage before mounting. Changes to `tailwind.config.js` need a dev-server restart.

Note: some files (e.g. `src/lib/export.ts`, `scripts/check-bundle.mjs`) are written in a dense, minified style; match the surrounding file rather than reformatting it.

## Mobile web editor

The mobile and desktop layouts share the document store, history, media, and export renderer. This is a responsive web layout, not a separate mobile app or project format.

- `src/app/useMobileLayout.ts` selects the phone layout at widths up to 767px, or on a coarse-pointer screen up to 500px tall. `App.tsx` lazy-loads `MobileHome` and `MobileEditorShell`; wider layouts keep the desktop Studio `EditorShell`. There are no style routers or runtime theme preferences.
- `src/components/mobile/` owns the home screen, top bar, dock, slide strip, selection actions, tool sheets, and export UI. Shared panels use their touch layout inside `BottomSheet`; base touch geometry lives in `components/mobile/mobile.css`, `home/home.css`, and `selection/inspector.css`; Studio chrome and home styling live in `styles/studio/mobile.css` and `landing.css`. The app entries wrap the shared editor/home with `.studio-mobile-shell` / `.studio-mobile-home`. Preserve safe-area insets and the canvas remeasurement when sheets or selection actions change its available size. Landscape moves sheets beside the canvas, the tools to a left rail and the slide strip to a right column.
- The touch inspector is the desktop `Inspector` with `TouchInspectorContext` set: `inspector/touch.ts` lists the tabs per layer kind, and `useTouchSections()` decides which sections show. Without that context (desktop) every section renders, so a new section needs a `show(...)` tab to appear on phones.
- `Canvas` receives `variant="mobile"`. `useTouchGestures.ts` handles pan, pinch, slide settling, and two-finger transforms; single-layer drags and handle transforms still use Konva. Avoid running both the desktop Stage touch handlers and the mobile capture listeners for one gesture.
- `mobileHitTest.ts` overrides `stage.getIntersection` only for mobile and restores it on cleanup. It tests live layer geometry in visual stacking order, including transforms and small targets, with Transformer handles taking priority. Keep this path independent of the bitmap hit canvas: Android regressions produced both empty hits and the wrong layer. Preserve selection of text above a photo and photo selection after reopening or interrupted gestures.
- A layer's owning slide can differ from the slide where it is drawn. Preserve the mobile viewport when selecting, dragging, or editing a layer moved across a seam; do not recenter only from its owning slide. Keep the continuous world-coordinate model.
- Gestures and inline drafts hold `editorActivity` until after commit or cancellation so app updates cannot reload unfinished work. Balance holds on touch cancellation, window blur, project switch, and teardown. Review `Konva.DD` and Transformer cleanup assumptions when upgrading Konva.
- Anything that opens over the phone layout (a sheet, menu, dialog or full-screen page) registers with `useBackLayer(open, close)` from `src/lib/backStack.ts`, so the phone's Back closes it instead of leaving the app. Never call `history.pushState` from a `popstate` handler; the stack adds entries only from taps.
- In the Photos sheet, taps add photos or fill empty frames in turn. They replace a photo only after **Replace** or when it was picked on the canvas while the sheet was open (`replacing` and `placedId` in `PhotosPanel.tsx`).
- `MobileTextEditor.tsx` keeps editable text at least 16px, follows `visualViewport` around the keyboard, and uses the bundled font mapping. Done/blur commits, Escape discards, and switching projects drops a stale draft; a same-project field unmount preserves typed text. Keep it keyed by project and layer.
- The mobile `PwaUpdatePrompt` stays above the dock and safe area, wraps its message above 44px actions, and retains the same save/update controller as desktop.

Mobile regression coverage lives in `e2e/mobile.spec.ts`, `e2e/mobile-activity.spec.ts`, `e2e/fonts.spec.ts`, and `e2e/pwa/updates-mobile.pwa.ts`. The gesture specs use Chromium touch emulation/CDP and the actual `window.Konva` singleton; importing a generated Vite dependency filename is brittle across tooling upgrades. Pick unused ports, for example `SCRL_E2E_PORT=5186 bun run test:e2e` and `PWA_PORT=5187 bun run test:pwa`, to avoid another worktree's server. Run builds and PWA checks sequentially because both write `dist/`. For touch changes, also check photo/text selection, move/rotate, cross-slide editing, and keyboard behavior on a physical phone when available; state separately what emulation and hardware verified.

## Mac architecture

`desktop/src/` (Rust) owns the document, undo history, canvas and input; `desktop/native/` (Swift) holds the SwiftUI panels and calls the shared renderer, exporter and media code. `native/build.sh` lists the files it compiles from `macos/OpenSCRL`. **When you change one of those files or the project schema, build `desktop/` too**: Rust reads and writes the same project JSON (`src/scene.rs`, `src/save.rs`), and nothing in CI builds it. `desktop/README.md` describes each file and the `--check` runs that compare its output with the earlier app's.

Web and Mac projects are stored separately and don't transfer between apps yet.

### Shared Swift sources

Under `macos/OpenSCRL/`: the earlier app, a SwiftUI shell with AppKit for the canvas, menus, and text editing. `desktop/` uses `Model/`, `Rendering/`, `Export/` and a few files from the rest.

- `Model/` — `Project` model; `ProjectFile.swift` encodes/decodes the web-compatible flat JSON and rejects unknown `schemaVersion`s. **Changing the schema requires updating both `src/core/document` (+ migrations) and `ProjectFile.swift`.** `SlideRecord.grid` (template id, gap, margin, ordered slot layer ids) is an optional field on both sides; grid layout math lives in `src/lib/grids.ts` (`layoutGrid`) and `Model/Grids.swift` (`layout`), and the two must stay in step.
- `Document/` — each project is an `.openscrl` file-wrapper package (`project.json` + media) via the macOS 27 SwiftUI `Document` API; `MediaStore`/`MediaImporter` handle media.
- `Rendering/` — a single Core Graphics/Core Text renderer shared by the canvas, thumbnails, and export (`Renderer.swift`, `TextLayout.swift`).
- `Editor/` — `EditorController` (split across `+Carousel/+Clipboard/+Export` extensions) is the central state/command object; `Canvas/CanvasView` is split into `+Interaction/+TextEditing/+DragAndDrop/+SlideHeaders` extensions.
- `Export/` — `CarouselExporter` (PNG/JPEG/HEIC, ZIP) and `VideoSlideRenderer` (AVFoundation MP4).

## Docs

`PLAN.md` is the original plan with proposed features (not a list of what's implemented); `PERFORMANCE_REVIEW.md` records performance/reliability fixes and known limitations. `docs/design.md` describes the Studio shell and theme contract; `docs/mobile.md` describes phone workflows, `docs/web-updates.md` describes offline/update behavior, and `docs/web-stack-upgrade.md` records the runtime upgrade and mobile integration checks. Keep README screenshots and the mobile guide in step with user-visible changes.

## Commits and pull requests

Code changes land through a PR that is merged with a merge commit (not squashed), so each commit on the branch ends up in history and should stand on its own.

The exception is docs and repo presentation: the README, `docs/`, `AGENTS.md`, `CHANGELOG.md` wording, and README images or logos can be committed and pushed straight to `main` when a maintainer asks. Anything that touches `src/`, `macos/`, `e2e/`, `public/`, build config, or CI still goes through a PR.

**Remotes.** `origin` is `HeyPortal/open-scrl`, the canonical repo. Maintainers push branches there. Contributors push to their fork (e.g. the `nelson-ens` remote) and open the PR against `HeyPortal/open-scrl:main`. CI on a fork PR waits until a maintainer approves the run.

**Branches.** Branch from an up-to-date `main`:

- `feature/<short-topic>` for features and fixes (e.g. `feature/photo-frame-workflows`)
- `release/macos-vX.Y.Z` for a Mac release (see below)

Rebase on `main` before asking for review if it has moved, and say in the PR what conflicted and how you resolved it.

**Commits.**

- Subject in the imperative and sentence case, no trailing period, about 70 characters max: `Preserve photo frames and add shuffle and explicit swap`. Conventional prefixes (`fix(grid): …`, `feat(mac): …`) have also been used and are fine, but use one style throughout a branch.
- Add a body when the why isn't obvious from the subject. Wrap it at 72 columns.
- Keep each commit buildable. Split unrelated changes, and when a feature touches both apps it's fine to commit web and Mac separately (`… (web)` / `feat(mac): …`).
- Agents end the message with a `Co-Authored-By:` trailer for the model that wrote it.
- Don't commit build output (`dist/`, `macos/build/`, `desktop/target/`, `test-results/`) or local media.

**Before opening a PR,** run what CI runs. If you skip a step, say so in the PR.

```bash
bun run verify
bun run test:e2e
bun run test:pwa
```

If you touched `desktop/`, run its tests and clippy, and build `./package-mac.sh dev` on a Mac. If you touched `macos/`, also build it in Xcode 27 and run the scripts in `macos/Scripts/` that cover your change (`test-gpu-rendering.sh`, `test-canvas-rendering.sh`, `test-seam-blend.sh`, `check-features.sh`; see `docs/mac.md`). If you changed the project schema, update `src/core/document` (plus a migration), `ProjectFile.swift` and `desktop/src/scene.rs` in the same PR.

**Opening the PR.** Use `gh pr create --repo HeyPortal/open-scrl --base main`. The title has the same style as a commit subject. In the body:

- `## Summary`: what changed for the user and why, in a few bullets or a short paragraph
- Changes worth calling out for review (file or component names help), and anything left out on purpose
- `## Verification`: the commands you ran with their results (test counts), plus manual checks. Be explicit about what you couldn't run, such as "Mac app not built: no Metal toolchain here."
- `Closes #N` for each issue it resolves
- Screenshots or a short recording for UI changes
- PRs written by an agent end with the `🤖 Generated with …` line

Update the README or `docs/` when user-visible behavior changes. Keep the README short and put detail in `docs/`.

## Mac releases

1. Branch `release/macos-vX.Y.Z` from `main`.
2. In `desktop/Cargo.toml`, set `version` to `X.Y.Z` and raise `build` by one. Run `cargo check` so `Cargo.lock` follows.
3. Add an entry at the top of `CHANGELOG.md`: `## X.Y.Z — YYYY-MM-DD (build N)`, a one-line summary, user-facing bullets (no internals), and a `[Changes since <prev>](https://github.com/HeyPortal/open-scrl/compare/macos-v<prev>...macos-vX.Y.Z)` link.
4. Point the download link in `README.md` at the new tag. Commit as `Prepare Mac X.Y.Z release and changelog` and open the PR. Releases may be bundled with the feature PR they ship.
5. After merging, from the merge commit on `main`: run `./package-mac.sh` and `./make-dmg.sh` in `desktop/`, then `shasum -a 256 Open-SCRL-X.Y.Z.dmg > SHA256SUMS.txt` in `desktop/target/dmg/`. The package script builds from scratch in a neutral folder and refuses an app that names the account it was built in.
6. Publish:

   ```bash
   gh release create macos-vX.Y.Z --repo HeyPortal/open-scrl --target main \
     --title "Open-SCRL for Mac X.Y.Z" --notes-file <notes.md> \
     desktop/target/dmg/Open-SCRL-X.Y.Z.dmg desktop/target/dmg/SHA256SUMS.txt CHANGELOG.md
   ```

   The notes start with `## What's new` and follow the changelog entry. Builds are ad-hoc signed and not notarized.

## Web releases

The web app is live as soon as `main` passes CI, so a web release is a tag and notes. Raise `version` in `package.json` in the PR, then publish `web-vX.Y.Z` with `--title "Open-SCRL X.Y for Web"` and notes that start with `## What's new`. Point the web link under **What's new** in `README.md` at it.

Tags, releases, and pushes to `origin` are public. Agents should confirm with the user before creating or publishing any of them.
