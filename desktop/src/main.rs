mod autosave;
mod backend;
mod blends;
#[cfg(not(target_os = "macos"))]
mod chrome;
mod clipboard;
mod drag;
mod drop;
mod edit;
mod files;
mod follow;
mod frames;
mod gesture;
mod grids;
mod library;
mod links;
mod looks;
#[cfg(target_os = "macos")]
mod panels;
mod save;
mod scene;
mod text;
mod welcome;
#[cfg(test)]
mod window_tests;

use backend::Picture;
use drag::{Drag, Handle};
use frames::Frames;
use gpui::{prelude::*, *};
use scene::{Deck, Layer, Media, Part, Slide};
use serde_json::{Value, json};
use std::{
    cell::Cell,
    ops::Range,
    path::PathBuf,
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};
use text::{Motion, Sizing, Typing};

actions!(
    studio,
    [
        Quit,
        CloseWindow,
        NewProject,
        Welcome,
        OpenProject,
        Save,
        SaveCopy,
        DuplicateProject,
        RenameProject,
        MoveProject,
        Revert,
        ImportPhoto,
        ExportPng,
        ExportSlide,
        ShareCarousel,
        Settings,
        Shortcuts,
        Undo,
        Redo,
        Play,
        Blend,
        DoubleExpose,
        ZoomIn,
        ZoomOut,
        Fit,
        ActualSize,
        PhonePreview,
        FullScreenPreview,
        RotateLeft,
        RotateRight,
        AdjustCrop,
        TrimVideo,
        RenameLayer,
        EditTextBox,
        CropIn,
        CropOut,
        Previous,
        Next,
        DeletePhoto,
        DuplicateLayer,
        CopyLayer,
        CutLayer,
        PasteLayer,
        ToggleLock,
        ToggleHide,
        AddText,
        AddRect,
        AddEllipse,
        BringToFront,
        BringForward,
        SendBackward,
        SendToBack,
        GroupLayers,
        UngroupLayers,
        AddSlide,
        DuplicateSlide,
        BackgroundAll,
        DeleteSlide,
        NextLayer,
        PreviousLayer,
        Deselect,
        SelectAll,
        EditText,
        NewLine,
        StopTyping,
        SelectText,
        CutText,
        CopyText,
        PasteText,
    ]
);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct GoToSlide(usize);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct Nudge(i32, i32);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct MoveSlide(i32);
/// Shows part of the native interface, such as a sidebar panel or the command palette.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct Show(&'static str);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct AlignAction(&'static str, bool);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct DistributeAction(&'static str);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct ApplyGridAction(&'static str);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct ShapeAction(&'static str);
/// What Mac apps do with themselves and their windows, such as hiding or minimizing.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct System(&'static str);
/// Moves the caret, and with `true` keeps the other end of the selection.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct Caret(Motion, bool);
#[derive(Clone, Copy, Debug, PartialEq, Eq, Action)]
#[action(namespace = studio, no_json)]
struct Erase(Motion);

const ACCENT: u32 = 0x8d72ff;
const GUIDE: u32 = 0xff3b8a;
const HISTORY: usize = 80;
/// Bare keys work on the canvas only while no text is being typed.
const CANVAS: Option<&str> = Some("Canvas");

/// The General settings. The Settings window owns them, and the panels send them here.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Prefs {
    snapping: bool,
    /// Mark the slide seams a layer crosses while it moves.
    seams: bool,
    /// Play selected videos and GIFs on the canvas.
    play: bool,
}
impl Default for Prefs {
    fn default() -> Self {
        Self {
            snapping: true,
            seams: true,
            play: true,
        }
    }
}

struct Studio {
    prefs: Prefs,
    frames: Frames,
    #[cfg(target_os = "macos")]
    panels: panels::Panels,
    /// The panels haven't seen the latest state.
    dirty: bool,
    deck: Deck,
    /// Changes with every edit, so work that depends only on the document can be kept.
    revision: u64,
    active: usize,
    selected: Option<String>,
    /// All selected layer IDs on one slide (always includes `selected` when non-empty).
    selection: Vec<String>,
    /// Spacebar held on the canvas to pan with left-drag.
    space_down: bool,
    zoom: f32,
    pan: [f32; 2],
    viewport: Rc<Cell<Bounds<Pixels>>>,
    /// Room the panels take from the canvas: left, top, right, bottom.
    insets: [f32; 4],
    /// Keep fitting the slide as panels and the window settle, until the user zooms or pans.
    fitted: bool,
    drag: Option<Drag>,
    /// The text box open for typing.
    typing: Option<Typing>,
    /// The photo or video layer currently in crop-adjustment mode.
    cropping: Option<String>,
    /// The video layer currently open in the trimmer sheet.
    trimming: Option<String>,
    /// Photo layer currently highlighted as a drop target during a drag over the canvas.
    drop_target: Option<String>,
    past: Vec<Deck>,
    future: Vec<Deck>,
    save: save::SaveState,
    /// Field edits in quick succession share one undo step.
    last_set: Option<(String, Instant)>,
    /// Blended photos as of a revision, to notice which of them an edit moves.
    joined: (u64, Vec<Layer>),
    /// Joins being matched, and which run it is, so a newer one replaces it.
    matching: Vec<String>,
    match_job: u64,
    links: links::Links,
    focus: FocusHandle,
    message: String,
    busy: bool,
}

fn rect(x: f32, y: f32, w: f32, h: f32) -> Bounds<Pixels> {
    Bounds::new(point(px(x), px(y)), size(px(w), px(h)))
}
fn corners(l: &Layer) -> [[f32; 2]; 4] {
    let (s, c) = l.angle.to_radians().sin_cos();
    let (cx, cy) = (l.x + l.w / 2., l.y + l.h / 2.);
    [(-1., -1.), (1., -1.), (1., 1.), (-1., 1.)].map(|(i, j)| {
        let (x, y) = (i * l.w / 2., j * l.h / 2.);
        [cx + x * c - y * s, cy + x * s + y * c]
    })
}

fn paint_handles(top: Point<Pixels>, handles: &[(Handle, Point<Pixels>)], window: &mut Window) {
    for (kind, p) in handles {
        let (size, color, border, width, radius) = match kind {
            Handle::Rotate => {
                let mut path = PathBuilder::stroke(px(1.));
                path.add_polygon(&[top, *p], false);
                if let Ok(path) = path.build() {
                    window.paint_path(path, rgb(ACCENT));
                }
                (10., ACCENT, 0xffffff, 1.5, 5.)
            }
            Handle::Resize(..) => (9., 0xffffff, ACCENT, 1.25, 2.5),
        };
        let (x, y) = (f32::from(p.x) - size / 2., f32::from(p.y) - size / 2.);
        window.paint_quad(
            fill(rect(x, y, size, size), rgb(color))
                .corner_radii(px(radius))
                .border_widths(px(width))
                .border_color(rgb(border)),
        );
    }
}

fn paint_selection(
    corners: &[Point<Pixels>; 4],
    locked: bool,
    handles: &[(Handle, Point<Pixels>)],
    window: &mut Window,
) {
    let mut path = PathBuilder::stroke(px(1.5));
    if locked {
        path = path.dash_array(&[px(4.), px(3.)]);
    }
    path.add_polygon(corners, true);
    if let Ok(path) = path.build() {
        window.paint_path(path, rgb(ACCENT));
    }
    paint_handles((corners[0] + corners[1]) * 0.5, handles, window);
}

fn paint_multi_selection(
    outlines: &[[Point<Pixels>; 4]],
    box_corners: &[Point<Pixels>; 4],
    handles: &[(Handle, Point<Pixels>)],
    window: &mut Window,
) {
    for poly in outlines {
        let mut path = PathBuilder::stroke(px(1.));
        path.add_polygon(poly, true);
        if let Ok(path) = path.build() {
            window.paint_path(path, rgb(ACCENT));
        }
    }
    let mut box_path = PathBuilder::stroke(px(1.25)).dash_array(&[px(5.), px(3.)]);
    box_path.add_polygon(box_corners, true);
    if let Ok(path) = box_path.build() {
        window.paint_path(path, rgb(ACCENT));
    }
    paint_handles((box_corners[0] + box_corners[1]) * 0.5, handles, window);
}

