//! Draws slides. On a Mac this is Open-SCRL's own Core Image and Metal renderer. Elsewhere it
//! is a small CPU renderer for cropped photos.
use crate::scene::{Deck, Request, SpriteRequest, VideoTrim};
use anyhow::{Context, Result, ensure};
use gpui::{Bounds, Corners, Pixels, RenderImage, Window};
use image::RgbaImage;
#[cfg(target_os = "macos")]
use objc2_core_foundation::CFRetained;
#[cfg(target_os = "macos")]
use objc2_core_video::{CVPixelBuffer, CVPixelBufferGetHeight, CVPixelBufferGetWidth};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
};

/// Why Photos didn't provide an item.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Trouble {
    NoAccess,
    /// It's no longer in the library, or belongs to another Mac's.
    Gone,
    Failed,
}

/// PNG exports want straight alpha without modifying transparent pixel RGB.
fn unpremultiply_export(mut image: RgbaImage) -> RgbaImage {
    for p in image.pixels_mut() {
        let a = u16::from(p[3]);
        if a != 255 && a != 0 {
            for c in &mut p.0[..3] {
                *c = ((u16::from(*c) * 255 + a / 2) / a).min(255) as u8;
            }
        }
    }
    image
}

/// Unpremultiplies premultiplied BGRA pixels and bleeds adjacent opaque/translucent RGB into
/// immediate `a == 0` neighbors so GPU bilinear filtering never darkens anti-aliased edges.
fn unpremultiply_bleed(mut image: RgbaImage) -> RgbaImage {
    let (w, h) = (image.width() as usize, image.height() as usize);
    let raw = image.as_mut();
    for px in raw.as_chunks_mut::<4>().0 {
        let a = u16::from(px[3]);
        if a != 255 && a != 0 {
            for c in &mut px[..3] {
                *c = ((u16::from(*c) * 255 + a / 2) / a).min(255) as u8;
            }
        }
    }
    // Single 4-neighbor bleed for transparent pixels bordering visible pixels.
    let stride = w * 4;
    for y in 0..h {
        let row = y * stride;
        for x in 0..w {
            let i = row + x * 4;
            if raw[i + 3] != 0 {
                continue;
            }
            let (mut b, mut g, mut r, mut n) = (0u32, 0u32, 0u32, 0u32);
            let mut add = |j: usize| {
                if raw[j + 3] > 0 {
                    b += u32::from(raw[j]);
                    g += u32::from(raw[j + 1]);
                    r += u32::from(raw[j + 2]);
                    n += 1;
                }
            };
            if x > 0 {
                add(i - 4);
            }
            if x + 1 < w {
                add(i + 4);
            }
            if y > 0 {
                add(i - stride);
            }
            if y + 1 < h {
                add(i + stride);
            }
            if let Some(b) = b.checked_div(n) {
                raw[i] = b as u8;
                raw[i + 1] = (g / n) as u8;
                raw[i + 2] = (r / n) as u8;
            }
        }
    }
    image
}

/// Saves a slide at full size. Moving slides become MP4s where the platform can encode them.
pub fn export(deck: &Deck, slide: usize, path: &Path) -> Result<()> {
    #[cfg(target_os = "macos")]
    if path.extension().is_some_and(|e| e == "mp4") {
        return platform::movie(&deck.request(slide), path);
    }
    Ok(unpremultiply_export(platform::full(&deck.request(slide))?).save(path)?)
}
/// Draws a slide for the screen in BGRA. `stamp` identifies the movie frames last drawn, and the
/// result is `None` when they haven't changed. Start from 0 to always draw.
pub fn draw(
    request: &Request,
    time: f64,
    scale: f32,
    stamp: &mut isize,
) -> Result<Option<RgbaImage>> {
    platform::draw(request, time, scale, stamp)
}
/// A drawn slide or photo that GPUI can paint.
#[derive(Clone)]
pub enum Picture {
    Image(Arc<RenderImage>),
    /// Still on the GPU, so showing it copies nothing.
    #[cfg(target_os = "macos")]
    Surface(CFRetained<CVPixelBuffer>),
}
// SAFETY: Core Video buffers can be retained and released on any thread, and nothing writes to
// one after it is drawn.
#[cfg(target_os = "macos")]
unsafe impl Send for Picture {}

impl Picture {
    fn new(image: RgbaImage) -> Self {
        Self::Image(Arc::new(RenderImage::new([image::Frame::new(image)])))
    }
    pub fn size(&self) -> [f32; 2] {
        match self {
            Self::Image(image) => {
                let size = image.size(0);
                [size.width.0 as f32, size.height.0 as f32]
            }
            #[cfg(target_os = "macos")]
            Self::Surface(s) => [
                CVPixelBufferGetWidth(s) as f32,
                CVPixelBufferGetHeight(s) as f32,
            ],
        }
    }
    pub fn bytes(&self) -> usize {
        let [w, h] = self.size();
        w as usize * h as usize * 4
    }
    pub fn paint(
        self,
        clip: Bounds<Pixels>,
        at: Bounds<Pixels>,
        corners: Corners<Pixels>,
        window: &mut Window,
    ) {
        match self {
            Self::Image(image) => {
                if let Err(e) = window.paint_image(clip, at, corners, image, 0, false) {
                    eprintln!("Cannot show a picture: {e:#}");
                }
            }
            #[cfg(target_os = "macos")]
            Self::Surface(buffer) => window.paint_surface(at, buffer),
        }
    }
    pub fn retire(self, window: &mut Window) {
        match self {
            Self::Image(image) => _ = window.drop_image(image),
            #[cfg(target_os = "macos")]
            Self::Surface(_) => {}
        }
    }
}

