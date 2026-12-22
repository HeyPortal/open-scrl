//! Connects the editor to the native Mac panels: state goes out when it changes and commands
//! come back as JSON. Neither side polls.
use crate::{
    Studio, blends,
    drag::Drag,
    links, looks,
    scene::{Deck, Layer},
    text::Typing,
};
use gpui::{Context, Window};
use raw_window_handle::{HasWindowHandle, RawWindowHandle};
use serde_json::{Value, json};
use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::{CStr, c_char, c_void},
    os::unix::ffi::OsStrExt,
    path::Path,
    sync::atomic::{AtomicU64, Ordering},
    time::{Duration, Instant},
};

unsafe extern "C" {
    fn studio_prepare_window(id: u64, view: *mut c_void);
    fn studio_detach(id: u64);
    fn studio_unfinished(id: u64, unfinished: bool);
    fn studio_thumbnails(id: u64, enabled: bool);
    fn studio_attach(id: u64, view: *mut c_void, callback: extern "C" fn(u64, *const c_char));
    fn studio_update(id: u64, json: *const u8, len: usize);
    fn studio_slides(id: u64, json: *const u8, len: usize);
    fn studio_media(id: u64, json: *const u8, len: usize);
    fn studio_focus_canvas(id: u64);
    fn studio_typing(id: u64, on: bool);
    fn studio_snapshot(id: u64, path: *const c_char) -> bool;
    fn studio_export_carousel(id: u64, json: *const u8, len: usize, active: usize);
    fn studio_export_slide(id: u64, json: *const u8, len: usize, active: usize);
    fn studio_share_carousel(id: u64, json: *const u8, len: usize);
    fn studio_show(id: u64, what: *const c_char);
    fn studio_phone_preview(id: u64, full_screen: bool);
    fn studio_versions(id: u64, path: *const c_char);
    fn studio_ask_where(id: u64, rename: bool, path: *const c_char);
    fn studio_canvas_menu(id: u64, json: *const u8, len: usize, x: f64, y: f64);
}
thread_local! {
    /// Where each window's commands go, by the window's number.
    static COMMANDS: RefCell<HashMap<u64, async_channel::Sender<Value>>> = RefCell::default();
}
extern "C" fn receive(window: u64, message: *const c_char) {
    // SAFETY: Swift passes a null-terminated string that lives for this call.
    let text = unsafe { CStr::from_ptr(message) }.to_bytes();
    if let Ok(value) = serde_json::from_slice(text) {
        COMMANDS.with_borrow(|tx| tx.get(&window).map(|tx| tx.try_send(value)));
    }
}

pub struct Panels {
    /// The window's number, which Swift knows its panels by.
    id: u64,
    /// Pending NSView pointer until the first slide has painted and `studio_attach` is scheduled.
    pending_view: Option<usize>,
    /// Whether `studio_attach` has completed.
    attached: bool,
    /// Whether panel thumbnail queues have been released after the first slide is sharp.
    thumbnails_enabled: bool,
    /// The document the slides and media last sent came from.
    revision: Option<u64>,
    slides: String,
    media: String,
    last: String,
    /// A canvas drag, resize or rotate was active; send one full update once it ends.
    dragging: bool,
    sent: Option<Instant>,
    waiting: bool,
    /// The slide the panels show.
    active: usize,
    /// When the canvas first went ahead of the panels, and the slide it has drawn since.
    ahead: Option<(Instant, Option<usize>)>,
}

impl Default for Panels {
    fn default() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        Self {
            id: NEXT.fetch_add(1, Ordering::Relaxed),
            pending_view: None,
            attached: false,
            thumbnails_enabled: false,
            revision: None,
            slides: String::new(),
            media: String::new(),
            last: String::new(),
            dragging: false,
            sent: None,
            waiting: false,
            active: 0,
            ahead: None,
        }
    }
}

impl Drop for Panels {
    fn drop(&mut self) {
        let _ = COMMANDS.try_with(|tx| tx.borrow_mut().remove(&self.id));
        // SAFETY: Windows close on the main thread, and Swift lets go of its side later.
        unsafe { studio_detach(self.id) };
    }
}

impl Panels {
    /// Sends the slides and media again, for news that isn't in the document.
    pub fn refresh_deck(&mut self) {
        self.revision = None;
    }
}

