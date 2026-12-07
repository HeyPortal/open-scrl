## Portable projects and photo export (web)

The Export panel offers selected/all slides, PNG or JPEG, 1×/2× resolution, ZIP downloads, file sharing where supported, and editable `.openscrl` ZIP backups. Restore creates a new project and validates media before writing it. These web backups are a distinct format from the native Mac app's file-wrapper packages.

Imports retain untouched originals alongside editing previews. Adaptive HDR JPEG export runs in the browser on static hosting, including GitHub Pages: it uses the regular SDR export as its base and composites a normalized gain map with the same crop, masks, rotation, blur and layer alpha. Text, borders, shapes, shadows, dimming and SDR photos attenuate highlights. The editor remains an SDR preview.

Browser inputs include Ultra HDR/Adobe and ISO 21496-1 JPEGs (SDR base, base colour space, nonnegative gain up to 8 stops), and Apple iPhone HEIC auxiliary gain maps with valid version and MakerNote headroom metadata. JPEG orientation and HEIC rotation/mirroring are preserved. The lazy HEIC decoder runs in a disposable worker; its optional PWA tools are cached after first use. Modern Chrome, Safari and Firefox provide the required canvas, image decoding, workers and WebAssembly APIs. Encoding does not require an HDR display or GPU.

Output contains XMP, MPF and ISO 21496-1 metadata. Every slide must retain visible HDR highlights after composition; the encoded gain JPEG is decoded and checked before download. SDR-only slides, animation/video, unsupported metadata and exports over 24 megapixels fail clearly without SDR substitution. The optional macOS 15+ Swift helper remains available in local Vite sessions for ISO HEIC `tmap`, HDR-base JPEGs, alternate colour-space maps and auxiliary crop inheritance that the browser pipeline cannot interpret. Run `bun run test:hdr` on a supported Mac to check that helper.

Synthetic JPEG and tiny Apple HEIC fixtures cover static Chromium export. Chromium and Firefox pass the static HDR tests under the Pages path. macOS ImageIO recognizes the resulting ISO gain map and Core Image expands the browser JPEG above SDR white. Real iPhone captures, physical-phone playback, Safari execution and Instagram upload remain unverified.

![Editor screenshot](images/web-photo-export.png)