impl Studio {
    fn say(&mut self, message: impl Into<String>) {
        self.message = message.into();
        self.dirty = true;
    }
    fn has_video(&self) -> bool {
        self.deck
            .layers
            .iter()
            .any(|l| l.visible && l.kind == scene::Kind::Video)
    }
    fn selection(&self) -> Option<usize> {
        let id = self.selected.as_ref()?;
        self.deck.layers.iter().position(|l| l.id == *id)
    }
    fn selected_indices(&self) -> Vec<usize> {
        if self.selection.is_empty() {
            return vec![];
        }
        self.deck
            .layers
            .iter()
            .enumerate()
            .filter(|(_, l)| self.selection.iter().any(|id| id == &l.id))
            .map(|(i, _)| i)
            .collect()
    }
    fn is_multi_selection(&self) -> bool {
        self.selection.len() > 1
    }
    fn select_one(&mut self, id: Option<String>) {
        if self.cropping != id {
            self.cropping = None;
        }
        self.selected = id.clone();
        self.selection = id.into_iter().collect();
    }
    fn select_layers(&mut self, ids: Vec<String>, primary: Option<&str>) {
        let mut seen = std::collections::HashSet::new();
        let valid: Vec<String> = ids
            .into_iter()
            .filter(|id| self.deck.layers.iter().any(|l| l.id == *id) && seen.insert(id.clone()))
            .collect();
        let primary_id = primary
            .filter(|p| valid.iter().any(|v| v == *p))
            .map(str::to_owned)
            .or_else(|| valid.last().cloned());
        let Some(primary_id) = primary_id else {
            return self.select_one(None);
        };
        let Some(slide) = self
            .deck
            .layers
            .iter()
            .find(|l| l.id == primary_id)
            .map(|l| l.slide)
        else {
            return self.select_one(None);
        };
        self.selection = valid
            .into_iter()
            .filter(|id| {
                self.deck
                    .layers
                    .iter()
                    .any(|l| l.id == *id && l.slide == slide)
            })
            .collect();
        self.selected = Some(primary_id);
        if self.selection.len() != 1 || self.selected != self.cropping {
            self.cropping = None;
        }
        self.activate(slide);
    }
    /// What a click on `id` selects: its whole group, or just the layer inside an entered group.
    pub(crate) fn click_unit(&self, id: &str) -> Vec<String> {
        let Some(layer) = self.deck.layers.iter().find(|l| l.id == id) else {
            return vec![];
        };
        if let Some(group) = layer.group_id()
            && edit::entered_group_id(&self.deck, &self.selection).as_deref() == Some(group)
        {
            return vec![id.to_owned()];
        }
        edit::group_member_ids(&self.deck, layer.slide, id)
    }
    /// Escape: climb from inside a group to the whole group, otherwise clear the selection.
    fn select_parent(&mut self) {
        if edit::entered_group_id(&self.deck, &self.selection).is_some()
            && let Some(first) = self.selection.first().cloned()
            && let Some(slide) = self
                .deck
                .layers
                .iter()
                .find(|l| l.id == first)
                .map(|l| l.slide)
        {
            let members = edit::group_member_ids(&self.deck, slide, &first);
            let primary = self.selected.clone();
            self.select_layers(members, primary.as_deref());
        } else {
            self.select_one(None);
        }
    }
    /// Selects the whole blend `id` is part of when it isn't in a group yet, making the photos
    /// one group first. Returns whether there was one.
    fn pick_blend(&mut self, id: &str) -> bool {
        let before = self.deck.clone();
        let Some(members) = edit::group_existing_blend(&mut self.deck, id) else {
            return false;
        };
        self.remember(before);
        self.select_layers(members, Some(id));
        true
    }
    /// Selects on canvas mouse-down, matching `EditorController.pickLayer`.
    fn pick_layer(&mut self, id: &str, additive: bool) {
        let Some(slide) = self
            .deck
            .layers
            .iter()
            .find(|l| l.id == id)
            .map(|l| l.slide)
        else {
            return;
        };
        if !additive && self.pick_blend(id) {
            return;
        }
        let unit = self.click_unit(id);
        let same_slide = self
            .selection()
            .is_some_and(|i| self.deck.layers[i].slide == slide);
        if additive && same_slide && !self.selection.is_empty() {
            if unit.iter().any(|u| self.selection.contains(u)) {
                let next: Vec<String> = self
                    .selection
                    .iter()
                    .filter(|s| !unit.contains(s))
                    .cloned()
                    .collect();
                self.select_layers(next, None);
            } else {
                let mut next = self.selection.clone();
                next.extend(unit);
                self.select_layers(next, Some(id));
            }
            return;
        }
        if !additive && self.selection.iter().any(|s| s == id) {
            let keep = self.selection.clone();
            self.select_layers(keep, Some(id));
            return;
        }
        self.select_layers(unit, Some(id));
    }
    fn select_all_layers(&mut self) {
        let ids: Vec<String> = self
            .deck
            .layers
            .iter()
            .filter(|l| l.slide == self.active && l.visible && !l.locked)
            .map(|l| l.id.clone())
            .collect();
        self.select_layers(ids, None);
    }
    /// Selects the layer `by` places along the active slide's layers list, front to back.
    fn select_next(&mut self, by: isize) {
        let ids: Vec<String> = self
            .deck
            .layers
            .iter()
            .rev()
            .filter(|l| l.slide == self.active)
            .map(|l| l.id.clone())
            .collect();
        if ids.is_empty() {
            return;
        }
        let now = ids.iter().position(|id| Some(id) == self.selected.as_ref());
        let next = match now {
            Some(i) => (i as isize + by).rem_euclid(ids.len() as isize) as usize,
            None if by > 0 => 0,
            None => ids.len() - 1,
        };
        self.select_one(Some(ids[next].clone()));
    }
    /// Seams crossed by what's being moved or resized, as x, top and bottom on the canvas.
    fn seams(&self) -> Vec<[f32; 3]> {
        let moving = self
            .drag
            .as_ref()
            .is_some_and(|d| d.moving() || d.resizing());
        if !self.prefs.seams || !moving {
            return vec![];
        }
        let moved = self.selected_indices();
        edit::union_bounds(moved.into_iter().map(|i| &self.deck.layers[i]))
            .map_or_else(Vec::new, |b| drag::crossed_seams(b, &self.deck))
    }
    fn selection_box(&self) -> Option<(usize, [f32; 4], bool)> {
        if !self.is_multi_selection() {
            return None;
        }
        let indices = self.selected_indices();
        if indices.len() <= 1 {
            return None;
        }
        let slide = self.deck.layers[indices[0]].slide;
        let bounds = edit::union_bounds(indices.iter().map(|&i| &self.deck.layers[i]))?;
        let all_locked = indices.iter().all(|&i| self.deck.layers[i].locked);
        Some((slide, bounds, all_locked))
    }
    fn validate_selection(&mut self) {
        self.selection
            .retain(|id| self.deck.layers.iter().any(|l| l.id == *id));
        if self
            .selected
            .as_ref()
            .is_none_or(|id| !self.selection.contains(id))
        {
            self.selected = self.selection.last().cloned();
        }
        if let Some(i) = self.selection() {
            self.activate(self.deck.layers[i].slide);
        }
        if self
            .cropping
            .as_ref()
            .is_some_and(|id| self.selection.len() != 1 || self.selected.as_deref() != Some(id))
        {
            self.cropping = None;
        }
        self.validate_trimming();
    }
    fn validate_trimming(&mut self) {
        if let Some(id) = self.trimming.as_deref()
            && !self
                .deck
                .layers
                .iter()
                .any(|l| l.id == id && self.deck.can_trim(l))
        {
            self.trimming = None;
        }
    }
    fn text_selected(&self) -> bool {
        self.selection.len() == 1
            && self
                .selection()
                .is_some_and(|i| self.deck.layers[i].kind == scene::Kind::Text)
    }
    fn can_trim_selected(&self) -> bool {
        self.selection.len() == 1
            && self
                .selection()
                .is_some_and(|i| self.deck.can_trim(&self.deck.layers[i]))
    }
    fn begin_trim(&mut self, id: &str) {
        let Some(i) = self.deck.layers.iter().position(|l| l.id == id) else {
            return;
        };
        if !self.deck.can_trim(&self.deck.layers[i]) {
            return;
        }
        let slide = self.deck.layers[i].slide;
        self.stop_typing();
        self.stop_crop();
        self.select_one(Some(id.to_owned()));
        self.activate(slide);
        self.trimming = Some(id.to_owned());
    }
    fn stop_trim(&mut self) {
        self.trimming = None;
    }
    fn trim_video_cmd(&mut self, c: &Value) {
        let id = c["layer"]
            .as_str()
            .or(self.trimming.as_deref())
            .or(self.selected.as_deref())
            .map(str::to_owned);
        self.trimming = None;
        let Some(id) = id else { return };
        let trim = c.get("trim").and_then(scene::VideoTrim::from_json);
        let before = self.deck.clone();
        if edit::trim_video(&mut self.deck, &id, trim) {
            self.remember(before);
        }
    }
    #[cfg(target_os = "macos")]
    fn right_down(&mut self, e: &MouseDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        if self.drag.is_some() || self.trimming.is_some() {
            return;
        }
        self.stop_typing();
        let [x, y] = self.to_canvas(e.position);
        let hit = self
            .deck
            .layers
            .iter()
            .rev()
            .find(|l| l.visible && l.contains(x, y))
            .map(|l| l.id.clone());
        match hit {
            Some(id) if !self.selection.contains(&id) => self.pick_layer(&id, false),
            Some(_) => {}
            None => {
                self.select_one(None);
                let at = (x / self.deck.w as f32).floor();
                if (0. ..self.deck.slides.len() as f32).contains(&at) {
                    self.activate(at as usize);
                }
            }
        }
        self.dirty = true;
        cx.notify();
        self.panels.canvas_menu(
            &self.selection,
            f32::from(e.position.x),
            f32::from(e.position.y),
        );
    }
    pub(crate) fn media_size_of(&self, l: &Layer) -> [f32; 2] {
        if let Some(img) = self.frames.photo(&l.path) {
            return img.size();
        }
        if let Some(img) = self.frames.video(&l.id) {
            return img.size();
        }
        if let Some(m) = self.deck.media.iter().find(|m| {
            l.asset_id() == Some(m.id.as_str())
                || (!l.path.as_os_str().is_empty() && m.path == l.path)
        }) && m.size[0] > 0.
            && m.size[1] > 0.
        {
            return m.size;
        }
        [l.w.max(1.), l.h.max(1.)]
    }
    pub(crate) fn begin_crop(&mut self, id: &str) {
        let Some(i) = self.deck.layers.iter().position(|l| l.id == id) else {
            return;
        };
        let l = &self.deck.layers[i];
        let has_media = !l.path.as_os_str().is_empty() || l.asset_id().is_some();
        if !l.kind.media() || !has_media {
            return;
        }
        let slide = l.slide;
        self.stop_typing();
        self.select_one(Some(id.to_owned()));
        self.activate(slide);
        if self.deck.layers[i].locked {
            let before = self.deck.clone();
            self.deck.layers[i].locked = false;
            self.remember(before);
        }
        self.cropping = Some(id.to_owned());
    }
    pub(crate) fn stop_crop(&mut self) {
        self.cropping = None;
    }
    /// The part of the window the panels leave for the slide being edited.
    fn stage(&self) -> Bounds<Pixels> {
        let b = self.viewport.get();
        let [l, t, r, bottom] = self.insets;
        let (w, h) = (f32::from(b.size.width), f32::from(b.size.height));
        rect(
            f32::from(b.left()) + l,
            f32::from(b.top()) + t,
            (w - l - r).max(100.),
            (h - t - bottom).max(100.),
        )
    }
    /// Where the first slide's corner sits in the window.
    fn origin(&self) -> [f32; 2] {
        let c = self.stage().center();
        let (w, h) = (
            self.deck.w as f32 * self.zoom,
            self.deck.h as f32 * self.zoom,
        );
        [
            f32::from(c.x) - (self.active as f32 + 0.5) * w + self.pan[0],
            f32::from(c.y) - h / 2. + self.pan[1],
        ]
    }
    fn to_canvas(&self, p: Point<Pixels>) -> [f32; 2] {
        let [x, y] = self.origin();
        [
            (f32::from(p.x) - x) / self.zoom,
            (f32::from(p.y) - y) / self.zoom,
        ]
    }
    fn visible_slides(&self) -> Range<usize> {
        let b = self.viewport.get();
        let w = self.deck.w as f32 * self.zoom;
        let x = self.origin()[0];
        let at = |v: Pixels| ((f32::from(v) - x) / w).max(0.);
        let count = self.deck.slides.len();
        let first = (at(b.left()) as usize).min(count);
        first..(at(b.right()).ceil() as usize).clamp(first, count)
    }

    /// Visible slides whose movies should advance. Like the Mac app, only the selected layer and
    /// those it blends with play on their own.
    fn moving_slides(&self) -> Vec<usize> {
        if self.trimming.is_some() {
            return vec![];
        }
        let moving_ids: Vec<&str> = self
            .selection
            .iter()
            .map(String::as_str)
            .filter(|id| self.prefs.play && self.deck.moves(id))
            .collect();
        self.visible_slides()
            .filter(|i| {
                let layers = self.deck.on_slide(*i);
                layers.iter().any(|l| l.kind == scene::Kind::Video)
                    && (self.frames.playing()
                        || moving_ids
                            .iter()
                            .any(|id| layers.iter().any(|l| l.id == *id)))
            })
            .collect()
    }

    /// Adds an undo step. Call it as part of every edit, with the deck from before.
    fn remember(&mut self, before: Deck) {
        self.revision += 1;
        // Everything done while typing becomes one step when it ends.
        if self.typing.is_some() {
            return;
        }
        if self.past.len() >= HISTORY {
            self.past.remove(0);
        }
        self.past.push(before);
        self.future.clear();
        self.save.remember(HISTORY);
        self.last_set = None;
    }
    fn edit(&mut self, f: impl FnOnce(&mut Layer)) {
        if let Some(i) = self.selection()
            && !self.deck.layers[i].locked
        {
            self.remember(self.deck.clone());
            f(&mut self.deck.layers[i]);
        }
    }
    fn step(&mut self, back: bool) {
        if self.typing.is_some() {
            return self.step_typing(back);
        }
        let (from, to) = if back {
            (&mut self.past, &mut self.future)
        } else {
            (&mut self.future, &mut self.past)
        };
        let Some(deck) = from.pop() else { return };
        to.push(std::mem::replace(&mut self.deck, deck));
        self.save.step(back);
        self.revision += 1;
        self.joined = (self.revision, blends::joined(&self.deck));
        self.active = self.active.min(self.deck.slides.len() - 1);
        self.validate_selection();
        self.last_set = None;
    }
    fn go(&mut self, i: usize) {
        self.active = i.min(self.deck.slides.len() - 1);
        self.pan = [0.; 2];
        self.select_one(None);
    }
    /// Makes a slide the one being edited without moving the canvas.
    fn activate(&mut self, slide: usize) {
        if slide != self.active {
            let w = self.deck.w as f32 * self.zoom;
            self.pan[0] += (slide as f32 - self.active as f32) * w;
            self.active = slide;
            self.fitted = false;
        }
    }
    fn fit(&mut self) {
        let b = self.stage().size;
        self.zoom = ((f32::from(b.height) - 76.) / self.deck.h as f32)
            .min((f32::from(b.width) - 48.) / self.deck.w as f32)
            .clamp(0.02, 2.);
        self.pan = [0.; 2];
        self.fitted = true;
    }
    /// Zooms around a point in the window, or the middle of the stage.
    fn zoom_to(&mut self, zoom: f32, around: Option<Point<Pixels>>) {
        let around = around.unwrap_or_else(|| self.stage().center());
        let [x, y] = self.to_canvas(around);
        self.zoom = zoom.clamp(0.02, 4.);
        let [nx, ny] = self.to_canvas(around);
        self.pan[0] += (nx - x) * self.zoom;
        self.pan[1] += (ny - y) * self.zoom;
        self.fitted = false;
    }
    fn set(&mut self, id: &str, field: &str, value: f32) {
        let Some(i) = self.deck.layers.iter().position(|l| l.id == id) else {
            return;
        };
        let locked = self.deck.layers[i].locked && field != "opacity";
        if locked || !value.is_finite() || value.abs() > 1e5 {
            return;
        }
        let mut l = self.deck.layers[i].clone();
        let width = self.deck.w as f32;
        match field {
            "x" => l.x = l.slide as f32 * width + value,
            "y" => l.y = value,
            "width" if l.kind == scene::Kind::Text && l.data["autoFit"] != true => {
                l.w = value.clamp(8., 32768.);
                text::fit(&mut l, &self.deck.layers[i], Sizing::Fixed, [0.; 2], width);
            }
            "width" => l.w = value.clamp(8., 32768.),
            "height" => l.h = value.clamp(8., 32768.),
            "rotation" => l.angle = value.rem_euclid(360.),
            "opacity" => l.opacity = value.clamp(0., 1.),
            "crop" => l.crop = value.clamp(1., 20.),
            "cropX" | "cropOffsetX" => l.offset[0] = value.clamp(-0.5, 0.5),
            "cropY" | "cropOffsetY" => l.offset[1] = value.clamp(-0.5, 0.5),
            _ => {}
        }
        if l.same(&self.deck.layers[i]) {
            return;
        }
        let key = format!("{id}.{field}");
        let merge = self
            .last_set
            .as_ref()
            .is_some_and(|(k, t)| *k == key && t.elapsed() < Duration::from_millis(750));
        if merge {
            self.revision += 1;
            self.save.mark_merged_edit();
        } else {
            self.remember(self.deck.clone());
        }
        self.last_set = Some((key, Instant::now()));
        self.deck.layers[i] = l;
    }
    fn arrange(&mut self, order: Vec<Option<usize>>, active: usize) {
        self.remember(self.deck.clone());
        self.deck.arrange(&order);
        self.go(active);
    }
    fn delete(&mut self) {
        if self.selection.is_empty() {
            return;
        }
        let before = self.deck.clone();
        if edit::delete_layers(&mut self.deck, &self.selection) {
            self.remember(before);
            self.select_one(None);
        }
    }