pub fn attach(s: &mut Studio, window: &Window, cx: &mut Context<Studio>) {
    let Ok(handle) = HasWindowHandle::window_handle(window) else {
        return;
    };
    let RawWindowHandle::AppKit(handle) = handle.as_raw() else {
        return;
    };
    let view = handle.ns_view.as_ptr();
    // SAFETY: Runs on the main thread for a live AppKit window view.
    unsafe { studio_prepare_window(s.panels.id, view) };
    s.panels.pending_view = Some(view as usize);
    // Fallback timer so a blank window (no project opened) still attaches panels promptly.
    cx.spawn_in(window, async move |studio, cx| {
        cx.background_executor()
            .timer(Duration::from_millis(200))
            .await;
        studio
            .update_in(cx, |s, window, cx| finish_attach(s, window, cx))
            .ok();
    })
    .detach();
}

fn finish_attach(s: &mut Studio, window: &Window, cx: &mut Context<Studio>) {
    let Some(view) = s.panels.pending_view.take() else {
        return;
    };
    let (tx, rx) = async_channel::unbounded();
    COMMANDS.with_borrow_mut(|all| all.insert(s.panels.id, tx));
    let entity = cx.entity();
    window.on_next_frame(move |window, cx| {
        entity.update(cx, |s, cx| {
            let active_ready = s.deck.slides.is_empty() || s.frames.shows(&s.deck, s.active).1;
            // Keep panel thumbnail decoding paused until Slide 1 is sharp, while populating
            // `StudioModel` before `studio_attach` so SwiftUI builds all panels once instead
            // of laying out empty placeholders and rebuilding on a later frame.
            // SAFETY: Main thread; pointers stay valid for the duration of each call.
            unsafe { studio_thumbnails(s.panels.id, active_ready) };
            s.panels.thumbnails_enabled = active_ready;
            push_deck(s);
            push_state(s, true);
            s.panels.sent = Some(Instant::now());
            s.panels.attached = true;
            s.dirty = false;
            // SAFETY: GPUI's view outlives its window's tasks, and this runs on the main thread.
            unsafe { studio_attach(s.panels.id, view as *mut c_void, receive) };
            // Commands run after Swift returns, so the two sides never re-enter each other.
            cx.spawn_in(window, async move |studio, cx| {
                while let Ok(command) = rx.recv().await {
                    let done =
                        studio.update_in(cx, |s, window, cx| s.command(&command, window, cx));
                    if done.is_err() {
                        break;
                    }
                }
            })
            .detach();
        });
    });
}

/// Another project opened, so its first slide gets to load before the panels fill in.
pub fn reopened(s: &mut Studio) {
    s.panels.revision = None;
    if s.panels.attached && s.panels.thumbnails_enabled {
        s.panels.thumbnails_enabled = false;
        // SAFETY: Called on the main thread.
        unsafe { studio_thumbnails(s.panels.id, false) };
    }
}

fn slides(deck: &Deck) -> Value {
    (0..deck.slides.len())
        .map(|i| {
            let request = deck.request(i);
            let grid = deck.slides[i]
                .saved_record
                .as_deref()
                .and_then(|r| r.get("grid"))
                .cloned();
            json!({
                "id": deck.slides[i].id, "animated": request.animated, "request": request.json,
                "layers": deck.layers.iter().filter(|l| l.slide == i).count(),
                "backgroundValue": *deck.slides[i].background,
                "grid": grid,
            })
        })
        .collect()
}

/// Sends text to Swift, which copies it before returning, unless it was the last thing sent.
fn send(
    text: String,
    last: &mut String,
    window: u64,
    to: unsafe extern "C" fn(u64, *const u8, usize),
) {
    if text != *last {
        // SAFETY: The pointer and length describe `text`, and this runs on the main thread.
        unsafe { to(window, text.as_ptr(), text.len()) };
        *last = text;
    }
}

