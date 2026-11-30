# Linked media in Mac projects

Date: 2026-11-30 · Scope: Mac app (`macos/`). The web app stores media separately and never
reads the Mac `assets` list.

## Problem

An `.openscrl` package copied every imported photo and video into `Media/`, whether or not
it was used. A project built from a few hundred library photos grew to gigabytes while its
slides used a dozen. Imports also copied each file into a temporary working folder first.

## Decisions

- Importing from a drive or folder links to the original file. Nothing is copied.
- Saving stores the photos and videos used on slides, so slides still render when the
  project moves to another Mac or is shared with AirDrop.
- Media that isn't used stays a link and costs no space.
- Photos-library imports link to the Photos library (the user's choice). Open-SCRL asks
  for access the first time a linked item has to be shown or reloaded.
- Pasted images have no original, so they're saved only while used.
- Older projects lose nothing automatically (the user's choice). **Remove Unused
  Copies…** frees their space on request.

"Used" means `Project.usedAssetIDs`: any layer's image or any slide's background photo,
including hidden layers and layers outside the slide bounds.

## Model

`MediaAsset.origin: MediaOrigin?`, decoded as `nil` from older projects:

- `kind`: `file`, `photos` or `pasted`;
- `bookmark` and `path` for files. The bookmark is a plain URL bookmark, since the app
  isn't sandboxed. It resolves with `.withoutUI` and `.withoutMounting`.
- `photosID`: the `PHAsset` local identifier, which belongs to one Mac's library.

`project.json` gains `packageVersion: 2`. A newer package version is refused with a
request to update. `schemaVersion` stays 2. The `assets` list is a Mac-only extension.

## What a save keeps (`MediaSaving.decide`)

| Origin | Used | Not used |
| --- | --- | --- |
| none (copy from an older version) | stored | stored, until **Remove Unused Copies…** |
| file | stored | link if the original is found; otherwise stored, when the bytes are readable |
| photos | stored | link if Photos confirms it; if it can't be checked, stored only when the package already stores it |
| pasted | stored | dropped from the saved project |

Used media that can't be read, such as media on a disconnected drive, is saved as a link.
The Media panel then shows a persistent notice.

## Media store (`Document/MediaStore.swift`)

The store keeps three separate maps, so it can never delete an original:

- package wrappers from the saved package;
- working copies it owns in its temporary folder: Photos and pasted media, and package
  media kept readable after a save leaves it out;
- linked originals, which it never modifies.

How links are read:

- File links resolve lazily, then the original is cached for the session. A failed
  resolution isn't retried for 10 s, so redraws stay cheap. Saves reuse that result;
  the background link check looks again.
- `prepare(_:)` fetches a Photos original into a working copy, through a partial file
  then a move. It merges concurrent fetches.
- Library tiles at 512 px or smaller use `PHImageManager` thumbnails, so showing the
  library never downloads full originals.
- Files are read with `.mappedIfSafe`. A mapped file on a drive that's unplugged would
  crash the app. Linked images decode from their URL through ImageIO.

Package wrappers are read lazily. A save replaces the package, so before a save leaves
stored media out, `leavePackage` stops reading it from the package. If the original
wasn't just confirmed, it first writes a working copy, through a partial file and a move,
so undo can bring the media back.

A save also lists **retained** media: media it can't read but must not lose, either
because it's used or because its original isn't confirmed. `makeFileWrapper` carries
those over from the previous package. The store remembers what the last save kept,
because a copy stored earlier in the session isn't a package wrapper yet.

The project's assets are the source of truth for links. Cached originals and links
refreshed by a save apply only while the asset keeps the link they came from, so undoing
Locate… or a relink, or File ▸ Revert To, never leaves a stale link behind.
**Remove Unused Copies…** clears the undo history and purges the store instead, rather than
duplicating gigabytes for undo.

## Import

- **Files** from the file importer, drag and drop, or Open With are linked in place.
  Their hash and description are read from the original.
- **Temporary files**, such as files from temporary and cache folders, app containers, the
  Trash or another `.openscrl` package, are copied with origin `pasted`.
- **Photos picker** items use `itemIdentifier` with `preferredItemEncoding: .current`, so
  they match the current version a later fetch returns.
- **Duplicates** reuse the existing asset. If the existing asset is a copy, pasted, or
  missing its original, a re-imported original links it.
- **Layers pasted from another project** keep their source's link.

Media is prepared before it's used by export (stills and video slides), seam matching,
playback and the image cache.

## Editor UI

- Media tiles show a link badge when only the link is saved, a warning when the original is
  missing, and a clipboard badge on pasted media that won't be saved.
- A tile's context menu has **Show in Finder** and **Locate Original…**. Locating one also
  relinks other missing files from that folder whose names, sizes and SHA-256 match.
- Links are checked in the background when the window opens and when the app becomes
  active.
- Notices in the Media panel cover used media that couldn't be stored, and unused copies,
  with their size and **Remove Unused Copies…**.
- The Photos library entitlement
  (`com.apple.security.personal-information.photos-library`) and
  `NSPhotoLibraryUsageDescription` are required under the hardened runtime.

## Compatibility

- Older projects open unchanged, with every asset stored.
- Version 0.5.7 and earlier ignore `origin` and `packageVersion`. Linked-only media shows
  as missing there, and saving from those versions drops the links. Used media is always
  stored, so slides stay intact.
- AirDrop sharing sends the stored media. Links point at the sender's disks and Photos
  library, so they show as missing on another Mac.

## Review notes

Gemini 4 Neon reviewed the design before the code.

Adopted:

- the lazy-wrapper data-loss case, fixed by leaving the package before it's replaced;
- no cached wrappers for external files;
- the Photos entitlement and current-version resources;
- PHImageManager thumbnails;
- negative caching and placeholders;
- `.mappedIfSafe`;
- capturing the project before any wait in `snapshot`;
- more prepare sites;
- more transient-file locations;
- duplicate relinking;
- hash-checked Locate;
- separate store maps;
- cutting `relativePath`, since the document URL is unreliable;
- `packageVersion`.

Adapted: an unconfirmed Photos link is trusted only when the package doesn't already store
it. Otherwise every Photos import would be stored, because the picker doesn't grant library
access.

Declined for now: copying file promises synchronously inside drop handlers. Imports
already copied asynchronously before this change.

Neon's code review found:

- a copy stored earlier in the session that a later save would delete once its original
  disappeared, fixed with retained media;
- a Photos thumbnail callback that could resume twice;
- a non-atomic, unlocked working-copy write;
- a link cache that overrode undo and Revert;
- disk access while drawing tiles;
- stale originals breaking video reads;
- library tiles falling back to full Photos downloads;
- Photos messages offering Locate, which doesn't exist for Photos.

All are fixed.

## Verification

Run on an Apple-silicon Mac (macOS 27.3, Xcode 27.0), rebased on the advanced blend merge:

- `Scripts/test-linked-media.sh` passes 47 assertions;
- `test-seam-blend.sh` passes 147, `test-gpu-rendering.sh` 179, `test-canvas-rendering.sh` 35
  and `check-features.sh` 138;
- `benchmark-seam-blend.sh` runs.

The checks cover:

- importing;
- the save rules;
- saving and reopening;
- bookmarks following a renamed original;
- leaving the package with and without a confirmed original;
- a copy surviving when its original disappears between saves;
- links following the project's assets;
- a moved original during file reads;
- undo after a save dropped pasted media;
- Photos fetch deduplication and deleted items, through a fake fetcher;
- re-import relinking;
- Remove Unused Copies;
- package versions.

Photos access prompts, real Photos fetches and the Media panel UI still need a manual pass.