    /// Runs a command from a panel, menu or shortcut.
    fn command(&mut self, c: &Value, window: &mut Window, cx: &mut Context<Self>) {
        let name = c["command"].as_str().unwrap_or_default();
        if name == "insets" {
            for (inset, v) in self
                .insets
                .iter_mut()
                .zip(c["value"].as_array().into_iter().flatten())
            {
                *inset = v.as_f64().unwrap_or_default() as f32;
            }
            return cx.notify();
        }
        if name == "preferences" {
            let on = |key: &str| c[key].as_bool().unwrap_or(true);
            let prefs = Prefs {
                snapping: on("snapping"),
                seams: on("seams"),
                play: on("play"),
            };
            if std::mem::replace(&mut self.prefs, prefs) != prefs {
                cx.notify();
            }
            return;
        }
        if name == "dropHover" {
            if self.drop_hover(c) {
                cx.notify();
            }
            return;
        }
        if name == "dropExit" {
            if self.drop_exit() {
                cx.notify();
            }
            return;
        }
        // The picker takes its time, and what it brings can't be lost to a gesture.
        if name == "importPhotos" {
            return self.import_photos(c, window, cx);
        }
        // A gesture in progress owns the document until the mouse comes up.
        if self.drag.is_some() {
            return;
        }
        // While the trimmer sheet is open, canvas shortcuts and edits must not touch the document.
        if self.trimming.is_some()
            && !matches!(
                name,
                "trim" | "endTrim" | "insets" | "dismiss" | "quit" | "close" | "open" | "openPath"
            )
        {
            return;
        }
        // These go on around the text being typed. Anything else ends it first.
        let around = match name {
            "style" => c["values"].get("text").is_none(),
            "styleLayers" | "textWidth" => self.styles_typed_only(c),
            "select" => c["layer"].as_str() == self.typing.as_ref().map(|t| t.id.as_str()),
            "set" | "textBox" | "undo" | "redo" | "play" | "dismiss" | "fit" | "zoomIn"
            | "zoomOut" | "zoom" | "zoomToggle" => true,
            _ => false,
        };
        if !around {
            self.stop_typing();
        }
        let keep_crop = matches!(
            name,
            "set"
                | "undo"
                | "redo"
                | "play"
                | "dismiss"
                | "fit"
                | "zoomIn"
                | "zoomOut"
                | "zoom"
                | "zoomToggle"
                | "crop"
                | "endCrop"
        );
        if !keep_crop {
            self.stop_crop();
        }
        self.validate_trimming();
        self.keep_matches();
        self.dirty = true;
        let number = c["value"].as_f64().unwrap_or_default() as f32;
        let (count, active) = (self.deck.slides.len(), self.active);
        let mut order: Vec<_> = (0..count).map(Some).collect();
        match name {
            "open" => cx.defer(welcome::browse),
            "openPath" => {
                if let Some(p) = c["path"].as_str() {
                    welcome::open(p.into(), cx);
                }
            }
            "dropMedia" => self.drop_media(c),
            "dropFiles" => self.drop_files_on_canvas(c, window, cx),
            "locate" => self.locate_media(c, window, cx),
            "importLibrary" => self.import_library_only(drop::parse_paths(&c["paths"]), window, cx),
            "reorderSlides" => self.reorder_slides(c),
            "reorderLayers" => self.reorder_layers(c),
            "save" => self.save(window, cx),
            "saveCopy" => self.save_copy(cx),
            "duplicateProject" => self.duplicate_project(window, cx),
            "renameProject" => match c["value"].as_str() {
                Some(name) => self.rename_project(name, window, cx),
                None => self.ask_where(true, window, cx),
            },
            "moveProject" => match c["path"].as_str() {
                Some(folder) => self.move_project(folder.as_ref(), window, cx),
                None => self.ask_where(false, window, cx),
            },
            "quit" => cx.defer(save::quit),
            "versions" => self.request_version(None, window, cx),
            "revert" => self.request_version(c["date"].as_f64(), window, cx),
            "close" => {
                if self.request_close(window, cx) {
                    window.remove_window();
                }
            }
            "import" => self.pick(window, cx),
            "export" => self.export_panel(false, cx),
            "exportSlide" => self.export_panel(true, cx),
            "share" => self.share(cx),
            "undo" => self.step(true),
            "redo" => self.step(false),
            "play" => {
                let play = !self.frames.playing() && self.has_video();
                self.frames.play_all(play);
            }
            "crop" => {
                let id = c["layer"].as_str().map(str::to_owned).or_else(|| {
                    (self.selection.len() == 1)
                        .then(|| self.selected.clone())
                        .flatten()
                });
                if let Some(id) = id {
                    self.begin_crop(&id);
                }
            }
            "endCrop" => self.stop_crop(),
            "beginTrim" => {
                let id = c["layer"].as_str().map(str::to_owned).or_else(|| {
                    (self.selection.len() == 1)
                        .then(|| self.selected.clone())
                        .flatten()
                });
                if let Some(id) = id {
                    self.begin_trim(&id);
                }
            }
            "endTrim" => self.stop_trim(),
            "trim" => self.trim_video_cmd(c),
            "delete" => self.delete(),
            "style" => self.style(c),
            "addText" => self.add_text(c, None, cx),
            "textBox" => self.set_text_box(c["value"].as_str().unwrap_or_default()),
            "addShape" => self.add_shape(c),
            "copy" => self.copy_selection(),
            "cut" => self.cut_selection(),
            "paste" => self.paste_clipboard(window, cx),
            "duplicate" => self.duplicate(c),
            "lock" => self.toggle_lock(c),
            "hide" => self.toggle_hide(c),
            "order" => self.order(c),
            "group" => self.group_selection(),
            "ungroup" => self.ungroup_selection(),
            "ungroupMember" => self.ungroup_member_cmd(c),
            "selectParent" => self.select_parent(),
            "enterGroup" => {
                if let Some(id) = c["layer"].as_str() {
                    self.select_one(Some(id.to_owned()));
                }
            }
            "rename" => self.rename(c),
            "align" => self.align(c),
            "distribute" => self.distribute(c),
            "applyGrid" => self.apply_grid_cmd(c),
            "setGrid" => self.set_grid_cmd(c),
            "linkGrid" => self.link_grid_cmd(),
            "reattachGrid" => self.reattach_grid_cmd(),
            "gridSpacingAll" => self.grid_spacing_all_cmd(c),
            "swapPhotos" => self.swap_photos_cmd(c),
            "shufflePhotos" => self.shuffle_photos_cmd(),
            "moveSelection" => {
                let dx = c["dx"].as_f64().unwrap_or(0.) as f32;
                let dy = c["dy"].as_f64().unwrap_or(0.) as f32;
                self.move_selection(dx, dy, "selection-move");
            }
            "resizeSelection" => self.resize_selection(c),
            "opacitySelection" => self.opacity_selection(number),
            "selectAll" => self.select_all_layers(),
            "background" => self.background(c),
            "backgroundAll" => self.background_all(),
            "dismiss" => self.message.clear(),
            "fit" => self.fit(),
            "zoomIn" => self.zoom_to(self.zoom * 1.25, None),
            "zoomOut" => self.zoom_to(self.zoom / 1.25, None),
            "zoom" if number > 0. => self.zoom_to(number, None),
            // A two-finger double-tap swaps between fitting the slide and full size.
            "zoomToggle" => {
                let zoom = self.zoom;
                self.fit();
                if (zoom - self.zoom).abs() < 0.01 {
                    let at = |key: &str| px(c[key].as_f64().unwrap_or_default() as f32);
                    self.zoom_to(1., Some(point(at("x"), at("y"))));
                }
            }
            "phonePreview" => {
                #[cfg(target_os = "macos")]
                self.panels.phone_preview(false);
            }
            "fullScreenPreview" => {
                #[cfg(target_os = "macos")]
                self.panels.phone_preview(true);
            }
            "slide" => self.go(number.max(0.) as usize),
            "select" => {
                if let Some(arr) = c["layers"].as_array() {
                    let ids: Vec<String> = arr
                        .iter()
                        .filter_map(Value::as_str)
                        .map(str::to_owned)
                        .collect();
                    let primary = c["primary"].as_str();
                    if let Some(slide) = edit::action_slide(&self.deck, &ids)
                        && slide != active
                    {
                        self.go(slide);
                    }
                    if ids.len() != 1 || !self.pick_blend(&ids[0]) {
                        self.select_layers(ids, primary);
                    }
                } else if let Some(l) = self.deck.layers.iter().find(|l| c["layer"] == *l.id) {
                    let (id, slide) = (l.id.clone(), l.slide);
                    if slide != active {
                        self.go(slide);
                    }
                    self.select_one(Some(id));
                } else if c["layer"].is_null() {
                    self.select_one(None);
                }
            }
            "addSlide" if count < 100 => {
                order.insert(active + 1, None);
                self.arrange(order, active + 1);
            }
            "duplicateSlide" if count < 100 => {
                order.insert(active + 1, Some(active));
                self.arrange(order, active + 1);
            }
            "deleteSlide" if count > 1 => {
                order.remove(active);
                self.arrange(order, active);
            }
            "moveSlide" => {
                let to = active as i64 + number as i64;
                if (0..count as i64).contains(&to) && to != active as i64 {
                    let slide = order.remove(active);
                    order.insert(to as usize, slide);
                    self.arrange(order, to as usize);
                }
            }
            "setFormat" => {
                let size = |key: &str| c[key].as_f64().unwrap_or_default().round() as u32;
                let before = self.deck.clone();
                if self.deck.set_format(scene::Format {
                    name: c["name"].as_str().unwrap_or_default().into(),
                    w: size("width"),
                    h: size("height"),
                }) {
                    self.remember(before);
                    // The photos didn't move against each other, so blends stay matched.
                    self.joined = (self.revision, blends::joined(&self.deck));
                    self.fit();
                }
            }
            "editText" => {
                if let Some(id) = self.selected.clone().filter(|_| self.text_selected()) {
                    self.start_typing(&id, None, cx);
                }
            }
            "nextLayer" => self.select_next(number as isize),
            "set" => {
                if let (Some(id), Some(field)) = (c["layer"].as_str(), c["field"].as_str()) {
                    self.set(id, field, number);
                }
            }
            _ => {
                let _ = self.look_command(name, c)
                    || self.library_command(name, c, window, cx)
                    || self.blend_command(name, c, window, cx);
            }
        }
        if self.typing.is_some()
            && matches!(
                name,
                "style" | "styleLayers" | "textWidth" | "set" | "textBox"
            )
        {
            self.restyled();
        }
        cx.notify();
    }