/// Sends the panels whatever changed, at most 30 times a second. Like the Mac app's
/// `beginCanvasGesture`, the inspector stays still while a drag, resize or rotate is in flight
/// and receives one full update once the gesture ends.
pub fn sync(s: &mut Studio, window: &Window, cx: &mut Context<Studio>) {
    let (active_shown, active_ready) = if s.deck.slides.is_empty() {
        (true, true)
    } else {
        s.frames.shows(&s.deck, s.active)
    };
    if s.panels.pending_view.is_some() && active_shown && !s.busy {
        finish_attach(s, window, cx);
    }
    if !s.panels.attached {
        return;
    }
    if !s.panels.thumbnails_enabled && active_ready {
        s.panels.thumbnails_enabled = true;
        // SAFETY: Called on the main thread.
        unsafe { studio_thumbnails(s.panels.id, true) };
    }
    // Photos on the first slide come before the other panels' thumbnails. Later edits don't wait.
    let active_ready = active_ready || s.panels.revision.is_some();
    let pending_deck = active_ready && s.panels.revision != Some(s.revision) && s.drag.is_none();
    if !std::mem::take(&mut s.dirty) && !pending_deck {
        return;
    }
    let live_drag = s.drag.as_ref().is_some_and(Drag::edits);
    if live_drag {
        s.panels.dragging = true;
        return;
    }
    if s.panels.active != s.active && s.panels.revision.is_some() {
        // Laying out the panels for another slide takes longer than drawing it, so the slide goes
        // first and they follow a frame later. They don't wait long for a slide that loads slowly.
        let (since, drawn) = s.panels.ahead.get_or_insert((Instant::now(), None));
        let left = Duration::from_millis(150).checked_sub(since.elapsed());
        if let Some(left) = left.filter(|_| *drawn != Some(s.active)) {
            s.dirty = true;
            if active_shown {
                *drawn = Some(s.active);
                let view = cx.entity();
                window.on_next_frame(move |window, cx| {
                    view.update(cx, |s, cx| sync(s, window, cx));
                });
            } else {
                sync_later(s, left, window, cx);
            }
            return;
        }
    }
    let ended_drag = std::mem::take(&mut s.panels.dragging);
    let dragging = s.drag.is_some();
    let interval = Duration::from_millis(33);
    let rushing = s.typing.as_ref().and_then(Typing::rushing);
    if !ended_drag
        && let Some(left) = rushing.or_else(|| interval.checked_sub(s.panels.sent?.elapsed()))
    {
        s.dirty = true;
        sync_later(s, left, window, cx);
        return;
    }
    s.panels.sent = Some(Instant::now());
    let edited = active_ready && s.panels.revision != Some(s.revision) && !dragging;
    if edited {
        push_deck(s);
    }
    (s.panels.active, s.panels.ahead) = (s.active, None);
    push_state(s, edited || ended_drag || s.panels.last.is_empty());
}

fn sync_later(s: &mut Studio, left: Duration, window: &Window, cx: &mut Context<Studio>) {
    if std::mem::replace(&mut s.panels.waiting, true) {
        return;
    }
    cx.spawn_in(window, async move |view, cx| {
        cx.background_executor().timer(left).await;
        view.update_in(cx, |s, window, cx| {
            s.panels.waiting = false;
            sync(s, window, cx);
        })
        .ok();
    })
    .detach();
}

fn push_deck(s: &mut Studio) {
    s.panels.revision = Some(s.revision);
    let p = &mut s.panels;
    send(
        slides(&s.deck).to_string(),
        &mut p.slides,
        p.id,
        studio_slides,
    );
    send(
        links::describe(&s.links, &s.deck).to_string(),
        &mut p.media,
        p.id,
        studio_media,
    );
}

fn push_state(s: &mut Studio, include_layers: bool) {
    let w = s.deck.w as f32;
    let layer = |l: &Layer| {
        let blend = l.seam.as_ref().map(|_| {
            json!({
                "overlap": blends::overlap(&s.deck, &l.id),
                "canOverlap": blends::can_overlap(&s.deck, &l.id),
            })
        });
        json!({
            "id": l.id, "name": l.name, "kind": l.kind.label(), "path": l.path, "slide": l.slide,
            "x": l.x - l.slide as f32 * w, "y": l.y, "width": l.w, "height": l.h,
            "rotation": l.angle, "opacity": l.opacity, "crop": l.crop,
            "cropX": l.offset[0], "cropY": l.offset[1],
            "visible": l.visible, "locked": l.locked, "blend": blend,
            "style": l.flat_json(w),
        })
    };
    // Layers stay out while only the view changes, because reading them all takes the panels time.
    let layers: Option<Vec<_>> = include_layers.then(|| s.deck.layers.iter().map(layer).collect());
    let blends_with = match &s.selected {
        Some(id) if s.selection.len() == 1 => blends::candidates(&s.deck, id),
        _ => vec![],
    };
    let text = json!({
        "name": s.deck.name, "format": s.deck.format, "width": s.deck.w, "height": s.deck.h,
        "active": s.active, "selected": s.selected, "selection": s.selection,
        "cropping": s.cropping, "trimming": s.trimming, "playing": s.frames.playing(),
        "hasVideo": s.has_video(), "canUndo": !s.past.is_empty(), "canRedo": !s.future.is_empty(),
        "busy": s.busy, "edited": s.is_edited(), "message": s.message, "textBox": s.text_box(),
        "matching": s.matching, "blendsWith": blends_with,
        "continued": looks::continued_gradient(&s.deck),
    });
    let mut text = json!({"state": text, "zoom": s.zoom});
    if let Some(layers) = layers {
        text["layers"] = layers.into();
    }
    let text = text.to_string();
    send(text, &mut s.panels.last, s.panels.id, studio_update);
}

