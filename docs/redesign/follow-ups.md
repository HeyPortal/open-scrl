# Studio follow-ups

Remaining polish work for the Studio web design. These items are separate
from making Studio the only design and from the home redesign.

- Desktop: when the rightmost slide scrolls under it, the collapsed Properties pill overlaps the top-right of
  the slide band. Fixing it needs a stage inset in `Canvas`.

Photo Flip would require a document-model feature, since the schema has no
flip property. It is outside this design work.

## Done

- Phone menus now use the Studio menu look. Their touch sizes live beside the desktop rules in
  `src/styles/studio/overlays.css` and use `--radius-panel` and `--radius-control`.