/// A slide to show, and whether it has all its detail. It doesn't wait for photos that aren't
/// decoded yet, so follow a rough one with `prepare`. A `live` slide is about to change again, so
/// where the platform can, it stays on the GPU at slightly lower color detail.
pub fn picture(
    request: &Request,
    time: f64,
    scale: f32,
    live: bool,
    stamp: &mut isize,
) -> Result<Option<(Picture, bool)>> {
    let scale = limit(request, scale);
    #[cfg(target_os = "macos")]
    if live {
        let drawn = platform::surface(request, time, scale, stamp)?;
        return Ok(drawn.map(|(buffer, sharp)| (Picture::Surface(buffer), sharp)));
    }
    let _ = live;
    let drawn = platform::draft(request, time, scale, stamp)?;
    Ok(drawn.map(|(image, sharp)| (Picture::new(image), sharp)))
}
/// Renders one standalone static layer at `(0, 0)` into a tight transparent sprite.
/// Returns `(picture, [origin_x, origin_y, logical_w, logical_h], sharp)`.
pub fn sprite(request: &SpriteRequest, scale: f32) -> Result<(Picture, [f32; 4], bool)> {
    let (image, rect, sharp) = platform::sprite(request, scale)?;
    Ok((Picture::new(unpremultiply_bleed(image)), rect, sharp))
}
/// Decodes what a standalone layer sprite's draft lacked. Blocks.
pub fn prepare_sprite(request: &SpriteRequest, scale: f32) {
    platform::prepare_sprite(request, scale);
}
/// GPUI can't hold textures wider than 16384 pixels.
fn limit(request: &Request, scale: f32) -> f32 {
    scale.min(8192. / request.w.max(request.h) as f32)
}
/// Decodes what a slide needs to show all its detail. Blocks.
pub fn prepare(request: &Request, time: f64, scale: f32) {
    platform::prepare(request, time, limit(request, scale));
}
/// A photo at whatever detail is ready, if any is.
pub fn glimpse(path: &Path) -> Option<Picture> {
    platform::still(path, 0).ok().map(Picture::new)
}
/// The BGRA pixels of a small version of a photo, or of a video's first frame. One that isn't
/// ready is decoded, so ask for many at once with `glance_all` first.
pub fn glance(path: &Path) -> Option<RgbaImage> {
    let ready = platform::still(path, 0);
    ready.or_else(|_| platform::still(path, 256)).ok()
}
/// Gets several photos ready for `glance`, side by side.
pub fn glance_all(paths: &[&Path]) {
    let next = std::sync::atomic::AtomicUsize::new(0);
    let work = || {
        while let Some(path) = paths.get(next.fetch_add(1, std::sync::atomic::Ordering::Relaxed)) {
            glance(path);
        }
    };
    std::thread::scope(|s| {
        for _ in 0..paths.len().min(8) {
            s.spawn(work);
        }
    });
}
/// Decodes a photo for the screen, at most `edge` pixels on its longest side.
pub fn still(path: &Path, edge: u32) -> Result<Picture> {
    platform::still(path, edge).map(Picture::new)
}
/// Decodes one standalone movie frame into a GPUI surface without the scene compositor.
/// Returns `Ok(None)` if the frame is unchanged since `stamp` or has no video track.
pub fn video_frame(
    path: &Path,
    trim: Option<VideoTrim>,
    edge: u32,
    time: f64,
    stamp: &mut isize,
) -> Result<Option<Picture>> {
    platform::video_frame(path, trim, edge, time, stamp)
}
pub use platform::{
    bookmark, bookmarked, keep_version, match_seams, move_item, open, photos_access, photos_check,
    photos_fetch, register_session, restore_version, size, text_layout, trim_cache, warm,
    write_thumbnail,
};
#[cfg(target_os = "macos")]
pub use platform::{full_still, original_still, pixels, surface_pixels};

#[cfg(target_os = "macos")]
mod platform {
    use super::*;
    use crate::text::Layout;
    use std::{
        ffi::{CString, c_char, c_void},
        os::unix::ffi::OsStrExt,
    };