impl Panels {
    /// Gives the canvas the keyboard, and so ends any text editing in a panel.
    pub fn focus_canvas(&self) {
        // SAFETY: Called on the main thread.
        unsafe { studio_focus_canvas(self.id) }
    }

    /// Whether the app has to ask this window before quitting.
    pub fn unfinished(&self, unfinished: bool) {
        // SAFETY: Called on the main thread.
        unsafe { studio_unfinished(self.id, unfinished) }
    }

    /// Whether keys are for the text on the canvas, and not for menus.
    pub fn typing(&self, on: bool) {
        // SAFETY: Called on the main thread.
        unsafe { studio_typing(self.id, on) }
    }

    pub fn snapshot(&self, path: &str) -> bool {
        let Ok(path) = std::ffi::CString::new(path) else {
            return false;
        };
        // SAFETY: The path is null-terminated and this runs on the main thread.
        unsafe { studio_snapshot(self.id, path.as_ptr()) }
    }

    pub fn export_carousel(&self, snapshot_json: &str, active: usize) {
        // SAFETY: Pointer and length describe `snapshot_json`, and this runs on the main thread.
        unsafe {
            studio_export_carousel(self.id, snapshot_json.as_ptr(), snapshot_json.len(), active)
        }
    }

    pub fn export_slide(&self, snapshot_json: &str, active: usize) {
        // SAFETY: Pointer and length describe `snapshot_json`, and this runs on the main thread.
        unsafe { studio_export_slide(self.id, snapshot_json.as_ptr(), snapshot_json.len(), active) }
    }

    pub fn share_carousel(&self, snapshot_json: &str) {
        // SAFETY: Pointer and length describe `snapshot_json`, and this runs on the main thread.
        unsafe { studio_share_carousel(self.id, snapshot_json.as_ptr(), snapshot_json.len()) }
    }

    /// Shows a sidebar panel, the layers, the palette or the inspector, or starts renaming a layer.
    pub fn show(&self, what: &str) {
        if let Ok(what) = std::ffi::CString::new(what) {
            // SAFETY: The name is null-terminated and this runs on the main thread.
            unsafe { studio_show(self.id, what.as_ptr()) }
        }
    }

    pub fn phone_preview(&self, full_screen: bool) {
        // SAFETY: Called on the main thread.
        unsafe { studio_phone_preview(self.id, full_screen) }
    }

    /// Opens the right-click menu for the layers given, or for the active slide if there are none.
    pub fn canvas_menu(&self, layers: &[String], x: f32, y: f32) {
        let text = json!(layers).to_string();
        // SAFETY: Swift reads the JSON before returning, and this runs on the main thread.
        unsafe {
            studio_canvas_menu(
                self.id,
                text.as_ptr(),
                text.len(),
                f64::from(x),
                f64::from(y),
            )
        }
    }

    /// Asks for a project's new name, or for the folder to move it to.
    pub fn ask_where(&self, rename: bool, project: &Path) {
        if let Ok(path) = std::ffi::CString::new(project.as_os_str().as_bytes()) {
            // SAFETY: The path is null-terminated and this runs on the main thread.
            unsafe { studio_ask_where(self.id, rename, path.as_ptr()) }
        }
    }

    /// Lists the versions macOS keeps of a project.
    pub fn versions(&self, project: &Path) {
        if let Ok(path) = std::ffi::CString::new(project.as_os_str().as_bytes()) {
            // SAFETY: The path is null-terminated and this runs on the main thread.
            unsafe { studio_versions(self.id, path.as_ptr()) }
        }
    }
}