    fn pick(&mut self, window: &Window, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        let paths = cx.prompt_for_paths(PathPromptOptions {
            files: true,
            directories: false,
            multiple: true,
            prompt: Some("Import".into()),
        });
        cx.spawn_in(window, async move |this, cx| {
            if let Ok(Ok(Some(paths))) = paths.await {
                this.update_in(cx, |s, window, cx| s.load(paths, false, window, cx))
                    .ok();
            }
        })
        .detach();
    }
    fn load(
        &mut self,
        paths: Vec<PathBuf>,
        project: bool,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy || paths.is_empty() {
            return;
        }
        if project {
            if !paths[0].join("project.json").is_file() {
                self.say("That isn't an Open-SCRL project");
                return cx.notify();
            }
            self.busy = true;
            self.say("Opening project…");
            let job = cx.background_spawn(async move { Deck::open(&paths[0]) });
            cx.spawn_in(window, async move |this, cx| {
                let result = job.await;
                this.update_in(cx, |s, window, cx| {
                    s.busy = false;
                    match result {
                        Ok(deck) => s.show(deck, window),
                        Err(e) => s.say(format!("{e:#}")),
                    }
                    cx.notify();
                })
                .ok();
            })
            .detach();
            return cx.notify();
        }
        self.busy = true;
        self.say("Importing…");
        let job = cx.background_spawn(async move {
            let count = paths.len();
            let found: Vec<_> = paths.into_iter().filter_map(Media::read).collect();
            (count - found.len(), found)
        });
        cx.spawn_in(window, async move |this, cx| {
            let (unread, found) = job.await;
            this.update_in(cx, |s, _, cx| {
                s.busy = false;
                s.message.clear();
                if !found.is_empty() {
                    s.finish(cx);
                    s.import(found);
                }
                if unread > 0 {
                    s.say(format!("{unread} of the files can't be opened"));
                }
                s.dirty = true;
                cx.notify();
            })
            .ok();
        })
        .detach();
        cx.notify();
    }
    /// Puts each file on a slide of its own, starting with the one being edited.
    fn import(&mut self, found: Vec<Media>) {
        self.stop_typing();
        self.remember(self.deck.clone());
        let mut media = (*self.deck.media).clone();
        let mut selected = None;
        for (n, m) in found.into_iter().enumerate() {
            let slide = self.active + n;
            if slide >= self.deck.slides.len() {
                if slide >= 100 {
                    self.say("A carousel holds at most 100 slides");
                    break;
                }
                self.deck.slides.push(Slide::blank());
            }
            let m = if let Some(existing) = media.iter().find(|o| o.path == m.path) {
                existing.clone()
            } else {
                media.push(m.clone());
                m
            };
            let id = self.insert(&m, slide);
            selected.get_or_insert(id);
        }
        self.deck.media = Arc::new(media);
        self.select_one(selected);
    }
    /// Centers a photo or video on a slide, above everything else there.
    fn insert(&mut self, m: &Media, slide: usize) -> String {
        let layer = Layer::from_media(m, slide, self.deck.w as f32, self.deck.h as f32);
        edit::insert_on_slide(&mut self.deck, layer)
    }
    fn show(&mut self, deck: Deck, window: &mut Window) {
        self.stop_typing();
        self.stop_crop();
        self.stop_trim();
        self.drag = None;
        self.space_down = false;
        self.past.clear();
        self.future.clear();
        let stamp = deck.opened_stamp.clone();
        let updated_at = deck
            .saved_doc
            .as_ref()
            .and_then(|d| d["updatedAt"].as_f64())
            .unwrap_or(0.);
        self.save.reset(stamp, updated_at);
        self.sync_window_edited(window);
        self.frames.reset(window);
        if let Some(path) = &deck.project {
            self.save.held = follow::Held::new(path);
            if self.adopt_scratch(path) {
                self.save.saved_state_id = None;
            } else {
                welcome::recent(path);
            }
        }
        self.deck = deck;
        self.links.reset();
        self.revision += 1;
        self.joined = (self.revision, blends::joined(&self.deck));
        self.match_job += 1;
        self.matching.clear();
        #[cfg(target_os = "macos")]
        panels::reopened(self);
        self.last_set = None;
        self.go(0);
        self.fit();
        self.message.clear();
        if self.deck.skipped + self.deck.effects > 0 {
            self.message = format!(
                "{} layers and {} effects can't be shown here",
                self.deck.skipped, self.deck.effects
            );
        }
        self.dirty = true;
    }
    fn export_panel(&mut self, single_slide: bool, cx: &mut Context<Self>) {
        #[cfg(target_os = "macos")]
        {
            if self.busy || self.deck.slides.is_empty() {
                return;
            }
            self.follow_project(cx);
            match save::project_snapshot_json(&self.deck) {
                Ok(snapshot) => {
                    if single_slide {
                        self.panels.export_slide(&snapshot, self.active);
                    } else {
                        self.panels.export_carousel(&snapshot, self.active);
                    }
                }
                Err(e) => {
                    self.say(format!("Export failed. {e:#}"));
                    cx.notify();
                }
            }
        }
        #[cfg(not(target_os = "macos"))]
        {
            let _ = single_slide;
            self.export(cx);
        }
    }
    /// Exports every slide to a temporary folder and opens the share menu for them.
    fn share(&mut self, cx: &mut Context<Self>) {
        #[cfg(target_os = "macos")]
        {
            if self.busy || self.deck.slides.is_empty() {
                return;
            }
            self.follow_project(cx);
            match save::project_snapshot_json(&self.deck) {
                Ok(snapshot) => self.panels.share_carousel(&snapshot),
                Err(e) => {
                    self.say(format!("Sharing failed. {e:#}"));
                    cx.notify();
                }
            }
        }
        #[cfg(not(target_os = "macos"))]
        {
            self.say("Sharing needs the Mac app");
            cx.notify();
        }
    }
    #[cfg_attr(target_os = "macos", allow(dead_code))]
    fn export(&mut self, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        let paths = cx.prompt_for_paths(PathPromptOptions {
            files: false,
            directories: true,
            multiple: false,
            prompt: Some("Export Here".into()),
        });
        cx.spawn(async move |this, cx| {
            let Ok(Ok(Some(paths))) = paths.await else {
                return;
            };
            let Some(parent) = paths.first() else { return };
            let inside = parent.ancestors().any(|p| {
                p.extension()
                    .is_some_and(|e| e.eq_ignore_ascii_case("openscrl"))
            });
            let Ok(Some(deck)) = this.update(cx, |s, cx| {
                // Something else may have started while the panel was open.
                if s.busy {
                    return None;
                }
                cx.notify();
                if inside {
                    s.say("Choose a folder outside the project");
                } else {
                    s.busy = true;
                    s.say("Exporting slides…");
                }
                (!inside).then(|| s.deck.clone())
            }) else {
                return;
            };
            let dir = (1..)
                .map(|n| match n {
                    1 => parent.join(&deck.name),
                    n => parent.join(format!("{} {n}", deck.name)),
                })
                .find(|p| !p.exists())
                .unwrap();
            let count = deck.slides.len();
            let result = cx
                .background_spawn(async move { deck.export(&dir).map(|_| dir) })
                .await;
            this.update(cx, |s, cx| {
                s.busy = false;
                match result {
                    Ok(dir) => {
                        cx.reveal_path(&dir);
                        s.say(format!("Exported {count} slides"));
                    }
                    Err(e) => s.say(format!("Export failed. {e:#}")),
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn canvas(&self, cx: &Context<Self>) -> impl IntoElement + use<> {
        enum Item {
            Fill(Bounds<Pixels>, Rgba),
            Image {
                mask: Option<Bounds<Pixels>>,
                clip: Bounds<Pixels>,
                at: Bounds<Pixels>,
                corners: Corners<Pixels>,
                picture: Picture,
            },
            Border {
                mask: Bounds<Pixels>,
                frame: Bounds<Pixels>,
                corners: Corners<Pixels>,
                color: Rgba,
                width: Pixels,
            },
        }
        let [ox, oy] = self.origin();
        let z = self.zoom;
        let (w, h) = (self.deck.w as f32 * z, self.deck.h as f32 * z);
        let mut items = vec![];
        let mut labels = vec![];
        for i in self.visible_slides() {
            let area = rect(ox + i as f32 * w, oy, w, h);
            let slide = &self.deck.slides[i];
            items.push(Item::Fill(area, rgb(slide.color)));
            let owned;
            let parts = match self.frames.plan(i) {
                Some(parts) => parts,
                None => {
                    owned = self.deck.plan(i);
                    &owned
                }
            };
            for part in parts {
                match part {
                    Part::Solid(_) => {}
                    Part::Group { key, layers, .. } => {
                        if let Some((image, [dx, dy])) =
                            self.frames.group_at(key, &self.deck, layers)
                        {
                            let shifted = dx != 0. || dy != 0.;
                            let at = if shifted {
                                rect(
                                    f32::from(area.origin.x) + dx * z,
                                    f32::from(area.origin.y) + dy * z,
                                    w,
                                    h,
                                )
                            } else {
                                area
                            };
                            items.push(Item::Image {
                                mask: shifted.then_some(area),
                                clip: at.intersect(&area),
                                at,
                                corners: Corners::default(),
                                picture: image,
                            });
                        }
                    }
                    Part::Photo(idx) => {
                        let l = &self.deck.layers[*idx];
                        let Some(image) = self.frames.photo(&l.path) else {
                            continue;
                        };
                        let size = image.size();
                        let [x, y, pw, ph] = l.cover(size[0], size[1]);
                        let at = [ox + l.x * z, oy + l.y * z];
                        let frame = rect(at[0], at[1], l.w * z, l.h * z);
                        let image_at = rect(at[0] + x * z, at[1] + y * z, pw * z, ph * z);
                        let cr = l.corner_radius();
                        let border = l.border();
                        if cr <= 0. && border.is_none() {
                            items.push(Item::Image {
                                mask: None,
                                clip: frame.intersect(&area),
                                at: image_at,
                                corners: Corners::default(),
                                picture: image,
                            });
                        } else {
                            let radii = Corners::all(px(cr * z));
                            items.push(Item::Image {
                                mask: Some(area),
                                clip: frame,
                                at: image_at,
                                corners: radii,
                                picture: image,
                            });
                            if let Some((color, width)) = border {
                                items.push(Item::Border {
                                    mask: area,
                                    frame,
                                    corners: radii,
                                    color: rgba(color),
                                    width: px(width * z),
                                });
                            }
                        }
                    }
                    Part::Video(idx) => {
                        let l = &self.deck.layers[*idx];
                        let Some(image) = self.frames.video(&l.id) else {
                            continue;
                        };
                        let size = image.size();
                        let [x, y, pw, ph] = l.cover(size[0], size[1]);
                        let at = [ox + l.x * z, oy + l.y * z];
                        let frame = rect(at[0], at[1], l.w * z, l.h * z);
                        let clip = frame.intersect(&area);
                        if clip.size.width <= px(0.) || clip.size.height <= px(0.) {
                            continue;
                        }
                        let image_at = rect(at[0] + x * z, at[1] + y * z, pw * z, ph * z);
                        items.push(Item::Image {
                            mask: Some(clip),
                            clip,
                            at: image_at,
                            corners: Corners::default(),
                            picture: image,
                        });
                    }
                    Part::Sprite { layer, .. } => {
                        let l = &self.deck.layers[*layer];
                        let Some((image, r)) = self.frames.sprite(&l.id) else {
                            continue;
                        };
                        let sprite_at = rect(
                            ox + (l.x + r[0]) * z,
                            oy + (l.y + r[1]) * z,
                            r[2] * z,
                            r[3] * z,
                        );
                        items.push(Item::Image {
                            mask: Some(area),
                            clip: sprite_at,
                            at: sprite_at,
                            corners: Corners::default(),
                            picture: image,
                        });
                    }
                }
            }
            if i > 0 {
                let x = f32::from(area.left()).round();
                items.push(Item::Fill(rect(x, oy, 0.5, h), rgba(0x80808073)));
            }
            let active = i == self.active;
            labels.push(
                div()
                    .absolute()
                    .left(area.left() + px(2.))
                    .top(px(oy - 22.))
                    .text_size(px(11.))
                    .line_height(px(14.))
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(if active {
                        rgb(ACCENT)
                    } else {
                        rgba(0xffffff8c)
                    })
                    .child(format!("{}", i + 1)),
            );
        }
        let active = rect(ox + self.active as f32 * w - 2., oy - 2., w + 4., h + 4.);
        let moving = self.drag.as_ref().is_some_and(Drag::moving);
        let still = !moving && self.typing.is_none();
        let multi_selection = self.selection_box().map(|(_, b, locked)| {
            let outlines: Vec<[Point<Pixels>; 4]> = self
                .selected_indices()
                .into_iter()
                .map(|i| {
                    corners(&self.deck.layers[i])
                        .map(|[x, y]| point(px(ox + x * z), px(oy + y * z)))
                })
                .collect();
            let box_corners = [
                point(px(ox + b[0] * z), px(oy + b[1] * z)),
                point(px(ox + (b[0] + b[2]) * z), px(oy + b[1] * z)),
                point(px(ox + (b[0] + b[2]) * z), px(oy + (b[1] + b[3]) * z)),
                point(px(ox + b[0] * z), px(oy + (b[1] + b[3]) * z)),
            ];
            let handles: Vec<_> = (!locked && still)
                .then(|| drag::selection_handles(b, z))
                .into_iter()
                .flatten()
                .map(|(kind, [x, y])| (kind, point(px(ox + x * z), px(oy + y * z))))
                .collect();
            (outlines, box_corners, handles)
        });
        let selection = multi_selection
            .is_none()
            .then(|| self.selection())
            .flatten()
            .map(|i| {
                let l = &self.deck.layers[i];
                let points = corners(l).map(|[x, y]| point(px(ox + x * z), px(oy + y * z)));
                let cropping_this = self.cropping.as_deref() == Some(l.id.as_str());
                let handles = (l.visible && !l.locked && still && !cropping_this)
                    .then(|| drag::handles(l, z));
                let handles: Vec<_> = handles
                    .into_iter()
                    .flatten()
                    .map(|(kind, [x, y])| (kind, point(px(ox + x * z), px(oy + y * z))))
                    .collect();
                (points, l.locked || !l.visible || cropping_this, handles)
            });
        let crop_overlay = self
            .cropping
            .as_deref()
            .and_then(|id| self.deck.layers.iter().find(|l| l.id == id))
            .map(|l| {
                let pic = self
                    .frames
                    .photo(&l.path)
                    .or_else(|| self.frames.video(&l.id));
                let media_size = pic
                    .as_ref()
                    .map(Picture::size)
                    .unwrap_or_else(|| self.media_size_of(l));
                let [mx, my, mw, mh] = l.cover(media_size[0], media_size[1]);
                let media_corners = [
                    [l.x + mx, l.y + my],
                    [l.x + mx + mw, l.y + my],
                    [l.x + mx + mw, l.y + my + mh],
                    [l.x + mx, l.y + my + mh],
                ]
                .map(|p| drag::turn(l, p, false))
                .map(|[px_, py_]| point(px(ox + px_ * z), px(oy + py_ * z)));
                let upright = l.angle % 360. == 0.;
                let frame = rect(ox + l.x * z, oy + l.y * z, l.w * z, l.h * z);
                let media_rect = rect(ox + (l.x + mx) * z, oy + (l.y + my) * z, mw * z, mh * z);
                (media_corners, upright, frame, media_rect, pic)
            });
        let empty_slot_highlight = (self.selection.len() == 1)
            .then(|| self.selection())
            .flatten()
            .map(|i| &self.deck.layers[i])
            .filter(|l| grids::is_empty_slot(l))
            .map(|l| corners(l).map(|[x, y]| point(px(ox + x * z), px(oy + y * z))));
        let marquee = self
            .drag
            .as_ref()
            .and_then(Drag::marquee)
            .map(|m| rect(ox + m[0] * z, oy + m[1] * z, m[2] * z, m[3] * z));
        // Guides are in the coordinates of the slide the layer belongs to.
        let owner = self.selection().map_or(0, |i| self.deck.layers[i].slide);
        let left = ox + owner as f32 * w;
        let guides: Vec<_> = self
            .drag
            .iter()
            .flat_map(|d| &d.lines)
            .map(|l| {
                let [x0, y0, x1, y1] = l.map(|v| v as f32 * z);
                let (x, y) = ((left + x0).round(), (oy + y0).round());
                rect(x, y, (x1 - x0).max(1.), (y1 - y0).max(1.))
            })
            .collect();
        let seams: Vec<_> = self
            .seams()
            .into_iter()
            .map(|[x, top, bottom]| [ox + x * z, oy + top * z, oy + bottom * z])
            .collect();
        let typing = self.typing.as_ref().zip(self.selection()).map(|(t, i)| {
            let l = &self.deck.layers[i];
            let at = |[x, y]: [f32; 2]| point(px(ox + x * z), px(oy + y * z));
            let [x, y, w, h] = l.bounds();
            let area = rect(ox + x * z, oy + y * z, w * z, h * z);
            let marks = t.marks(l);
            (
                area.dilate(px(8.)),
                marks
                    .selection
                    .iter()
                    .map(|q| q.map(at))
                    .collect::<Vec<_>>(),
                marks.lines.iter().map(|q| q.map(at)).collect::<Vec<_>>(),
                marks.color,
            )
        });
        let text_area = typing.as_ref().map(|t| t.0);
        let (focus, view) = (self.focus.clone(), cx.entity());
        let drop_highlight = self
            .drop_target
            .as_ref()
            .and_then(|id| self.deck.layers.iter().find(|l| l.id == *id))
            .map(|l| corners(l).map(|[x, y]| point(px(ox + x * z), px(oy + y * z))));
        let viewport = self.viewport.clone();
        div()
            .size_full()
            .children([canvas(
                move |b, window, _| {
                    if viewport.replace(b) != b {
                        window.refresh();
                    }
                    text_area.map(|area| window.insert_hitbox(area, HitboxBehavior::Normal))
                },
                move |b, text_area, window, cx| {
                    for item in items {
                        match item {
                            Item::Fill(b, color) => window.paint_quad(fill(b, color)),
                            Item::Image {
                                mask,
                                clip,
                                at,
                                corners,
                                picture,
                            } => {
                                if let Some(bounds) = mask {
                                    window.with_content_mask(
                                        Some(ContentMask { bounds }),
                                        |window| picture.paint(clip, at, corners, window),
                                    );
                                } else {
                                    picture.paint(clip, at, corners, window);
                                }
                            }
                            Item::Border {
                                mask,
                                frame,
                                corners,
                                color,
                                width,
                            } => {
                                window.with_content_mask(
                                    Some(ContentMask { bounds: mask }),
                                    |window| {
                                        window.paint_quad(
                                            outline(frame, color, BorderStyle::Solid)
                                                .corner_radii(corners)
                                                .border_widths(width),
                                        );
                                    },
                                );
                            }
                        }
                    }
                    window.paint_quad(
                        outline(active, rgb(ACCENT), BorderStyle::default()).border_widths(px(2.)),
                    );
                    for [x, top, bottom] in seams {
                        window.paint_quad(fill(
                            rect(x - 6., top, 12., bottom - top),
                            rgba((GUIDE << 8) | 0x29),
                        ));
                        let mut path = PathBuilder::stroke(px(1.5)).dash_array(&[px(8.), px(5.)]);
                        path.move_to(point(px(x), px(top)));
                        path.line_to(point(px(x), px(bottom)));
                        if let Ok(path) = path.build() {
                            window.paint_path(path, rgb(GUIDE));
                        }
                    }
                    for b in guides {
                        window.paint_quad(fill(b, rgb(GUIDE)));
                    }
                    if let Some((media_corners, upright, frame, media_rect, pic)) = crop_overlay {
                        if upright {
                            let (fl, ft, fr, fb) = (
                                f32::from(frame.left()),
                                f32::from(frame.top()),
                                f32::from(frame.right()),
                                f32::from(frame.bottom()),
                            );
                            let (bl, bt, br, bb) = (
                                f32::from(b.left()),
                                f32::from(b.top()),
                                f32::from(b.right()),
                                f32::from(b.bottom()),
                            );
                            // Four strips around the crop frame covering the whole viewport.
                            let strips = [
                                rect(bl, bt, (br - bl).max(0.), (ft - bt).max(0.)),
                                rect(bl, fb, (br - bl).max(0.), (bb - fb).max(0.)),
                                rect(bl, ft, (fl - bl).max(0.), (fb - ft).max(0.)),
                                rect(fr, ft, (br - fr).max(0.), (fb - ft).max(0.)),
                            ];
                            // Dim outside the crop frame, and reveal cropped-out image pixels faintly.
                            for strip in strips {
                                if strip.size.width > px(0.) && strip.size.height > px(0.) {
                                    window.paint_quad(fill(strip, rgba(0x00000059)));
                                }
                            }
                            if let Some(pic) = pic {
                                for strip in strips {
                                    let clip = media_rect.intersect(&strip);
                                    if clip.size.width > px(0.) && clip.size.height > px(0.) {
                                        pic.clone().paint(
                                            clip,
                                            media_rect,
                                            Corners::default(),
                                            window,
                                        );
                                        window.paint_quad(fill(clip, rgba(0x0000008c)));
                                    }
                                }
                            }
                        }
                        let mut path = PathBuilder::stroke(px(1.5)).dash_array(&[px(6.), px(4.)]);
                        path.add_polygon(&media_corners, true);
                        if let Ok(path) = path.build() {
                            window.paint_path(path, rgb(ACCENT));
                        }
                    }
                    if let Some(points) = empty_slot_highlight {
                        let mut fill_path = PathBuilder::fill();
                        fill_path.add_polygon(&points, true);
                        if let Ok(path) = fill_path.build() {
                            window.paint_path(path, rgba((ACCENT << 8) | 0x24));
                        }
                    }
                    if let Some((outlines, box_corners, handles)) = multi_selection {
                        paint_multi_selection(&outlines, &box_corners, &handles, window);
                    } else if let Some((points, locked, handles)) = selection {
                        paint_selection(&points, locked, &handles, window);
                    }
                    if let Some(m) = marquee {
                        window.paint_quad(
                            fill(m, rgba((ACCENT << 8) | 0x1f))
                                .border_widths(px(1.))
                                .border_color(rgba((ACCENT << 8) | 0xd9)),
                        );
                    }
                    if let (Some((_, selection, lines, color)), Some(area)) = (typing, text_area) {
                        window.set_cursor_style(CursorStyle::IBeam, &area);
                        let fill = ACCENT << 8 | 0x59;
                        let shapes = selection
                            .iter()
                            .map(|q| (&q[..], PathBuilder::fill(), fill));
                        let stroke = || PathBuilder::stroke(px(2.));
                        let lines = lines.iter().map(|q| (&q[..], stroke(), color));
                        for (points, mut path, color) in shapes.chain(lines) {
                            path.add_polygon(points, points.len() > 2);
                            if let Ok(path) = path.build() {
                                window.paint_path(path, rgba(color));
                            }
                        }
                        window.handle_input(&focus, ElementInputHandler::new(b, view), cx);
                    }
                    if let Some(points) = drop_highlight {
                        let mut fill_path = PathBuilder::fill();
                        fill_path.add_polygon(&points, true);
                        if let Ok(path) = fill_path.build() {
                            window.paint_path(path, rgba((ACCENT << 8) | 0x47));
                        }
                        let mut stroke_path = PathBuilder::stroke(px(2.5));
                        stroke_path.add_polygon(&points, true);
                        if let Ok(path) = stroke_path.build() {
                            window.paint_path(path, rgb(ACCENT));
                        }
                    }
                },
            )
            .size_full()
            .into_any_element()])
            .children(labels)
    }
}

impl Render for Studio {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if self.fitted && self.drag.is_none() {
            let zoom = self.zoom;
            self.fit();
            self.dirty |= zoom != self.zoom;
        }
        self.validate_trimming();
        self.keep_matches();
        self.fetch_links(window, cx);
        frames::refresh(self, window, cx, false);
        frames::animate(self, window, cx);
        self.sync_window_edited(window);
        self.watch(window, cx);
        #[cfg(target_os = "macos")]
        panels::sync(self, window, cx);

        macro_rules! commands {
            ($root:expr, $($action:ty => $command:expr),* $(,)?) => {
                $root$(.on_action(cx.listener(|s, _: &$action, window, cx| {
                    s.command(&json!({"command": $command}), window, cx)
                })))*
            };
        }
        macro_rules! edits {
            ($root:expr, $($action:ty => |$s:ident, $a:ident| $body:expr),* $(,)?) => {
                $root$(.on_action(cx.listener(|$s, $a: &$action, _, cx| {
                    if $s.drag.is_none() && $s.trimming.is_none() { $s.stop_typing(); $body; $s.dirty = true; cx.notify(); }
                })))*
            };
        }
        let stage =
            div()
                .size_full()
                .relative()
                .overflow_hidden()
                .bg(rgb(0x1c1c1c))
                .when(self.space_down, |d| {
                    d.cursor(if self.drag.is_some() {
                        CursorStyle::ClosedHand
                    } else {
                        CursorStyle::OpenHand
                    })
                })
                .on_mouse_down(MouseButton::Left, cx.listener(Self::down))
                .on_mouse_down(MouseButton::Middle, cx.listener(Self::down))
                .when(cfg!(target_os = "macos"), |d| {
                    #[cfg(target_os = "macos")]
                    return d.on_mouse_down(MouseButton::Right, cx.listener(Self::right_down));
                    #[cfg(not(target_os = "macos"))]
                    d
                })
                .on_mouse_move(cx.listener(Self::moved))
                .on_mouse_up(MouseButton::Left, cx.listener(Self::up))
                .on_mouse_up(MouseButton::Middle, cx.listener(Self::up))
                .on_mouse_up_out(MouseButton::Left, cx.listener(Self::up))
                .on_mouse_up_out(MouseButton::Middle, cx.listener(Self::up))
                .on_scroll(cx.listener(|s, e: &ScrollEvent, _, cx| {
                    if s.drag.is_some() || s.trimming.is_some() {
                        return;
                    }
                    let d = e.delta.pixel_delta(px(30.));
                    if let Some(crop_id) = s.cropping.clone()
                        && !e.modifiers.platform
                    {
                        let [cx_pt, cy_pt] = s.to_canvas(e.position);
                        let reach = 3. / s.zoom;
                        if let Some(l) = s.deck.layers.iter().find(|l| {
                            l.id == crop_id && l.visible && l.reaches(cx_pt, cy_pt, reach)
                        }) {
                            let next = (l.crop * (f32::from(d.y) * 0.006).exp()).clamp(1., 4.);
                            s.set(&crop_id, "crop", next);
                            s.dirty = true;
                            return cx.notify();
                        }
                    }
                    if e.modifiers.platform || e.modifiers.alt {
                        s.zoom_to(s.zoom * (f32::from(d.y) * 0.01).exp(), Some(e.position));
                        s.dirty = true;
                    } else {
                        s.pan[0] += f32::from(d.x);
                        s.pan[1] += f32::from(d.y);
                        s.fitted = false;
                    }
                    cx.notify();
                }))
                .on_pinch(cx.listener(|s, e: &PinchEvent, _, cx| {
                    if s.drag.is_none() && s.trimming.is_none() {
                        s.zoom_to(s.zoom * e.delta.exp(), Some(e.position));
                        s.dirty = true;
                        cx.notify();
                    }
                }))
                .child(self.canvas(cx));
        let context = if self.trimming.is_some() {
            "Trimming"
        } else if self.typing.is_some() {
            "Typing"
        } else {
            "Canvas"
        };
        let root = div()
            .size_full()
            .track_focus(&self.focus)
            .key_context(context)
            .bg(rgb(0x1c1c1c))
            .on_key_down(cx.listener(|s, e: &KeyDownEvent, _, cx| {
                if s.typing.is_none()
                    && s.trimming.is_none()
                    && e.keystroke.key == "space"
                    && !e.keystroke.modifiers.platform
                    && !e.keystroke.modifiers.control
                    && !e.keystroke.modifiers.alt
                {
                    s.space_down = true;
                    cx.notify();
                }
            }))
            .on_key_up(cx.listener(|s, e: &KeyUpEvent, _, cx| {
                if e.keystroke.key == "space" {
                    s.space_down = false;
                    cx.notify();
                }
            }));
        let root = commands!(root,
            Quit => "quit", CloseWindow => "close", OpenProject => "open",
            Save => "save", SaveCopy => "saveCopy",
            DuplicateProject => "duplicateProject", RenameProject => "renameProject",
            MoveProject => "moveProject", Revert => "versions", ImportPhoto => "import",
            ExportPng => "export", ExportSlide => "exportSlide", ShareCarousel => "share",
            Undo => "undo", Redo => "redo", Play => "play", Blend => "blend",
            DoubleExpose => "doubleExpose",
            AdjustCrop => "crop",
            ZoomIn => "zoomIn", ZoomOut => "zoomOut", Fit => "fit",
            PhonePreview => "phonePreview", FullScreenPreview => "fullScreenPreview",
            DeletePhoto => "delete", DuplicateLayer => "duplicate", ToggleLock => "lock",
            ToggleHide => "hide", GroupLayers => "group", UngroupLayers => "ungroup",
            AddText => "addText", AddSlide => "addSlide",
            DuplicateSlide => "duplicateSlide", BackgroundAll => "backgroundAll",
            DeleteSlide => "deleteSlide",
        );
        let root = root
            .when(self.can_trim_selected() && self.trimming.is_none(), |d| {
                d.on_action(cx.listener(|s, _: &TrimVideo, window, cx| {
                    s.command(&json!({"command": "beginTrim"}), window, cx)
                }))
            })
            .when(self.selection.len() == 1 && self.trimming.is_none(), |d| {
                d.on_action(cx.listener(|s, _: &RenameLayer, _, _| {
                    #[cfg(target_os = "macos")]
                    s.panels.show("rename");
                    let _ = s;
                }))
            })
            .when(self.text_selected() && self.trimming.is_none(), |d| {
                d.on_action(cx.listener(|s, _: &EditTextBox, window, cx| {
                    s.command(&json!({"command": "editText"}), window, cx)
                }))
            })
            .on_action(cx.listener(|s, _: &NextLayer, window, cx| {
                s.command(&json!({"command": "nextLayer", "value": 1}), window, cx)
            }))
            .on_action(cx.listener(|s, _: &PreviousLayer, window, cx| {
                s.command(&json!({"command": "nextLayer", "value": -1}), window, cx)
            }))
            .on_action(cx.listener(|s, a: &MoveSlide, window, cx| {
                s.command(&json!({"command": "moveSlide", "value": a.0}), window, cx)
            }))
            .on_action(cx.listener(|s, a: &Show, _, _| {
                if s.trimming.is_none() {
                    #[cfg(target_os = "macos")]
                    s.panels.show(a.0);
                    let _ = a;
                }
            }))
            .on_action(cx.listener(|s, _: &AddRect, window, cx| {
                s.command(&json!({"command": "addShape", "value": "rect"}), window, cx)
            }))
            .on_action(cx.listener(|s, _: &AddEllipse, window, cx| {
                s.command(
                    &json!({"command": "addShape", "value": "ellipse"}),
                    window,
                    cx,
                )
            }))
            .on_action(cx.listener(|s, _: &BringToFront, window, cx| {
                s.command(&json!({"command": "order", "value": "front"}), window, cx)
            }))
            .on_action(cx.listener(|s, _: &BringForward, window, cx| {
                s.command(&json!({"command": "order", "value": "forward"}), window, cx)
            }))
            .on_action(cx.listener(|s, _: &SendBackward, window, cx| {
                s.command(
                    &json!({"command": "order", "value": "backward"}),
                    window,
                    cx,
                )
            }))
            .on_action(cx.listener(|s, _: &SendToBack, window, cx| {
                s.command(&json!({"command": "order", "value": "back"}), window, cx)
            }))
            .on_action(cx.listener(|s, _: &ActualSize, window, cx| {
                s.command(&json!({"command": "zoom", "value": 1.0}), window, cx)
            }))
            .on_action(cx.listener(|s, a: &AlignAction, window, cx| {
                s.command(
                    &json!({"command": "align", "value": a.0, "toSlide": a.1}),
                    window,
                    cx,
                )
            }))
            .on_action(cx.listener(|s, a: &DistributeAction, window, cx| {
                s.command(&json!({"command": "distribute", "value": a.0}), window, cx)
            }))
            .on_action(cx.listener(|s, a: &ShapeAction, window, cx| {
                s.command(&json!({"command": "addShape", "value": a.0}), window, cx)
            }))
            .on_action(cx.listener(|s, a: &ApplyGridAction, window, cx| {
                s.command(
                    &json!({"command": "applyGrid", "template": a.0}),
                    window,
                    cx,
                )
            }))
            .on_action(cx.listener(|s, _: &SelectAll, window, cx| {
                if s.typing.is_some() {
                    s.select_text(cx);
                } else {
                    s.command(&json!({"command": "selectAll"}), window, cx);
                }
            }))
            .on_action(cx.listener(|s, _: &CopyLayer, window, cx| {
                if s.typing.is_some() {
                    s.copy_text(false, cx);
                } else {
                    s.command(&json!({"command": "copy"}), window, cx);
                }
            }))
            .on_action(cx.listener(|s, _: &CutLayer, window, cx| {
                if s.typing.is_some() {
                    s.copy_text(true, cx);
                } else {
                    s.command(&json!({"command": "cut"}), window, cx);
                }
            }))
            .on_action(cx.listener(|s, _: &PasteLayer, window, cx| {
                if s.typing.is_some() {
                    s.paste_text(cx);
                } else {
                    s.command(&json!({"command": "paste"}), window, cx);
                }
            }));
        let root = edits!(root,
            Next => |s, _a| s.go(s.active + 1),
            Previous => |s, _a| s.go(s.active.saturating_sub(1)),
            GoToSlide => |s, a| s.go(a.0),
            Deselect => |s, _a| {
                if s.cropping.is_some() {
                    s.stop_crop();
                } else {
                    s.select_parent();
                }
            },
            RotateLeft => |s, _a| s.rotate_selection(-15.),
            RotateRight => |s, _a| s.rotate_selection(15.),
            CropIn => |s, _a| s.edit(|l| l.crop = (l.crop + 0.1).min(20.)),
            CropOut => |s, _a| s.edit(|l| l.crop = (l.crop - 0.1).max(1.)),
            Nudge => |s, a| if s.selection.len() > 1 {
                s.move_selection(a.0 as f32, a.1 as f32, "nudge");
            } else {
                match s.selection() {
                    Some(i) if !s.deck.layers[i].locked => {
                        let width = s.deck.w as f32;
                        let l = &s.deck.layers[i];
                        let (id, x, y) = (l.id.clone(), l.x - l.slide as f32 * width, l.y);
                        if a.0 != 0 { s.set(&id, "x", x + a.0 as f32); }
                        if a.1 != 0 { s.set(&id, "y", y + a.1 as f32); }
                    }
                    None if a.0 != 0 => s.go(s.active.saturating_add_signed(a.0.signum() as isize)),
                    _ => {}
                }
            },
        );
        let root = root
            .on_action(cx.listener(|s, _: &EditText, _, cx| {
                if s.drag.is_some() || s.trimming.is_some() {
                    return;
                }
                if s.cropping.is_some() {
                    s.stop_crop();
                    s.dirty = true;
                    return cx.notify();
                }
                if s.selection.len() == 1
                    && let Some(id) = s.selected.clone()
                    && let Some(l) = s.deck.layers.iter().find(|l| l.id == id)
                {
                    if l.kind == scene::Kind::Text {
                        s.start_typing(&id, None, cx);
                    } else if l.kind.media()
                        && (!l.path.as_os_str().is_empty() || l.asset_id().is_some())
                    {
                        s.begin_crop(&id);
                        s.dirty = true;
                        cx.notify();
                    } else if l.kind.media() {
                        // Clicking a photo in the library fills the empty frame.
                        #[cfg(target_os = "macos")]
                        s.panels.show("media");
                    }
                }
            }))
            .on_action(cx.listener(|s, _: &StopTyping, _, cx| {
                s.stop_typing();
                cx.notify();
            }))
            .on_action(cx.listener(|s, a: &Caret, _, cx| s.move_caret(a.0, a.1, cx)))
            .on_action(cx.listener(|s, a: &Erase, _, cx| s.erase(a.0, cx)))
            .on_action(cx.listener(|s, _: &NewLine, _, cx| s.new_line(cx)))
            .on_action(cx.listener(|s, _: &SelectText, _, cx| s.select_text(cx)))
            .on_action(cx.listener(|s, _: &CutText, _, cx| s.copy_text(true, cx)))
            .on_action(cx.listener(|s, _: &CopyText, _, cx| s.copy_text(false, cx)))
            .on_action(cx.listener(|s, _: &PasteText, _, cx| s.paste_text(cx)));
        #[cfg(target_os = "macos")]
        return root.child(stage);
        #[cfg(not(target_os = "macos"))]
        {
            let layer = self.selection().map(|i| &self.deck.layers[i]);
            let inspector = chrome::inspector(
                layer.map(|l| l.name.clone()),
                layer.map_or(0., |l| l.angle),
                layer.map_or(1., |l| l.crop),
            );
            let tiles = self
                .deck
                .slides
                .iter()
                .map(|s| div().size_full().bg(rgb(s.color)))
                .collect();
            root.flex()
                .flex_col()
                .gap_2()
                .child(chrome::toolbar(self.deck.name.clone(), self.zoom))
                .child(
                    div()
                        .flex()
                        .flex_1()
                        .min_h_0()
                        .child(div().flex_1().h_full().child(stage))
                        .child(inspector),
                )
                .child(
                    div()
                        .px_3()
                        .text_size(px(12.))
                        .text_color(rgb(0xc2bbd7))
                        .child(format!(
                            "{}  ·  Session only. Export before closing.",
                            self.message
                        )),
                )
                .child(chrome::strip(self.active, tiles))
        }
    }
}

fn check(args: &[PathBuf]) -> anyhow::Result<()> {
    let start = Instant::now();
    let path = args
        .first()
        .ok_or_else(|| anyhow::anyhow!("Use --check PROJECT [OUTPUT]"))?;
    let mut deck = Deck::open(path)?;
    println!(
        "{} slides, {} layers, {} media items, {} layers skipped, {} effects omitted, opened in {:?}",
        deck.slides.len(),
        deck.layers.len(),
        deck.media.len(),
        deck.skipped,
        deck.effects,
        start.elapsed()
    );
    if std::env::var_os("SCRL_VERIFY_MEDIA").is_some() {
        gesture::verify(&deck)?;
    }
    #[cfg(target_os = "macos")]
    if std::env::var_os("SCRL_VERIFY_MATCHES").is_some() {
        blends::verify(&deck);
    }
    #[cfg(target_os = "macos")]
    if let Some(copy) = std::env::var_os("SCRL_SAVE_BLENDS") {
        blends::sample(&mut deck);
        save::save_copy(&deck, std::path::Path::new(&copy))?;
        println!("Saved a copy with changed blends");
    }
    // Edits, saves a copy, then exports, so the Mac app can draw the copy and compare.
    if let Some(copy) = std::env::var_os("SCRL_SAVE_EDITED") {
        edit::sample(&mut deck);
        save::save_copy(&deck, std::path::Path::new(&copy))?;
        println!("Saved an edited copy");
    }
    // Changes the canvas format in a copy, saves over that, then exports what was saved.
    if let Some(copy) = std::env::var_os("SCRL_SAVE_FORMAT") {
        let copy = std::path::Path::new(&copy);
        let to = |name: &str, w, h| scene::Format {
            name: name.into(),
            w,
            h,
        };
        deck.set_format(to("Pinterest", 1000, 1500));
        save::save_copy(&deck, copy)?;
        deck = Deck::open(copy)?;
        anyhow::ensure!((deck.w, deck.h) == (1000, 1500), "The copy kept its format");
        deck.set_format(to("IG Story / Reels", 1080, 1920));
        let stamp = deck.opened_stamp.clone();
        let stamp = stamp.ok_or_else(|| anyhow::anyhow!("Nothing to save over"))?;
        save::save_over(&deck, &stamp, 0., &Default::default(), None)?;
        deck = Deck::open(copy)?;
        anyhow::ensure!(deck.format == "IG Story / Reels", "Saving kept the format");
        println!("Saved a copy with another format");
    }
    // The same edits, saved over the project. Only for copies.
    if std::env::var_os("SCRL_SAVE_OVER").is_some() {
        edit::sample(&mut deck);
        let stamp = deck.opened_stamp.clone();
        let stamp = stamp.ok_or_else(|| anyhow::anyhow!("Nothing to save over"))?;
        let start = Instant::now();
        save::save_over(&deck, &stamp, 0., &Default::default(), None)?;
        println!("Saved over the project in {:?}", start.elapsed());
        deck = Deck::open(path)?;
    }
    if let Some(out) = args.get(1) {
        let start = Instant::now();
        deck.export(out)?;
        println!("Exported in {:?}", start.elapsed());
    }
    Ok(())
}

/// Keys for text being typed. They come after the rest, and so win over them.
fn typing_keys() -> Vec<KeyBinding> {
    use Motion::*;
    let on = Some("Typing");
    let mut keys = vec![
        KeyBinding::new("enter", NewLine, on),
        KeyBinding::new("shift-enter", NewLine, on),
        KeyBinding::new("cmd-enter", StopTyping, on),
        KeyBinding::new("escape", StopTyping, on),
        KeyBinding::new("cmd-a", SelectText, on),
        KeyBinding::new("cmd-x", CutText, on),
        KeyBinding::new("cmd-c", CopyText, on),
        KeyBinding::new("cmd-v", PasteText, on),
    ];
    for (key, motion) in [
        ("left", Left),
        ("right", Right),
        ("alt-left", WordLeft),
        ("alt-right", WordRight),
        ("cmd-left", LineStart),
        ("cmd-right", LineEnd),
        ("up", Up),
        ("down", Down),
        ("cmd-up", Start),
        ("cmd-down", End),
        ("home", LineStart),
        ("end", LineEnd),
        ("ctrl-a", LineStart),
        ("ctrl-e", LineEnd),
    ] {
        keys.push(KeyBinding::new(key, Caret(motion, false), on));
        keys.push(KeyBinding::new(
            format!("shift-{key}").leak(),
            Caret(motion, true),
            on,
        ));
    }
    for (key, motion) in [
        ("backspace", Left),
        ("shift-backspace", Left),
        ("delete", Right),
        ("alt-backspace", WordLeft),
        ("alt-delete", WordRight),
        ("cmd-backspace", LineStart),
    ] {
        keys.push(KeyBinding::new(key, Erase(motion), on));
    }
    keys
}

/// Opens the editor window, with a project or blank. `ready` runs before it first draws.
fn open_editor(
    deck: Option<Deck>,
    cx: &mut App,
    ready: impl FnOnce(&mut Studio, &mut Window, &mut Context<Studio>) + 'static,
) {
    let mut bounds = Bounds::centered(None, size(px(1440.), px(920.)), cx);
    // Each window is a step down and right of the one before, while there's room.
    let before = welcome::editors(cx)
        .last()
        .and_then(|w| w.update(cx, |_, window, _| window.bounds().origin).ok());
    if let (Some(before), Some(display)) = (before, cx.primary_display()) {
        let next = Bounds::new(before + point(px(26.), px(26.)), bounds.size);
        if next.is_contained_within(&display.bounds()) {
            bounds = next;
        }
    }
    cx.open_window(
        WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(bounds)),
            window_min_size: Some(size(px(960.), px(620.))),
            titlebar: Some(TitlebarOptions {
                title: Some("Open-SCRL".into()),
                appears_transparent: cfg!(target_os = "macos"),
                ..Default::default()
            }),
            ..Default::default()
        },
        move |window, cx| {
            cx.new(|cx| {
                let focus = cx.focus_handle();
                focus.focus(window, cx);
                let initial_viewport = Bounds::new(Point::default(), window.viewport_size());
                let mut s = Studio {
                    prefs: Prefs::default(),
                    frames: Frames::default(),
                    #[cfg(target_os = "macos")]
                    panels: Default::default(),
                    dirty: true,
                    deck: Deck::new(),
                    revision: 0,
                    active: 0,
                    selected: None,
                    selection: vec![],
                    space_down: false,
                    zoom: 0.5,
                    pan: [0.; 2],
                    viewport: Rc::new(Cell::new(initial_viewport)),
                    insets: if cfg!(target_os = "macos") {
                        [276., 52., 296., 114.]
                    } else {
                        [0.; 4]
                    },
                    fitted: true,
                    drag: None,
                    typing: None,
                    cropping: None,
                    trimming: None,
                    drop_target: None,
                    past: vec![],
                    future: vec![],
                    save: save::SaveState::default(),
                    last_set: None,
                    joined: Default::default(),
                    matching: vec![],
                    match_job: 0,
                    links: links::Links::default(),
                    focus,
                    message: String::new(),
                    busy: false,
                };
                let entity = cx.weak_entity();
                window.on_window_should_close(cx, move |window, cx| {
                    let close = entity.update(cx, |s: &mut Studio, cx| s.request_close(window, cx));
                    close.unwrap_or(true)
                });
                // A drive may be back, an original put back, or Photos access granted.
                cx.observe_window_activation(window, |s: &mut Studio, window, cx| {
                    if window.is_window_active() {
                        s.follow_project(cx);
                        s.check_links(window, cx);
                    }
                })
                .detach();
                #[cfg(target_os = "macos")]
                panels::attach(&mut s, window, cx);
                if let Some(deck) = deck {
                    s.show(deck, window);
                }
                ready(&mut s, window, cx);
                s
            })
        },
    )
    .detach_and_log_err(cx);
}

fn main() -> anyhow::Result<()> {
    let mut args = std::env::args_os()
        .skip(1)
        .map(PathBuf::from)
        .collect::<Vec<_>>();
    if args.first().is_some_and(|s| s.as_os_str() == "--check") {
        return check(&args[1..]);
    }
    let script = gesture::Script::parse(&mut args)?;
    // Start reading an opened project immediately so Deck::open, Metal/CI warm-up and Slide 1
    // decoding run in parallel with NSApplication and window setup.
    let preload = args
        .first()
        .filter(|a| a.is_dir() && a.join("project.json").is_file())
        .cloned()
        .map(|path| {
            let (tx, rx) = std::sync::mpsc::sync_channel(1);
            std::thread::spawn(move || {
                let _ = tx.send(Deck::open(&path));
            });
            rx
        });
    if script.is_some() {
        // Scripted runs aren't projects the user opened.
        // SAFETY: Nothing else reads the environment yet: no other thread uses it.
        unsafe { std::env::set_var("SCRL_RECENTS", "") };
        autosave::turn_off();
    }
    let app = gpui_platform::application();
    let (tx, rx) = async_channel::unbounded();
    welcome::connect(tx.clone());
    let opened = tx.clone();
    app.on_open_urls(move |urls| {
        let mut files = vec![];
        for url in urls {
            if let Ok(url) = url::Url::parse(&url)
                && let Ok(path) = url.to_file_path()
            {
                if path.join("project.json").is_file() {
                    tx.try_send(welcome::Choice::Open(path)).ok();
                } else {
                    files.push(path);
                }
            }
        }
        // Photos and videos opened with the app start a new carousel.
        if !files.is_empty() {
            welcome::start_with(&files);
        }
    });
    app.on_reopen(|cx| {
        if cx.windows().is_empty() {
            welcome::show(cx);
        }
    });
    app.run(move |cx| {
        cx.set_global(welcome::Choices(opened));
        cx.on_action(|_: &Quit, cx| {
            save::quit(cx);
        });
        cx.on_action(|_: &NewProject, cx| welcome::show(cx));
        cx.on_action(|_: &Welcome, cx| welcome::show(cx));
        // The editor handles these itself while it's in front.
        cx.on_action(|_: &OpenProject, cx| welcome::browse(cx));
        cx.on_action(|_: &CloseWindow, _| welcome::close());
        cx.on_action(|_: &Settings, _| welcome::settings());
        cx.on_action(|_: &Shortcuts, _| welcome::shortcuts());
        cx.on_action(|a: &System, _| welcome::system(a.0));
        cx.bind_keys([
            KeyBinding::new("t", AddText, CANVAS),
            KeyBinding::new("r", AddRect, CANVAS),
            KeyBinding::new("o", AddEllipse, CANVAS),
            KeyBinding::new("cmd-b", Blend, None),
            KeyBinding::new("alt-cmd-b", DoubleExpose, None),
            KeyBinding::new("cmd-q", Quit, None),
            KeyBinding::new("cmd-w", CloseWindow, None),
            KeyBinding::new("cmd-s", Save, None),
            KeyBinding::new("cmd-shift-s", SaveCopy, None),
            KeyBinding::new("cmd-shift-e", ExportPng, None),
            KeyBinding::new("alt-cmd-shift-e", ExportSlide, None),
            KeyBinding::new("cmd-o", OpenProject, None),
            KeyBinding::new("cmd-n", NewProject, None),
            KeyBinding::new("cmd-shift-1", Welcome, None),
            KeyBinding::new("cmd-shift-i", ImportPhoto, None),
            KeyBinding::new("cmd-z", Undo, None),
            KeyBinding::new("cmd-shift-z", Redo, None),
            KeyBinding::new("cmd-d", DuplicateLayer, None),
            KeyBinding::new("cmd-g", GroupLayers, None),
            KeyBinding::new("cmd-shift-g", UngroupLayers, None),
            KeyBinding::new("cmd-c", CopyLayer, CANVAS),
            KeyBinding::new("cmd-x", CutLayer, CANVAS),
            KeyBinding::new("cmd-v", PasteLayer, CANVAS),
            KeyBinding::new("cmd-a", SelectAll, CANVAS),
            KeyBinding::new("cmd-shift-l", ToggleLock, None),
            KeyBinding::new("cmd-shift-h", ToggleHide, None),
            KeyBinding::new("cmd-]", BringForward, None),
            KeyBinding::new("cmd-[", SendBackward, None),
            KeyBinding::new("alt-cmd-]", BringToFront, None),
            KeyBinding::new("alt-cmd-[", SendToBack, None),
            KeyBinding::new("backspace", DeletePhoto, CANVAS),
            KeyBinding::new("delete", DeletePhoto, CANVAS),
            KeyBinding::new("escape", Deselect, CANVAS),
            KeyBinding::new("left", Nudge(-1, 0), CANVAS),
            KeyBinding::new("right", Nudge(1, 0), CANVAS),
            KeyBinding::new("up", Nudge(0, -1), CANVAS),
            KeyBinding::new("down", Nudge(0, 1), CANVAS),
            KeyBinding::new("shift-left", Nudge(-10, 0), CANVAS),
            KeyBinding::new("shift-right", Nudge(10, 0), CANVAS),
            KeyBinding::new("shift-up", Nudge(0, -10), CANVAS),
            KeyBinding::new("shift-down", Nudge(0, 10), CANVAS),
            KeyBinding::new("alt-cmd-left", Previous, None),
            KeyBinding::new("alt-cmd-right", Next, None),
            KeyBinding::new("cmd-9", Fit, None),
            KeyBinding::new("cmd-0", ActualSize, None),
            KeyBinding::new("cmd-=", ZoomIn, None),
            KeyBinding::new("cmd--", ZoomOut, None),
            KeyBinding::new("alt-cmd-p", PhonePreview, None),
            KeyBinding::new("alt-cmd-shift-p", FullScreenPreview, None),
            KeyBinding::new("cmd-shift-n", AddSlide, None),
            KeyBinding::new("cmd-shift-d", DuplicateSlide, None),
            KeyBinding::new("enter", EditText, CANVAS),
            KeyBinding::new("tab", NextLayer, CANVAS),
            KeyBinding::new("shift-tab", PreviousLayer, CANVAS),
            KeyBinding::new("ctrl-alt-cmd-left", MoveSlide(-1), None),
            KeyBinding::new("ctrl-alt-cmd-right", MoveSlide(1), None),
            KeyBinding::new("cmd-k", Show("palette"), None),
            KeyBinding::new("cmd-1", Show("media"), None),
            KeyBinding::new("cmd-2", Show("grids"), None),
            KeyBinding::new("cmd-3", Show("text"), None),
            KeyBinding::new("cmd-4", Show("shapes"), None),
            KeyBinding::new("cmd-5", Show("background"), None),
            KeyBinding::new("alt-cmd-i", Show("inspector"), None),
            KeyBinding::new("alt-cmd-l", Show("layers"), None),
            KeyBinding::new("cmd-,", Settings, None),
            KeyBinding::new("cmd-/", Shortcuts, None),
            KeyBinding::new("cmd-h", System("hide"), None),
            KeyBinding::new("alt-cmd-h", System("hideOthers"), None),
            KeyBinding::new("cmd-m", System("minimize"), None),
            KeyBinding::new("ctrl-cmd-f", System("fullScreen"), None),
            // Single keys come after the ones above, which menus show.
            KeyBinding::new("p", PhonePreview, CANVAS),
            KeyBinding::new("shift-p", PhonePreview, CANVAS),
            KeyBinding::new("shift-t", AddText, CANVAS),
            KeyBinding::new("shift-r", AddRect, CANVAS),
            KeyBinding::new("shift-o", AddEllipse, CANVAS),
            KeyBinding::new("]", BringForward, CANVAS),
            KeyBinding::new("[", SendBackward, CANVAS),
            KeyBinding::new("}", BringToFront, CANVAS),
            KeyBinding::new("{", SendToBack, CANVAS),
            KeyBinding::new("=", ZoomIn, CANVAS),
            KeyBinding::new("+", ZoomIn, CANVAS),
            KeyBinding::new("-", ZoomOut, CANVAS),
            KeyBinding::new("_", ZoomOut, CANVAS),
            KeyBinding::new("!", Fit, CANVAS),
            KeyBinding::new(")", ActualSize, CANVAS),
        ]);
        cx.bind_keys(typing_keys());
        cx.set_menus([
            Menu::new("Open-SCRL").items([
                MenuItem::action("About Open-SCRL", System("about")),
                MenuItem::action("Check for Updates…", System("checkForUpdates")),
                MenuItem::Separator,
                MenuItem::action("Settings…", Settings),
                MenuItem::Separator,
                MenuItem::action("Hide Open-SCRL", System("hide")),
                MenuItem::action("Hide Others", System("hideOthers")),
                MenuItem::action("Show All", System("showAll")),
                MenuItem::Separator,
                MenuItem::action("Quit Open-SCRL", Quit),
            ]),
            Menu::new("File").items([
                MenuItem::action("New Project…", NewProject),
                MenuItem::action("Open…", OpenProject),
                // Filled when it opens.
                MenuItem::Submenu(Menu::new("Open Recent")),
                MenuItem::action("Save", Save),
                MenuItem::action("Save a Copy…", SaveCopy),
                MenuItem::action("Duplicate", DuplicateProject),
                MenuItem::action("Rename…", RenameProject),
                MenuItem::action("Move To…", MoveProject),
                MenuItem::action("Revert To…", Revert),
                MenuItem::action("Close", CloseWindow),
                MenuItem::action("Import Media…", ImportPhoto),
                MenuItem::action("Export Carousel…", ExportPng),
                MenuItem::action("Export Slide…", ExportSlide),
                MenuItem::action("Share Carousel…", ShareCarousel),
            ]),
            Menu::new("Edit").items([
                MenuItem::action("Undo", Undo),
                MenuItem::action("Redo", Redo),
                MenuItem::Separator,
                // The system's own actions, so a text field being edited gets them first.
                MenuItem::os_action("Cut", CutLayer, OsAction::Cut),
                MenuItem::os_action("Copy", CopyLayer, OsAction::Copy),
                MenuItem::os_action("Paste", PasteLayer, OsAction::Paste),
                MenuItem::action("Duplicate", DuplicateLayer),
                MenuItem::action("Delete", DeletePhoto),
                MenuItem::Separator,
                MenuItem::os_action("Select All", SelectAll, OsAction::SelectAll),
            ]),
            Menu::new("Insert").items([
                MenuItem::action("Text Box", AddText),
                MenuItem::Submenu(Menu::new("Shape").items([
                    MenuItem::action("Rectangle", AddRect),
                    MenuItem::action("Ellipse", AddEllipse),
                    MenuItem::action("Rounded", ShapeAction("rounded")),
                    MenuItem::action("Circle", ShapeAction("circle")),
                    MenuItem::action("Banner", ShapeAction("banner")),
                    MenuItem::action("Divider", ShapeAction("divider")),
                ])),
                MenuItem::Submenu(
                    Menu::new("Photo Grid").items(
                        grids::ALL_TEMPLATES
                            .iter()
                            .map(|t| MenuItem::action(t.name, ApplyGridAction(t.id)))
                            .collect::<Vec<_>>(),
                    ),
                ),
                MenuItem::Separator,
                MenuItem::action("Media…", ImportPhoto),
            ]),
            Menu::new("Slide").items([
                MenuItem::action("New Slide", AddSlide),
                MenuItem::action("Duplicate Slide", DuplicateSlide),
                MenuItem::action("Delete Slide", DeleteSlide),
                MenuItem::Separator,
                MenuItem::action("Previous Slide", Previous),
                MenuItem::action("Next Slide", Next),
                MenuItem::action("Move Slide Left", MoveSlide(-1)),
                MenuItem::action("Move Slide Right", MoveSlide(1)),
                MenuItem::Separator,
                MenuItem::action("Apply Background to All Slides", BackgroundAll),
            ]),
            Menu::new("Arrange").items([
                MenuItem::action("Group", GroupLayers),
                MenuItem::action("Ungroup", UngroupLayers),
                MenuItem::Separator,
                MenuItem::action("Bring to Front", BringToFront),
                MenuItem::action("Bring Forward", BringForward),
                MenuItem::action("Send Backward", SendBackward),
                MenuItem::action("Send to Back", SendToBack),
                MenuItem::Separator,
                MenuItem::Submenu(Menu::new("Align").items([
                    MenuItem::action("Left Edges", AlignAction("left", false)),
                    MenuItem::action("Centers", AlignAction("center", false)),
                    MenuItem::action("Right Edges", AlignAction("right", false)),
                    MenuItem::Separator,
                    MenuItem::action("Top Edges", AlignAction("top", false)),
                    MenuItem::action("Middles", AlignAction("middle", false)),
                    MenuItem::action("Bottom Edges", AlignAction("bottom", false)),
                ])),
                MenuItem::Submenu(Menu::new("Align to Slide").items([
                    MenuItem::action("Left", AlignAction("left", true)),
                    MenuItem::action("Center", AlignAction("center", true)),
                    MenuItem::action("Right", AlignAction("right", true)),
                    MenuItem::Separator,
                    MenuItem::action("Top", AlignAction("top", true)),
                    MenuItem::action("Middle", AlignAction("middle", true)),
                    MenuItem::action("Bottom", AlignAction("bottom", true)),
                ])),
                MenuItem::Submenu(Menu::new("Distribute").items([
                    MenuItem::action("Horizontally", DistributeAction("horizontal")),
                    MenuItem::action("Vertically", DistributeAction("vertical")),
                ])),
                MenuItem::Separator,
                MenuItem::action("Lock or Unlock", ToggleLock),
                MenuItem::action("Hide or Show", ToggleHide),
                MenuItem::Separator,
                MenuItem::action("Edit Text", EditTextBox),
                MenuItem::action("Rename Layer", RenameLayer),
                MenuItem::action("Adjust Crop", AdjustCrop),
                MenuItem::action("Trim Video…", TrimVideo),
                MenuItem::action("Blend Photos", Blend),
                MenuItem::action("Double Exposure", DoubleExpose),
                MenuItem::action("Rotate Left", RotateLeft),
                MenuItem::action("Rotate Right", RotateRight),
                MenuItem::action("Crop In", CropIn),
                MenuItem::action("Crop Out", CropOut),
            ]),
            Menu::new("View").items([
                MenuItem::action("Command Palette…", Show("palette")),
                MenuItem::Separator,
                MenuItem::action("Zoom In", ZoomIn),
                MenuItem::action("Zoom Out", ZoomOut),
                MenuItem::action("Actual Size", ActualSize),
                MenuItem::action("Zoom to Fit", Fit),
                MenuItem::action("Phone Preview", PhonePreview),
                MenuItem::action("Full-Screen Preview", FullScreenPreview),
                MenuItem::action("Play or Pause", Play),
                MenuItem::Separator,
                MenuItem::action("Show Media", Show("media")),
                MenuItem::action("Show Grids", Show("grids")),
                MenuItem::action("Show Text", Show("text")),
                MenuItem::action("Show Shapes", Show("shapes")),
                MenuItem::action("Show Background", Show("background")),
                MenuItem::Separator,
                MenuItem::action("Show or Hide Inspector", Show("inspector")),
                MenuItem::action("Show Layers", Show("layers")),
                MenuItem::Separator,
                MenuItem::action("Enter or Exit Full Screen", System("fullScreen")),
            ]),
            Menu::new("Window").items([
                MenuItem::action("Minimize", System("minimize")),
                MenuItem::action("Zoom", System("zoom")),
                MenuItem::Separator,
                MenuItem::action("Bring All to Front", System("front")),
            ]),
            Menu::new("Help").items([
                MenuItem::action("Keyboard Shortcuts", Shortcuts),
                MenuItem::action("Welcome to Open-SCRL", Welcome),
                MenuItem::Separator,
                MenuItem::action("Third-Party Licenses", System("licenses")),
            ]),
        ]);
        welcome::recent_menu();
        cx.on_window_closed(|cx, _| {
            if cx.windows().is_empty() {
                // Like Xcode and Keynote: closing the last project brings back the welcome window.
                if cfg!(target_os = "macos") {
                    welcome::show(cx);
                } else {
                    cx.quit();
                }
            }
        })
        .detach();
        let allow_updates = script.is_none();
        let recovered = autosave::recover(cx);
        if recovered == 0 && args.is_empty() && preload.is_none() && script.is_none() {
            // Finder may have opened the app with a project, which is then waiting in `rx`.
            if rx.is_empty() {
                welcome::show(cx);
            }
        } else if !args.is_empty() || preload.is_some() {
            open_editor(None, cx, move |s, window, cx| {
                if let Some(rx) = preload {
                    match rx.try_recv() {
                        Ok(Ok(deck)) => s.show(deck, window),
                        Ok(Err(e)) => s.say(format!("{e:#}")),
                        Err(std::sync::mpsc::TryRecvError::Empty) => {
                            s.busy = true;
                            s.say("Opening project…");
                            let job = cx.background_spawn(async move {
                                rx.recv().unwrap_or_else(|_| {
                                    Err(anyhow::anyhow!("Cannot read this project"))
                                })
                            });
                            cx.spawn_in(window, async move |this, cx| {
                                let result = job.await;
                                this.update_in(cx, |s: &mut Studio, window, cx| {
                                    s.busy = false;
                                    match result {
                                        Ok(deck) => s.show(deck, window),
                                        Err(e) => s.say(format!("{e:#}")),
                                    }
                                    cx.notify();
                                })
                                .ok();
                            })
                            .detach();
                        }
                        Err(std::sync::mpsc::TryRecvError::Disconnected) => {
                            s.say("Cannot read this project");
                        }
                    }
                } else {
                    let project = args.first().is_some_and(|a| a.is_dir());
                    s.load(args, project, window, cx);
                }
                if let Some(script) = script {
                    gesture::run(script, cx.entity(), window, cx);
                }
            });
        }
        welcome::listen(rx, cx);
        if allow_updates {
            welcome::start_updater();
        }
        cx.activate(true);
    });
    Ok(())
}