    unsafe extern "C" {
        fn studio_open(path: *const c_char) -> bool;
        fn studio_bookmark(
            path: *const c_char,
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        ) -> bool;
        fn studio_bookmark_path(
            bookmark: *const c_char,
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        ) -> bool;
        fn studio_photos_access() -> bool;
        fn studio_photos_check(
            ids: *const u8,
            len: usize,
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        );
        fn studio_photos_fetch(
            id: *const c_char,
            folder: *const c_char,
            name: *const c_char,
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        ) -> i32;
        fn studio_register_session(path: *const c_char, from: *const c_char) -> bool;
        fn studio_write_thumbnail(json: *const u8, len: usize, path: *const c_char) -> bool;
        fn studio_frame(
            json: *const u8,
            len: usize,
            width: usize,
            height: usize,
            time: f64,
            mode: i32,
            stamp: *mut isize,
            out: *mut u8,
        ) -> i32;
        fn studio_prepare(json: *const u8, len: usize, width: usize, height: usize, time: f64);
        fn studio_warm(path: *const c_char, video: bool);
        fn studio_text_layout(
            json: *const u8,
            len: usize,
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        ) -> bool;
        fn studio_match_seams(
            json: *const u8,
            len: usize,
            ids: *const u8,
            ids_len: usize,
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        ) -> bool;
        fn studio_movie(json: *const u8, len: usize, path: *const c_char) -> bool;
        fn studio_original_still(
            json: *const u8,
            len: usize,
            width: usize,
            height: usize,
            out: *mut u8,
        ) -> bool;
        fn studio_surface(
            json: *const u8,
            len: usize,
            width: usize,
            height: usize,
            time: f64,
            stamp: *mut isize,
            out: *mut *mut CVPixelBuffer,
        ) -> i32;
        fn studio_video_frame(
            path: *const c_char,
            edge: usize,
            time: f64,
            trim_start: f64,
            trim_end: f64,
            stamp: *mut isize,
            out: *mut *mut CVPixelBuffer,
        ) -> i32;
        fn studio_still(
            path: *const c_char,
            edge: usize,
            target: *mut c_void,
            allocate: extern "C" fn(*mut c_void, usize, usize, bool) -> *mut u8,
        ) -> bool;
        fn studio_size(path: *const c_char, video: bool, size: *mut f64) -> bool;
        fn studio_layer(
            json: *const u8,
            len: usize,
            scale: f64,
            target: *mut c_void,
            allocate: extern "C" fn(*mut c_void, usize, usize, f64, f64, f64, f64) -> *mut u8,
        ) -> i32;
        fn studio_prepare_layer(json: *const u8, len: usize, scale: f64);
        fn studio_trim_cache();
        fn studio_keep_version(path: *const c_char) -> bool;
        fn studio_restore_version(path: *const c_char, date: f64) -> bool;
        fn studio_move_item(from: *const c_char, to: *const c_char, why: *mut *mut c_char) -> bool;
        fn studio_free_cstring(text: *mut c_char);
    }

    /// What a frame is for: see `studio_frame`.
    const EXPORT: i32 = 0;
    const PREVIEW: i32 = 1;
    const DRAFT: i32 = 2;

    /// Test binaries don't sit beside the shaders, so they say where they are.
    fn shaders() {
        #[cfg(test)]
        {
            static ONCE: std::sync::Once = std::sync::Once::new();
            // SAFETY: This runs once, before the renderer first reads the environment.
            ONCE.call_once(|| unsafe {
                let path = concat!(env!("OUT_DIR"), "/default.metallib");
                std::env::set_var("OPENSCRL_METALLIB", path)
            });
        }
    }
    pub fn open(project: &Path) -> Result<()> {
        shaders();
        let path = CString::new(project.as_os_str().as_bytes())?;
        ensure!(
            unsafe { studio_open(path.as_ptr()) },
            "Cannot read this project"
        );
        Ok(())
    }
    /// Keeps the project on disk as a version, as macOS does for documents.
    pub fn keep_version(project: &Path) -> bool {
        CString::new(project.as_os_str().as_bytes())
            // SAFETY: The path is null-terminated.
            .is_ok_and(|path| unsafe { studio_keep_version(path.as_ptr()) })
    }
    /// Replaces the project with its version from `date`, in seconds since 2001.
    pub fn restore_version(project: &Path, date: f64) -> Result<()> {
        let path = CString::new(project.as_os_str().as_bytes())?;
        ensure!(
            // SAFETY: The path is null-terminated.
            unsafe { studio_restore_version(path.as_ptr(), date) },
            "That version can’t be read"
        );
        Ok(())
    }
    /// Moves a folder to another disk.
    pub fn move_item(from: &Path, to: &Path) -> Result<()> {
        let (from, to) = (
            CString::new(from.as_os_str().as_bytes())?,
            CString::new(to.as_os_str().as_bytes())?,
        );
        let mut why = std::ptr::null_mut();
        // SAFETY: Both paths are null-terminated. Swift hands over a string only if it fails.
        if unsafe { studio_move_item(from.as_ptr(), to.as_ptr(), &mut why) } {
            return Ok(());
        }
        if why.is_null() {
            anyhow::bail!("The project couldn’t be moved.");
        }
        // SAFETY: Not null, so it's a null-terminated string that's ours to free, once.
        let text = unsafe { std::ffi::CStr::from_ptr(why) }
            .to_string_lossy()
            .into_owned();
        unsafe { studio_free_cstring(why) };
        anyhow::bail!(text)
    }
    /// Notes where a project is now. `from` is where it was opened or first kept: what the editor
    /// says it hasn't changed is still what was saved there.
    pub fn register_session(project: &Path, from: Option<&Path>) -> Result<()> {
        let path = CString::new(project.as_os_str().as_bytes())?;
        let from = from.map_or(&b""[..], |p| p.as_os_str().as_bytes());
        let from = CString::new(from)?;
        ensure!(
            unsafe { studio_register_session(path.as_ptr(), from.as_ptr()) },
            "Cannot register saved project"
        );
        Ok(())
    }
    pub fn write_thumbnail(request: &Request, out: &Path) -> bool {
        let Ok(path) = CString::new(out.as_os_str().as_bytes()) else {
            return false;
        };
        shaders();
        unsafe { studio_write_thumbnail(request.json.as_ptr(), request.json.len(), path.as_ptr()) }
    }
    fn render(
        request: &Request,
        time: f64,
        (w, h): (u32, u32),
        mode: i32,
        stamp: &mut isize,
    ) -> Result<Option<(RgbaImage, bool)>> {
        shaders();
        let mut out = RgbaImage::new(w, h);
        // SAFETY: Swift reads the request and fills exactly w * h * 4 bytes before returning.
        let status = unsafe {
            studio_frame(
                request.json.as_ptr(),
                request.json.len(),
                w as usize,
                h as usize,
                time,
                mode,
                stamp,
                out.as_mut_ptr(),
            )
        };
        ensure!(status != 0, "Cannot draw this slide");
        Ok((status != 2).then_some((out, status == 1)))
    }
    pub fn movie(request: &Request, path: &Path) -> Result<()> {
        shaders();
        let file = CString::new(path.as_os_str().as_bytes())?;
        // SAFETY: Swift copies the request and path before returning.
        let saved =
            unsafe { studio_movie(request.json.as_ptr(), request.json.len(), file.as_ptr()) };
        ensure!(saved, "Cannot encode this slide");
        Ok(())
    }
    pub fn full(request: &Request) -> Result<RgbaImage> {
        let drawn = render(request, 0., (request.w, request.h), EXPORT, &mut 0)?;
        Ok(drawn.context("No pixels")?.0)
    }
    /// Full-size still frame as this app exports it, in premultiplied RGBA8.
    pub fn full_still(request: &Request) -> Result<RgbaImage> {
        full(request)
    }
    /// Full-size still frame from the original Mac app's exporter, in premultiplied RGBA8.
    pub fn original_still(request: &Request) -> Result<RgbaImage> {
        shaders();
        let mut out = RgbaImage::new(request.w, request.h);
        // SAFETY: Swift fills exactly w * h * 4 bytes before returning.
        let ok = unsafe {
            studio_original_still(
                request.json.as_ptr(),
                request.json.len(),
                request.w as usize,
                request.h as usize,
                out.as_mut_ptr(),
            )
        };
        ensure!(ok, "Cannot render original still");
        Ok(out)
    }
    pub fn draw(
        request: &Request,
        time: f64,
        scale: f32,
        stamp: &mut isize,
    ) -> Result<Option<RgbaImage>> {
        let drawn = render(request, time, scaled(request, scale), PREVIEW, stamp)?;
        Ok(drawn.map(|d| d.0))
    }
    pub fn draft(
        request: &Request,
        time: f64,
        scale: f32,
        stamp: &mut isize,
    ) -> Result<Option<(RgbaImage, bool)>> {
        render(request, time, scaled(request, scale), DRAFT, stamp)
    }
    fn scaled(request: &Request, scale: f32) -> (u32, u32) {
        let side = |v: u32| ((v as f32 * scale).round() as u32).max(1);
        (side(request.w), side(request.h))
    }
    pub fn prepare(request: &Request, time: f64, scale: f32) {
        let (w, h) = scaled(request, scale);
        let (json, len) = (request.json.as_ptr(), request.json.len());
        // SAFETY: Swift copies the request before returning.
        unsafe { studio_prepare(json, len, w as usize, h as usize, time) }
    }
    /// Reads a photo ahead of time, so its slide has something to show at once. Blocks.
    pub fn warm(path: &Path, video: bool) {
        if let Ok(path) = CString::new(path.as_os_str().as_bytes()) {
            // SAFETY: The path is null-terminated.
            unsafe { studio_warm(path.as_ptr(), video) }
        }
    }
    extern "C" fn receive(target: *mut c_void, data: *const u8, len: usize) {
        // SAFETY: `target` is the caller's vector, and Swift's data lives for this call.
        unsafe {
            (*target.cast::<Vec<u8>>()).extend_from_slice(std::slice::from_raw_parts(data, len))
        }
    }
    /// Matches the joins `ids` in a slide request, by layer ID. Blocks for a while.
    pub fn match_seams(
        request: &str,
        ids: &[String],
    ) -> Option<std::collections::HashMap<String, serde_json::Value>> {
        let (ids, mut out) = (serde_json::to_vec(ids).ok()?, Vec::<u8>::new());
        let target = (&raw mut out).cast();
        // SAFETY: Swift copies both inputs, and calls `receive` at most once before returning.
        unsafe {
            studio_match_seams(
                request.as_ptr(),
                request.len(),
                ids.as_ptr(),
                ids.len(),
                target,
                receive,
            )
        }
        .then_some(())?;
        serde_json::from_slice(&out).ok()
    }
    /// What finds a file again after it's moved or renamed.
    pub fn bookmark(path: &Path) -> Option<String> {
        let (path, mut out) = (
            CString::new(path.as_os_str().as_bytes()).ok()?,
            Vec::<u8>::new(),
        );
        let target = (&raw mut out).cast();
        // SAFETY: The path is null-terminated, and Swift calls `receive` at most once.
        unsafe { studio_bookmark(path.as_ptr(), target, receive) }.then_some(())?;
        String::from_utf8(out).ok()
    }
    /// Where the file a bookmark was made from is now, if it can be read.
    pub fn bookmarked(bookmark: &str) -> Option<PathBuf> {
        let (bookmark, mut out) = (CString::new(bookmark).ok()?, Vec::<u8>::new());
        let target = (&raw mut out).cast();
        // SAFETY: The text is null-terminated, and Swift calls `receive` at most once.
        unsafe { studio_bookmark_path(bookmark.as_ptr(), target, receive) }.then_some(())?;
        Some(std::ffi::OsStr::from_bytes(&out).into())
    }
    /// Whether this app may read the Photos library, without asking.
    pub fn photos_access() -> bool {
        // SAFETY: Takes nothing and returns a value.
        unsafe { studio_photos_access() }
    }
    /// Whether each Photos item still exists, or `None` when that can't be told without asking.
    pub fn photos_check(ids: &[String]) -> Vec<Option<bool>> {
        let (json, mut out) = (serde_json::json!(ids).to_string(), Vec::<u8>::new());
        let target = (&raw mut out).cast();
        // SAFETY: Swift copies the JSON, and calls `receive` at most once before returning.
        unsafe { studio_photos_check(json.as_ptr(), json.len(), target, receive) };
        let found: Vec<Option<bool>> = serde_json::from_slice(&out).unwrap_or_default();
        if found.len() == ids.len() {
            found
        } else {
            vec![None; ids.len()]
        }
    }
    /// Writes a Photos item into `folder`, asking for access if needed. Blocks until it's here,
    /// which takes a while when it has to come from iCloud.
    pub fn photos_fetch(id: &str, folder: &Path, name: &str) -> Result<PathBuf, Trouble> {
        let text = |s: &[u8]| CString::new(s).map_err(|_| Trouble::Failed);
        let id = text(id.as_bytes())?;
        let folder = text(folder.as_os_str().as_bytes())?;
        let (name, mut out) = (text(name.as_bytes())?, Vec::<u8>::new());
        let target = (&raw mut out).cast();
        // SAFETY: The strings are null-terminated and live until this returns, and Swift calls
        // `receive` at most once before then.
        match unsafe {
            studio_photos_fetch(id.as_ptr(), folder.as_ptr(), name.as_ptr(), target, receive)
        } {
            0 => Ok(PathBuf::from(std::ffi::OsStr::from_bytes(&out))),
            1 => Err(Trouble::NoAccess),
            2 => Err(Trouble::Gone),
            _ => Err(Trouble::Failed),
        }
    }
    /// Where the lines and letters of a text layer sit, from its project JSON.
    pub fn text_layout(layer: &serde_json::Value) -> Option<Layout> {
        let (json, mut out) = (layer.to_string(), Vec::<u8>::new());
        let target = (&raw mut out).cast();
        // SAFETY: Swift copies the JSON, and calls `receive` at most once before returning.
        unsafe { studio_text_layout(json.as_ptr(), json.len(), target, receive) }.then_some(())?;
        let map = serde_json::from_slice(&out).ok()?;
        Layout::parse(&map, layer["text"].as_str()?)
    }
    pub fn surface(
        request: &Request,
        time: f64,
        scale: f32,
        stamp: &mut isize,
    ) -> Result<Option<(CFRetained<CVPixelBuffer>, bool)>> {
        shaders();
        // Its color planes are half size, so both sides must be even.
        let [w, h] =
            [request.w, request.h].map(|v| ((v as f32 * scale / 2.).round() as usize * 2).max(2));
        let mut out = std::ptr::null_mut();
        // SAFETY: Swift reads the request before returning, and on success stores a buffer that
        // it retained for us.
        unsafe {
            let (json, len) = (request.json.as_ptr(), request.json.len());
            let status = studio_surface(json, len, w, h, time, stamp, &mut out);
            ensure!(status != 0, "Cannot draw this slide");
            let buffer = std::ptr::NonNull::new(out).map(|p| CFRetained::from_raw(p));
            Ok(buffer.map(|b| (b, status == 1)))
        }
    }
    pub fn video_frame(
        path: &Path,
        trim: Option<VideoTrim>,
        edge: u32,
        time: f64,
        stamp: &mut isize,
    ) -> Result<Option<Picture>> {
        shaders();
        let file = CString::new(path.as_os_str().as_bytes())?;
        let (trim_start, trim_end) = trim.map_or((f64::NAN, f64::NAN), |t| (t.start, t.end));
        let mut out = std::ptr::null_mut();
        // SAFETY: Swift reads the null-terminated path before returning and retains `out` on status 1.
        unsafe {
            let status = studio_video_frame(
                file.as_ptr(),
                edge as usize,
                time,
                trim_start,
                trim_end,
                stamp,
                &mut out,
            );
            ensure!(status != 0, "Cannot decode video {}", path.display());
            if status != 1 {
                return Ok(None);
            }
            let buffer = std::ptr::NonNull::new(out).map(|p| CFRetained::from_raw(p));
            Ok(buffer.map(Picture::Surface))
        }
    }
    /// A slide's pixels as they are while it changes.
    pub fn surface_pixels(request: &Request, scale: f32) -> Result<RgbaImage> {
        // Opening a project elsewhere empties the cache, as tests running side by side do.
        for _ in 0..20 {
            prepare(request, 0., scale);
            let (buffer, sharp) = surface(request, 0., scale, &mut 0)?.context("No pixels")?;
            if sharp {
                return Ok(pixels(&buffer));
            }
        }
        anyhow::bail!("Preparing it wasn't enough")
    }
    /// A buffer's pixels in BGRA, converted the way GPUI's shader does it.
    pub fn pixels(buffer: &CVPixelBuffer) -> RgbaImage {
        use objc2_core_video::*;
        let (w, h) = (
            CVPixelBufferGetWidth(buffer),
            CVPixelBufferGetHeight(buffer),
        );
        // SAFETY: The planes stay put while locked, and every read is inside them.
        unsafe {
            CVPixelBufferLockBaseAddress(buffer, CVPixelBufferLockFlags::ReadOnly);
            let plane = |n| {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer, n) as *const u8;
                (base, CVPixelBufferGetBytesPerRowOfPlane(buffer, n))
            };
            let ((luma, luma_row), (chroma, chroma_row)) = (plane(0), plane(1));
            let image = RgbaImage::from_fn(w as u32, h as u32, |x, y| {
                let (x, y) = (x as usize, y as usize);
                let l = f32::from(*luma.add(y * luma_row + x));
                let c = chroma.add(y / 2 * chroma_row + x / 2 * 2);
                let (cb, cr) = (f32::from(*c) - 128., f32::from(*c.add(1)) - 128.);
                let rgb = [
                    l + 1.772 * cb,
                    l - 0.3441 * cb - 0.7141 * cr,
                    l + 1.402 * cr,
                ];
                let [b, g, r] = rgb.map(|v| v.round().clamp(0., 255.) as u8);
                image::Rgba([b, g, r, 255])
            });
            CVPixelBufferUnlockBaseAddress(buffer, CVPixelBufferLockFlags::ReadOnly);
            image
        }
    }
    #[derive(Default)]
    struct Still {
        pixels: RgbaImage,
        opaque: bool,
    }
    extern "C" fn allocate(target: *mut c_void, w: usize, h: usize, opaque: bool) -> *mut u8 {
        // SAFETY: `still` passes its own value, which outlives the call.
        let still = unsafe { &mut *target.cast::<Still>() };
        still.pixels = RgbaImage::new(w as u32, h as u32);
        still.opaque = opaque;
        still.pixels.as_mut_ptr()
    }
    pub fn still(path: &Path, edge: u32) -> Result<RgbaImage> {
        let file = CString::new(path.as_os_str().as_bytes())?;
        let mut still = Still::default();
        // SAFETY: Swift fills only what `allocate` returns, before returning itself.
        let ok = unsafe {
            studio_still(
                file.as_ptr(),
                edge as usize,
                (&raw mut still).cast(),
                allocate,
            )
        };
        ensure!(ok, "Cannot open {}", path.display());
        Ok(if still.opaque {
            still.pixels
        } else {
            unpremultiply_bleed(still.pixels)
        })
    }
    #[derive(Default)]
    struct SpriteOut {
        pixels: RgbaImage,
        rect: [f32; 4],
    }
    extern "C" fn allocate_sprite(
        target: *mut c_void,
        w: usize,
        h: usize,
        x: f64,
        y: f64,
        lw: f64,
        lh: f64,
    ) -> *mut u8 {
        // SAFETY: `sprite` passes its own value, which outlives the call.
        let out = unsafe { &mut *target.cast::<SpriteOut>() };
        out.pixels = RgbaImage::new(w as u32, h as u32);
        out.rect = [x as f32, y as f32, lw as f32, lh as f32];
        out.pixels.as_mut_ptr()
    }
    pub fn sprite(request: &SpriteRequest, scale: f32) -> Result<(RgbaImage, [f32; 4], bool)> {
        shaders();
        let mut out = SpriteOut::default();
        // SAFETY: Swift fills only what `allocate_sprite` returns, before returning itself.
        let status = unsafe {
            studio_layer(
                request.json.as_ptr(),
                request.json.len(),
                f64::from(scale),
                (&raw mut out).cast(),
                allocate_sprite,
            )
        };
        ensure!(status != 0, "Cannot draw layer sprite");
        Ok((out.pixels, out.rect, status == 1))
    }
    pub fn prepare_sprite(request: &SpriteRequest, scale: f32) {
        shaders();
        // SAFETY: Swift copies the request before returning.
        unsafe { studio_prepare_layer(request.json.as_ptr(), request.json.len(), f64::from(scale)) }
    }
    pub fn trim_cache() {
        // SAFETY: Thread-safe Core Image and Core Video cache flush.
        unsafe { studio_trim_cache() }
    }
    /// The size a photo or video shows at, and how many seconds it plays for.
    pub fn size(path: &Path, video: bool) -> Option<([f32; 2], f64)> {
        let file = CString::new(path.as_os_str().as_bytes()).ok()?;
        let mut size = [0.; 3];
        // SAFETY: Swift writes three numbers when it succeeds.
        unsafe { studio_size(file.as_ptr(), video, size.as_mut_ptr()) }
            .then_some(([size[0] as f32, size[1] as f32], size[2]))
    }
}

#[cfg(not(target_os = "macos"))]
mod platform {
    use super::*;
    use crate::text::{Layout, Line};
    use image::{ImageDecoder, ImageReader};
    use serde_json::Value;
    use tiny_skia::{
        Color, FilterQuality, IntSize, Paint, Pattern, Pixmap, Rect, SpreadMode, Transform,
    };

    pub fn open(_: &Path) -> Result<()> {
        Ok(())
    }
    pub fn keep_version(_: &Path) -> bool {
        false
    }
    pub fn restore_version(_: &Path, _: f64) -> Result<()> {
        anyhow::bail!("Versions need the Mac app")
    }
    pub fn move_item(_: &Path, _: &Path) -> Result<()> {
        anyhow::bail!("Projects can’t be moved to another disk here.")
    }
    pub fn match_seams(_: &str, _: &[String]) -> Option<std::collections::HashMap<String, Value>> {
        None
    }
    pub fn bookmark(_: &Path) -> Option<String> {
        None
    }
    pub fn bookmarked(_: &str) -> Option<PathBuf> {
        None
    }
    pub fn photos_access() -> bool {
        false
    }
    pub fn photos_check(ids: &[String]) -> Vec<Option<bool>> {
        vec![None; ids.len()]
    }
    pub fn photos_fetch(_: &str, _: &Path, _: &str) -> Result<PathBuf, Trouble> {
        Err(Trouble::NoAccess)
    }
    pub fn register_session(_: &Path, _: Option<&Path>) -> Result<()> {
        Ok(())
    }
    pub fn write_thumbnail(_: &Request, _: &Path) -> bool {
        false
    }
    fn decode(path: &Path, edge: u32) -> Result<RgbaImage> {
        let mut decoder = ImageReader::open(path)?
            .with_guessed_format()?
            .into_decoder()?;
        let orientation = decoder.orientation()?;
        let mut image = image::DynamicImage::from_decoder(decoder)?;
        image.apply_orientation(orientation);
        if image.width().max(image.height()) > edge {
            image = image.thumbnail(edge, edge);
        }
        let mut pixels = image.into_rgba8();
        for p in pixels.pixels_mut().filter(|p| p[3] != 255) {
            for c in 0..3 {
                p[c] = ((u16::from(p[c]) * u16::from(p[3]) + 127) / 255) as u8;
            }
        }
        Ok(pixels)
    }
    fn bgra(mut image: RgbaImage) -> RgbaImage {
        for p in image.pixels_mut() {
            p.0.swap(0, 2);
        }
        image
    }
    pub fn still(path: &Path, edge: u32) -> Result<RgbaImage> {
        ensure!(edge > 0, "Nothing is ready early here");
        decode(path, edge).map(bgra).map(unpremultiply_bleed)
    }
    pub fn video_frame(
        _: &Path,
        _: Option<VideoTrim>,
        _: u32,
        _: f64,
        _: &mut isize,
    ) -> Result<Option<Picture>> {
        Ok(None)
    }
    pub fn sprite(_: &SpriteRequest, _: f32) -> Result<(RgbaImage, [f32; 4], bool)> {
        anyhow::bail!("Sprites require macOS")
    }
    pub fn prepare_sprite(_: &SpriteRequest, _: f32) {}
    pub fn trim_cache() {}
    pub fn size(path: &Path, _: bool) -> Option<([f32; 2], f64)> {
        let image = decode(path, 16384).ok()?;
        Some(([image.width() as f32, image.height() as f32], 0.))
    }
    pub fn draw(request: &Request, _: f64, scale: f32, _: &mut isize) -> Result<Option<RgbaImage>> {
        paint(request, scale, 2048).map(bgra).map(Some)
    }
    pub fn draft(
        request: &Request,
        time: f64,
        scale: f32,
        stamp: &mut isize,
    ) -> Result<Option<(RgbaImage, bool)>> {
        Ok(draw(request, time, scale, stamp)?.map(|image| (image, true)))
    }
    pub fn prepare(_: &Request, _: f64, _: f32) {}
    pub fn warm(_: &Path, _: bool) {}
    /// Letters of one width, which is close enough for tests.
    pub fn text_layout(layer: &Value) -> Option<Layout> {
        let text = layer["text"].as_str()?;
        let number = |key: &str, or| layer[key].as_f64().unwrap_or(or) as f32;
        let (size, width) = (number("fontSize", 96.), number("width", 100.));
        let (step, each) = (size * number("lineHeight", 1.15), size * 0.5);
        let room = (width / each) as usize;
        let mut layout = Layout {
            step,
            size,
            ..Default::default()
        };
        let mut start = 0;
        for paragraph in text.split('\n') {
            let letters: Vec<_> = paragraph.char_indices().map(|(i, _)| start + i).collect();
            layout.natural = layout.natural.max(letters.len() as f32 * each);
            let mut rest = &letters[..];
            loop {
                let mut count = rest.len();
                if count > room.max(1) {
                    let mut space = rest[..=room.max(1)].iter();
                    let space = space.rposition(|i| text[*i..].starts_with(' '));
                    count = space.map_or(room.max(1), |i| i + 1);
                }
                let (line, next) = rest.split_at(count);
                let end = next.first().copied().unwrap_or(start + paragraph.len());
                let x = match layer["align"].as_str() {
                    Some("center") => (width - count as f32 * each) / 2.,
                    Some("right") => width - count as f32 * each,
                    _ => 0.,
                };
                let carets = line.iter().copied().chain([end]).enumerate();
                layout.lines.push(Line {
                    top: layout.lines.len() as f32 * step,
                    carets: carets.map(|(i, at)| (at, x + i as f32 * each)).collect(),
                });
                rest = next;
                if rest.is_empty() {
                    break;
                }
            }
            start += paragraph.len() + 1;
        }
        layout.height = layout.lines.len() as f32 * step;
        Some(layout)
    }
    pub fn full(request: &Request) -> Result<RgbaImage> {
        paint(request, 1., u32::MAX)
    }
    fn paint(request: &Request, scale: f32, edge: u32) -> Result<RgbaImage> {
        let p: Value = serde_json::from_str(&request.json)?;
        let size = [request.w, request.h].map(|v| ((v as f32 * scale).round() as u32).max(1));
        let mut out = Pixmap::new(size[0], size[1]).context("Cannot allocate slide")?;
        let color = p["color"].as_str().unwrap_or("#ffffff");
        let color = u32::from_str_radix(&color[1..], 16)?;
        out.fill(Color::from_rgba8(
            (color >> 16) as u8,
            (color >> 8) as u8,
            color as u8,
            255,
        ));
        for l in p["layers"].as_array().into_iter().flatten() {
            let path = l["path"].as_str().unwrap_or_default();
            if path.is_empty() || crate::scene::is_video(Path::new(path)) {
                continue;
            }
            let geo: Vec<f32> = l["geo"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|v| v.as_f64().map(|v| v as f32))
                .collect();
            ensure!(geo.len() == 9, "Invalid layer");
            let source = decode(Path::new(path), edge)?;
            let (sw, sh) = source.dimensions();
            let size = IntSize::from_wh(sw, sh).context("Invalid image")?;
            let source = Pixmap::from_vec(source.into_raw(), size).context("Invalid image")?;
            let (w, h) = (geo[2], geo[3]);
            let k = (w / sw as f32).max(h / sh as f32) * geo[6];
            let shift =
                |box_: f32, size: u32, offset: f32| (box_ - size as f32 * k) * (0.5 + offset);
            let paint = Paint {
                shader: Pattern::new(
                    source.as_ref(),
                    SpreadMode::Pad,
                    FilterQuality::Bilinear,
                    geo[5],
                    Transform::from_row(k, 0., 0., k, shift(w, sw, geo[7]), shift(h, sh, geo[8])),
                ),
                ..Default::default()
            };
            let x = (l["slide"].as_f64().unwrap_or_default()
                - p["slide"].as_f64().unwrap_or_default()) as f32;
            let place = Transform::from_rotate_at(geo[4], w / 2., h / 2.)
                .post_translate(geo[0] + x * request.w as f32, geo[1])
                .post_scale(scale, scale);
            let rect = Rect::from_xywh(0., 0., w, h).context("Invalid layer")?;
            out.fill_rect(rect, &paint, place, None);
        }
        RgbaImage::from_raw(size[0], size[1], out.take()).context("Invalid pixels")
    }
}
