//! Canvas gestures. Handles, modifiers and snapping follow the Mac app's canvas.
use crate::{
    Studio, blends, edit,
    scene::{Deck, Kind, Layer},
    text::{self, Sizing},
};
use gpui::{
    Context, Modifiers, MouseButton, MouseDownEvent, MouseMoveEvent, MouseUpEvent, Pixels, Point,
    Window,
};
use serde_json::Value;
use std::collections::HashSet;

/// A guide or equal gap to show, from one slide point to another.
pub type Line = [f64; 4];

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Handle {
    /// The side or corner it moves: -1, 0 or 1 on each axis.
    Resize(i8, i8),
    Rotate,
}
enum Gesture {
    Pan([f32; 2]),
    /// Rubber-band selection dragged from empty canvas.
    Marquee {
        start: [f32; 2],
        slide: usize,
        base: Vec<String>,
        rect: Option<[f32; 4]>,
    },
    /// Pressed, and not yet moved far enough to count as a drag. Letting go of text that was
    /// already selected starts typing in it; letting go inside a multi-selection narrows to it.
    Pending {
        id: String,
        opens: bool,
        narrow: bool,
    },
    /// Selecting text in the box being typed in.
    Text,
    /// Panning a photo or video inside its frame in crop mode.
    Crop {
        index: usize,
        start: [f32; 2],
        media_size: [f32; 2],
    },
    Move,
    Handle(Handle),
    GroupMove {
        slide: usize,
        union: [f32; 4],
        bases: Vec<(usize, Layer)>,
    },
    GroupResize {
        slide: usize,
        from: [f32; 4],
        handle: (i8, i8),
        bases: Vec<(usize, Layer)>,
    },
    GroupRotate {
        center: [f32; 2],
        start_angle: f32,
        bases: Vec<(usize, Layer)>,
    },
}
pub struct Drag {
    start: Point<Pixels>,
    pub before: Deck,
    gesture: Gesture,
    /// Snap lines in view, on the layer's slide.
    pub lines: Vec<Line>,
}
impl Drag {
    pub fn moving(&self) -> bool {
        matches!(self.gesture, Gesture::Move | Gesture::GroupMove { .. })
    }
    /// Whether it is changing a layer, rather than the view.
    pub fn edits(&self) -> bool {
        matches!(
            self.gesture,
            Gesture::Move
                | Gesture::Handle(_)
                | Gesture::Crop { .. }
                | Gesture::GroupMove { .. }
                | Gesture::GroupResize { .. }
                | Gesture::GroupRotate { .. }
        )
    }
    pub fn resizing(&self) -> bool {
        matches!(
            self.gesture,
            Gesture::Handle(Handle::Resize(..)) | Gesture::GroupResize { .. }
        )
    }
    pub fn marquee(&self) -> Option<[f32; 4]> {
        match self.gesture {
            Gesture::Marquee { rect, .. } => rect,
            _ => None,
        }
    }
    fn selects(&self) -> bool {
        matches!(self.gesture, Gesture::Text)
    }
}

/// The parts of the slide seams a box crosses, as x, top and bottom.
pub fn crossed_seams([x, y, w, h]: [f32; 4], deck: &Deck) -> Vec<[f32; 3]> {
    let (top, bottom) = (y.max(0.), (y + h).min(deck.h as f32));
    if top >= bottom {
        return vec![];
    }
    (1..deck.slides.len())
        .map(|i| i as f32 * deck.w as f32)
        .filter(|seam| x < *seam && x + w > *seam)
        .map(|seam| [seam, top, bottom])
        .collect()
}

/// Turns a point around a box's center from its own axes to the canvas, or back.
fn turn_rect([rx, ry, rw, rh]: [f32; 4], angle: f32, [x, y]: [f32; 2], back: bool) -> [f32; 2] {
    if angle % 360. == 0. {
        return [x, y];
    }
    let (s, c) = angle.to_radians().sin_cos();
    let s = if back { -s } else { s };
    let (cx, cy) = (rx + rw / 2., ry + rh / 2.);
    let (x, y) = (x - cx, y - cy);
    [cx + x * c - y * s, cy + x * s + y * c]
}

/// Turns a point around the layer's center from its own axes to the canvas, or back.
pub fn turn(l: &Layer, p: [f32; 2], back: bool) -> [f32; 2] {
    turn_rect([l.x, l.y, l.w, l.h], l.angle, p, back)
}

/// Where a layer's handles sit on the canvas.
pub fn handles(l: &Layer, zoom: f32) -> Vec<(Handle, [f32; 2])> {
    let mut out = vec![];
    // A text box's height follows its text. Its sides set where the text wraps, so they stay
    // within reach on a single line.
    let text = l.kind == Kind::Text && l.data["autoFit"] != true;
    let low = if text { 24. } else { 36. };
    for dy in [-1i8, 0, 1] {
        for dx in [-1i8, 0, 1] {
            // Small layers have no room for handles on their sides.
            if (dx == 0 && (dy == 0 || text || l.w * zoom < 36.)) || (dy == 0 && l.h * zoom < low) {
                continue;
            }
            let at = [
                l.x + l.w * f32::from(dx + 1) / 2.,
                l.y + l.h * f32::from(dy + 1) / 2.,
            ];
            out.push((Handle::Resize(dx, dy), turn(l, at, false)));
        }
    }
    let top = [l.x + l.w / 2., l.y - 24. / zoom];
    out.push((Handle::Rotate, turn(l, top, false)));
    out
}

/// Handles around a multi-layer selection's axis-aligned box: corners, sides and top rotate.
pub fn selection_handles(b: [f32; 4], zoom: f32) -> Vec<(Handle, [f32; 2])> {
    let mut out = vec![];
    for dy in [-1i8, 0, 1] {
        for dx in [-1i8, 0, 1] {
            if (dx == 0 && (dy == 0 || b[2] * zoom < 36.)) || (dy == 0 && b[3] * zoom < 36.) {
                continue;
            }
            out.push((
                Handle::Resize(dx, dy),
                [
                    b[0] + b[2] * f32::from(dx + 1) / 2.,
                    b[1] + b[3] * f32::from(dy + 1) / 2.,
                ],
            ));
        }
    }
    out.push((Handle::Rotate, [b[0] + b[2] / 2., b[1] - 24. / zoom]));
    out
}

/// Resizes a rect rotated by `angle` with a handle dragged to a canvas point. Corners keep the
/// proportions unless Shift is down, and Option resizes from the center.
fn resize_rect(
    old: [f32; 4],
    angle: f32,
    (hx, hy): (i8, i8),
    to: [f32; 2],
    m: Modifiers,
    mut snap: impl FnMut(f32, f32, bool, [f32; 2]) -> Option<f32>,
) -> [f32; 4] {
    let [ox, oy, w, h] = old;
    let [px, py] = turn_rect(old, angle, to, true);
    let (px, py) = (px - ox, py - oy);
    let keep = hx != 0 && hy != 0 && !m.shift;
    let (mut left, mut right, mut top, mut bottom) = (0., w, 0., h);
    match hx {
        1 => right = px,
        -1 => left = px,
        _ => {}
    }
    match hy {
        1 => bottom = py,
        -1 => top = py,
        _ => {}
    }
    if m.alt {
        if hx != 0 {
            let half = (px - w / 2.).abs();
            (left, right) = (w / 2. - half, w / 2. + half);
        }
        if hy != 0 {
            let half = (py - h / 2.).abs();
            (top, bottom) = (h / 2. - half, h / 2. + half);
        }
    }
    let ratio = w / h.max(1.);
    let proportion = |sides: [f32; 4], width_leads: bool| {
        let [mut left, mut right, mut top, mut bottom] = sides;
        // Past the opposite corner there is nothing left to show, so it stops there.
        let (mut nw, mut nh) = ((right - left).max(0.), (bottom - top).max(0.));
        if width_leads || nw / ratio > nh {
            nh = nw / ratio;
        } else {
            nw = nh * ratio;
        }
        if m.alt {
            (left, right) = ((w - nw) / 2., (w + nw) / 2.);
            (top, bottom) = ((h - nh) / 2., (h + nh) / 2.);
        } else {
            if hx == 1 {
                right = left + nw
            } else {
                left = right - nw
            }
            if hy == 1 {
                bottom = top + nh
            } else {
                top = bottom - nh
            }
        }
        [left, right, top, bottom]
    };
    if keep {
        [left, right, top, bottom] = proportion([left, right, top, bottom], false);
    }
    if angle % 360. == 0. && !m.alt {
        if hx != 0 {
            let (edge, fixed) = if hx == 1 {
                (right, left)
            } else {
                (left, right)
            };
            let across = [oy + top.min(bottom), oy + top.max(bottom)];
            if let Some(v) = snap(ox + edge, ox + fixed, true, across) {
                if hx == 1 {
                    right = v - ox
                } else {
                    left = v - ox
                }
                if keep {
                    [left, right, top, bottom] = proportion([left, right, top, bottom], true);
                }
            }
        }
        if hy != 0 && !keep {
            let (edge, fixed) = if hy == 1 {
                (bottom, top)
            } else {
                (top, bottom)
            };
            let across = [ox + left.min(right), ox + left.max(right)];
            if let Some(v) = snap(oy + edge, oy + fixed, false, across) {
                if hy == 1 {
                    bottom = v - oy
                } else {
                    top = v - oy
                }
            }
        }
    }
    // At the size limits, keep the fixed side in place and corners in proportion.
    let (mut nw, mut nh) = (right - left, bottom - top);
    if keep {
        let (short, long) = (w.min(h).max(1.), w.max(h).max(1.));
        let k = (nw / w).clamp((8. / short).min(1.), (32768. / long).max(1.));
        (nw, nh) = (w * k, h * k);
    } else {
        (nw, nh) = (nw.clamp(8., 32768.), nh.clamp(8., 32768.));
    }
    if m.alt && hx != 0 {
        left = (w - nw) / 2.
    } else if hx == -1 {
        left = right - nw
    }
    if m.alt && hy != 0 {
        top = (h - nh) / 2.
    } else if hy == -1 {
        top = bottom - nh
    }
    let [cx, cy] = turn_rect(old, angle, [ox + left + nw / 2., oy + top + nh / 2.], false);
    [cx - nw / 2., cy - nh / 2., nw, nh]
}

fn resize(
    old: &Layer,
    handle: (i8, i8),
    to: [f32; 2],
    m: Modifiers,
    snap: impl FnMut(f32, f32, bool, [f32; 2]) -> Option<f32>,
) -> [f32; 4] {
    resize_rect([old.x, old.y, old.w, old.h], old.angle, handle, to, m, snap)
}

/// Other unrotated layers on the slide that a layer can line up with, in slide coordinates.
fn others(deck: &Deck, at: usize) -> Vec<f64> {
    let slide = deck.layers[at].slide;
    let left = slide as f32 * deck.w as f32;
    deck.layers
        .iter()
        .enumerate()
        .filter(|(i, l)| *i != at && l.visible && l.slide == slide && l.angle % 360. == 0.)
        .flat_map(|(_, l)| [l.x - left, l.y, l.w, l.h].map(f64::from))
        .collect()
}

/// Other unrotated layers on `slide` outside `exclude`, in slide coordinates.
fn others_except(deck: &Deck, slide: usize, exclude: &HashSet<&str>) -> Vec<f64> {
    let left = slide as f32 * deck.w as f32;
    deck.layers
        .iter()
        .filter(|l| {
            l.visible
                && l.slide == slide
                && l.angle % 360. == 0.
                && !exclude.contains(l.id.as_str())
        })
        .flat_map(|l| [l.x - left, l.y, l.w, l.h].map(f64::from))
        .collect()
}

/// Computes updated `[cropOffsetX, cropOffsetY]` when dragging from `start` to `to` (canvas coords)
/// in crop mode, matching `Geometry.cropOffsets` in `Model/Geometry.swift`.
pub fn crop_pan(old: &Layer, media_size: [f32; 2], start: [f32; 2], to: [f32; 2]) -> [f32; 2] {
    let (s, c) = (-old.angle).to_radians().sin_cos();
    let (dx, dy) = (to[0] - start[0], to[1] - start[1]);
    let (ldx, ldy) = (dx * c - dy * s, dx * s + dy * c);
    let [mx, my, mw, mh] = old.cover(media_size[0], media_size[1]);
    let (slack_x, slack_y) = (mw - old.w, mh - old.h);
    let ox = if slack_x > 0.5 {
        (-(mx + ldx) - slack_x / 2.) / slack_x
    } else {
        0.
    };
    let oy = if slack_y > 0.5 {
        (-(my + ldy) - slack_y / 2.) / slack_y
    } else {
        0.
    };
    [ox.clamp(-0.5, 0.5), oy.clamp(-0.5, 0.5)]
}

/// Visible unlocked layers on `slide` whose rotated bounds intersect `rect` (world coords).
pub fn marquee_hits(deck: &Deck, slide: usize, rect: [f32; 4], base: &[String]) -> Vec<String> {
    let [rx, ry, rw, rh] = rect;
    let mut hits = base.to_vec();
    for l in deck
        .layers
        .iter()
        .filter(|l| l.slide == slide && l.visible && !l.locked)
    {
        let [bx, by, bw, bh] = l.bounds();
        if bx + bw > rx && bx < rx + rw && by + bh > ry && by < ry + rh {
            hits.push(l.id.clone());
        }
    }
    edit::expanded_to_groups(deck, slide, &hits)
}

impl Studio {
    pub(crate) fn down(&mut self, e: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        if self.trimming.is_some() {
            return;
        }
        self.focus.focus(window, cx);
        #[cfg(target_os = "macos")]
        crate::panels::focus_canvas();
        if e.button == MouseButton::Middle || self.space_down {
            self.drag = Some(Drag {
                start: e.position,
                before: self.deck.clone(),
                gesture: Gesture::Pan(self.pan),
                lines: vec![],
            });
            return cx.notify();
        }
        let [x, y] = self.to_canvas(e.position);
        let clicks = e.click_count;
        if self.over_typing([x, y]) {
            self.press_text([x, y], clicks, e.modifiers.shift);
            self.drag = Some(Drag {
                start: e.position,
                before: self.deck.clone(),
                gesture: Gesture::Text,
                lines: vec![],
            });
            return cx.notify();
        }
        let typing = self.typing.is_some();
        self.stop_typing();

        if let Some(crop_id) = self.cropping.clone() {
            let reach = 3. / self.zoom;
            let hit_crop = self
                .deck
                .layers
                .iter()
                .rposition(|l| l.visible && l.reaches(x, y, reach))
                .filter(|&i| self.deck.layers[i].id == crop_id);
            if let Some(index) = hit_crop {
                let media_size = self.media_size_of(&self.deck.layers[index]);
                self.drag = Some(Drag {
                    start: e.position,
                    before: self.deck.clone(),
                    gesture: Gesture::Crop {
                        index,
                        start: [x, y],
                        media_size,
                    },
                    lines: vec![],
                });
                return cx.notify();
            }
            self.stop_crop();
        }

        let hit_pt = |p: [f32; 2]| (p[0] - x).hypot(p[1] - y) * self.zoom <= 7.;
        // Multi-selection box handles take priority when 2+ layers are selected.
        let group_handle = (!typing && self.is_multi_selection())
            .then(|| self.selection_box())
            .flatten()
            .filter(|(_, _, locked)| !*locked)
            .and_then(|(slide, rect, _)| {
                let found = selection_handles(rect, self.zoom)
                    .into_iter()
                    .find(|(_, at)| hit_pt(*at))?;
                Some((slide, rect, found.0))
            });
        let single_handle = if group_handle.is_none() && !self.is_multi_selection() {
            self.selection().filter(|_| !typing).and_then(|i| {
                let l = &self.deck.layers[i];
                let found = handles(l, self.zoom)
                    .into_iter()
                    .find(|(_, at)| hit_pt(*at))?;
                (!l.locked && l.visible).then_some(found.0)
            })
        } else {
            None
        };

        let gesture = if let Some((slide, rect, handle)) = group_handle {
            let bases: Vec<(usize, Layer)> = self
                .selected_indices()
                .into_iter()
                .filter(|&i| !self.deck.layers[i].locked)
                .map(|i| (i, self.deck.layers[i].clone()))
                .collect();
            match handle {
                Handle::Rotate => {
                    let center = [rect[0] + rect[2] / 2., rect[1] + rect[3] / 2.];
                    let start_angle = (y - center[1]).atan2(x - center[0]).to_degrees();
                    Gesture::GroupRotate {
                        center,
                        start_angle,
                        bases,
                    }
                }
                Handle::Resize(hx, hy) => Gesture::GroupResize {
                    slide,
                    from: rect,
                    handle: (hx, hy),
                    bases,
                },
            }
        } else if let Some(handle) = single_handle {
            Gesture::Handle(handle)
        } else {
            let additive = e.modifiers.shift || e.modifiers.platform;
            let reach = 3. / self.zoom;
            let hit = self
                .deck
                .layers
                .iter()
                .rfind(|l| l.visible && l.reaches(x, y, reach))
                .map(|l| {
                    let has_media = !l.path.as_os_str().is_empty() || l.asset_id().is_some();
                    let grouped = l.group_id().is_some();
                    (l.id.clone(), l.slide, l.kind, l.locked, has_media, grouped)
                });

            if let Some((id, slide, kind, locked, has_media, grouped)) = hit {
                let is_text = kind == Kind::Text && !locked;
                let was_sole = !typing
                    && self.selection.len() == 1
                    && self.selected.as_deref() == Some(id.as_str());
                let inside = !grouped || (self.selection.len() == 1 && self.selection[0] == id);
                let opens = !additive && is_text && was_sole;
                let opened = is_text && clicks == 2;
                let enters_group = !is_text && clicks == 2 && !inside;
                let opens_crop = kind.media() && has_media && clicks == 2 && inside;
                let narrow = !additive
                    && self.selection.iter().any(|s| s == &id)
                    && edit::selection_units(&self.deck, slide, &self.selection).len() > 1;

                self.activate(slide);
                if opened {
                    self.select_one(Some(id.clone()));
                    self.start_typing(&id, Some([x, y]), cx);
                    self.press_text([x, y], clicks, false);
                    Gesture::Text
                } else if enters_group {
                    self.select_one(Some(id));
                    self.dirty = true;
                    return cx.notify();
                } else if opens_crop {
                    self.begin_crop(&id);
                    self.dirty = true;
                    return cx.notify();
                } else {
                    self.pick_layer(&id, additive);
                    if self.selection.iter().any(|s| s == &id) {
                        Gesture::Pending { id, opens, narrow }
                    } else {
                        // Layer was toggled off via Shift/Cmd-click: no drag to start.
                        self.dirty = true;
                        return cx.notify();
                    }
                }
            } else {
                // Empty canvas: select slide and start a marquee rubber-band there.
                let count = self.deck.slides.len();
                let raw_slide = (x / self.deck.w as f32).floor();
                let inside = y >= 0.
                    && y <= self.deck.h as f32
                    && raw_slide >= 0.
                    && (raw_slide as usize) < count;
                let slide = raw_slide.clamp(0., count.saturating_sub(1) as f32) as usize;
                let sel_slide = self.selection().map(|i| self.deck.layers[i].slide);
                let keep = additive && sel_slide == Some(slide) && !self.selection.is_empty();
                if !keep {
                    self.select_one(None);
                    if inside {
                        self.activate(slide);
                    }
                }
                if clicks == 2 && !additive && self.selected.is_none() && inside {
                    return self.add_text(&Value::Null, Some([x, y]), cx);
                }
                Gesture::Marquee {
                    start: [x, y],
                    slide,
                    base: if keep { self.selection.clone() } else { vec![] },
                    rect: None,
                }
            }
        };
        self.drag = Some(Drag {
            start: e.position,
            before: self.deck.clone(),
            gesture,
            lines: vec![],
        });
        self.dirty = true;
        cx.notify();
    }

    pub(crate) fn moved(&mut self, e: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        if self.drag.is_none() {
            return;
        }
        let pan_middle = matches!(
            self.drag.as_ref().map(|d| &d.gesture),
            Some(Gesture::Pan(_))
        ) && e.pressed_button == Some(MouseButton::Middle);
        if e.pressed_button != Some(MouseButton::Left) && !pan_middle {
            // The release went somewhere else, such as a panel or another app.
            return self.finish(cx);
        }
        let to = self.to_canvas(e.position);
        if self.drag.as_ref().is_some_and(Drag::selects) {
            self.press_text(to, 1, true);
            return cx.notify();
        }
        // Handle Marquee separately because it updates `self.selection`.
        if let Some(Drag {
            gesture:
                Gesture::Marquee {
                    start,
                    slide,
                    base,
                    rect,
                },
            ..
        }) = &mut self.drag
        {
            let r = [
                start[0].min(to[0]),
                start[1].min(to[1]),
                (to[0] - start[0]).abs(),
                (to[1] - start[1]).abs(),
            ];
            *rect = Some(r);
            let next = marquee_hits(&self.deck, *slide, r, base);
            if next != self.selection {
                if next.is_empty() {
                    self.select_one(None);
                } else {
                    self.select_layers(next, None);
                }
                self.dirty = true;
            }
            return cx.notify();
        }

        // Transition from Pending once the pointer moves past the 3px threshold.
        if let Some(d) = &self.drag
            && let Gesture::Pending { id, .. } = &d.gesture
        {
            let (dx, dy) = (
                f32::from(e.position.x - d.start.x),
                f32::from(e.position.y - d.start.y),
            );
            if dx.hypot(dy) <= 3. {
                return;
            }
            let id = id.clone();
            let clicked_locked = self
                .deck
                .layers
                .iter()
                .find(|l| l.id == id)
                .is_none_or(|l| l.locked || !l.visible);
            if clicked_locked {
                return;
            }
            if !e.modifiers.alt && self.selection.len() == 1 {
                // Fast single-layer move path: zero extra allocations per mouse move.
                if let Some(d) = &mut self.drag {
                    d.gesture = Gesture::Move;
                }
            } else {
                if e.modifiers.alt {
                    // Option-drag duplicates in place; `d.before` still holds pre-duplicate state.
                    let pairs = edit::duplicate_layers(&mut self.deck, &self.selection, [0., 0.]);
                    if !pairs.is_empty() {
                        let mapped = pairs
                            .iter()
                            .find(|(s, _)| *s == id)
                            .map(|(_, d)| d.as_str());
                        let copies: Vec<String> = pairs.iter().map(|(_, d)| d.clone()).collect();
                        self.select_layers(copies, mapped);
                    }
                }
                let bases: Vec<(usize, Layer)> = self
                    .selected_indices()
                    .into_iter()
                    .filter(|&i| !self.deck.layers[i].locked && self.deck.layers[i].visible)
                    .map(|i| (i, self.deck.layers[i].clone()))
                    .collect();
                let Some(union) = edit::union_bounds(bases.iter().map(|(_, l)| l)) else {
                    return;
                };
                let slide = bases[0].1.slide;
                if let Some(d) = &mut self.drag {
                    d.gesture = Gesture::GroupMove {
                        slide,
                        union,
                        bases,
                    };
                }
            }
        }

        let selection = self.selection();
        let width = self.deck.w as f32;
        let Some(d) = &mut self.drag else { return };
        let (dx, dy) = (
            f32::from(e.position.x - d.start.x),
            f32::from(e.position.y - d.start.y),
        );
        if let Gesture::Pan(pan) = d.gesture {
            self.pan = [pan[0] + dx, pan[1] + dy];
            self.fitted = false;
            return cx.notify();
        }
        let (mut dx, mut dy) = (dx / self.zoom, dy / self.zoom);
        let snapping = self.prefs.snapping && !e.modifiers.platform;
        let reach = f64::from(6. / self.zoom);
        let size = [f64::from(d.before.w), f64::from(d.before.h)];
        let mut lines = vec![];

        match &d.gesture {
            Gesture::Crop {
                index,
                start,
                media_size,
            } => {
                let old = &d.before.layers[*index];
                self.deck.layers[*index].offset = crop_pan(old, *media_size, *start, to);
            }
            Gesture::GroupMove {
                slide,
                union,
                bases,
            } => {
                if e.modifiers.shift {
                    if dx.abs() > dy.abs() {
                        dy = 0.
                    } else {
                        dx = 0.
                    }
                }
                let left = *slide as f32 * d.before.w as f32;
                if snapping {
                    let exclude: HashSet<&str> =
                        self.selection.iter().map(String::as_str).collect();
                    let near = others_except(&self.deck, *slide, &exclude);
                    let moving =
                        [union[0] + dx - left, union[1] + dy, union[2], union[3]].map(f64::from);
                    let (by, found) = snap::moving(moving, size, &near, reach);
                    dx += by[0] as f32;
                    dy += by[1] as f32;
                    lines = found;
                }
                for (idx, base) in bases {
                    let l = &mut self.deck.layers[*idx];
                    l.x = base.x + dx;
                    l.y = base.y + dy;
                }
            }
            Gesture::GroupResize {
                slide,
                from,
                handle,
                bases,
            } => {
                let left = *slide as f32 * d.before.w as f32;
                let (hx, hy) = *handle;
                let corner = [
                    from[0] + from[2] * f32::from(hx + 1) / 2.,
                    from[1] + from[3] * f32::from(hy + 1) / 2.,
                ];
                let exclude: HashSet<&str> = self.selection.iter().map(String::as_str).collect();
                let near = others_except(&d.before, *slide, &exclude);
                let snap_fn = |edge: f32, fixed: f32, vertical: bool, across: [f32; 2]| {
                    if !snapping {
                        return None;
                    }
                    let shift = if vertical { [left, 0.] } else { [0., left] };
                    let local = [
                        edge - shift[0],
                        fixed - shift[0],
                        across[0] - shift[1],
                        across[1] - shift[1],
                    ];
                    let (value, found) =
                        snap::edge(local.map(f64::from), vertical, size, &near, reach);
                    lines.extend(found);
                    value.map(|v| v as f32 + shift[0])
                };
                let target = resize_rect(
                    *from,
                    0.,
                    *handle,
                    [corner[0] + dx, corner[1] + dy],
                    e.modifiers,
                    snap_fn,
                );
                for (idx, base) in bases {
                    let mut scaled = edit::scale_layer(base, *from, target, width);
                    // A save can move the file while this drag goes on.
                    scaled.path = std::mem::take(&mut self.deck.layers[*idx].path);
                    self.deck.layers[*idx] = scaled;
                }
            }
            Gesture::GroupRotate {
                center,
                start_angle,
                bases,
            } => {
                let mut delta =
                    (to[1] - center[1]).atan2(to[0] - center[0]).to_degrees() - *start_angle;
                if e.modifiers.shift {
                    delta = (delta / 15.).round() * 15.;
                } else {
                    let nearest = (delta / 90.).round() * 90.;
                    if (delta - nearest).abs() < 2. {
                        delta = nearest;
                    }
                }
                let (s, c) = delta.to_radians().sin_cos();
                for (idx, base) in bases {
                    let (lx, ly) = (
                        base.x + base.w / 2. - center[0],
                        base.y + base.h / 2. - center[1],
                    );
                    let (nx, ny) = (center[0] + lx * c - ly * s, center[1] + lx * s + ly * c);
                    let l = &mut self.deck.layers[*idx];
                    l.x = nx - base.w / 2.;
                    l.y = ny - base.h / 2.;
                    l.angle = (base.angle + delta).rem_euclid(360.);
                }
            }
            Gesture::Handle(_) | Gesture::Move => {
                let Some(i) = selection else { return };
                let old = &d.before.layers[i];
                let left = old.slide as f32 * d.before.w as f32;
                let l = &mut self.deck.layers[i];
                match d.gesture {
                    Gesture::Handle(Handle::Rotate) => {
                        let center = [old.x + old.w / 2., old.y + old.h / 2.];
                        let angle =
                            |[x, y]: [f32; 2]| (y - center[1]).atan2(x - center[0]).to_degrees();
                        let from = [to[0] - dx, to[1] - dy];
                        let mut a = old.angle + angle(to) - angle(from);
                        if e.modifiers.shift {
                            a = (a / 15.).round() * 15.;
                        } else if (a - (a / 90.).round() * 90.).abs() < 2. {
                            a = (a / 90.).round() * 90.;
                        }
                        l.angle = a.rem_euclid(360.);
                    }
                    Gesture::Handle(Handle::Resize(hx, hy)) => {
                        // Aim for where the handle itself would be, not the spot grabbed on it.
                        let corner = [
                            old.x + old.w * f32::from(hx + 1) / 2.,
                            old.y + old.h * f32::from(hy + 1) / 2.,
                        ];
                        let [x, y] = turn(old, corner, false);
                        let near = others(&d.before, i);
                        let snap = |edge: f32, fixed: f32, vertical: bool, across: [f32; 2]| {
                            if !snapping {
                                return None;
                            }
                            let shift = if vertical { [left, 0.] } else { [0., left] };
                            let local = [
                                edge - shift[0],
                                fixed - shift[0],
                                across[0] - shift[1],
                                across[1] - shift[1],
                            ];
                            let (value, found) =
                                snap::edge(local.map(f64::from), vertical, size, &near, reach);
                            lines.extend(found);
                            value.map(|v| v as f32 + shift[0])
                        };
                        let sizing = (l.kind == Kind::Text).then(|| text::sizing(old, width));
                        let sizing = sizing.filter(|s| *s != Sizing::Shrink);
                        let mut modifiers = e.modifiers;
                        // Letters always keep their proportions.
                        modifiers.shift &= sizing.is_none();
                        let frame = resize(old, (hx, hy), [x + dx, y + dy], modifiers, snap);
                        match sizing {
                            Some(sizing) => text::resize(
                                l,
                                old,
                                sizing,
                                (hx, hy),
                                frame[2],
                                modifiers.alt,
                                width,
                            ),
                            None => [l.x, l.y, l.w, l.h] = frame,
                        }
                    }
                    _ => {
                        if e.modifiers.shift {
                            if dx.abs() > dy.abs() {
                                dy = 0.
                            } else {
                                dx = 0.
                            }
                        }
                        (l.x, l.y) = (old.x + dx, old.y + dy);
                        if snapping {
                            let [x, y, w, h] = l.bounds();
                            let moving = [x - left, y, w, h].map(f64::from);
                            let (by, found) =
                                snap::moving(moving, size, &others(&d.before, i), reach);
                            (l.x, l.y) = (l.x + by[0] as f32, l.y + by[1] as f32);
                            lines = found;
                        }
                    }
                }
            }
            _ => return,
        }
        if lines.iter().any(|l| !d.lines.contains(l)) {
            snap::tap();
        }
        d.lines = lines;
        self.revision += 1;
        self.dirty = true;
        cx.notify();
    }

    pub(crate) fn up(&mut self, _: &MouseUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        self.finish(cx);
    }
    pub(crate) fn finish(&mut self, cx: &mut Context<Self>) {
        let Some(d) = self.drag.take() else { return };
        if d.selects() {
            return cx.notify();
        }
        if let Gesture::Pending { id, opens, narrow } = &d.gesture {
            if *opens {
                let at = self.to_canvas(d.start);
                return self.start_typing(id, Some(at), cx);
            }
            if *narrow {
                let unit = self.click_unit(id);
                self.select_layers(unit, Some(id));
                self.dirty = true;
                return cx.notify();
            }
        }
        if d.edits() {
            blends::keep_matches(&d.before.layers, &mut self.deck, true);
        }
        let changed = d.edits() && {
            match &d.gesture {
                Gesture::Move | Gesture::Handle(_) => self
                    .selection()
                    .is_some_and(|i| !self.deck.layers[i].same(&d.before.layers[i])),
                Gesture::Crop { index, .. } => {
                    !self.deck.layers[*index].same(&d.before.layers[*index])
                }
                Gesture::GroupMove { bases, .. }
                | Gesture::GroupResize { bases, .. }
                | Gesture::GroupRotate { bases, .. } => {
                    self.deck.layers.len() != d.before.layers.len()
                        || bases
                            .iter()
                            .any(|(i, _)| !self.deck.layers[*i].same(&d.before.layers[*i]))
                }
                _ => false,
            }
        };
        if changed {
            self.remember(d.before);
        }
        self.dirty = true;
        cx.notify();
    }
}

/// The Mac app's own snapping, to guides and equal gaps.
#[cfg(target_os = "macos")]
mod snap {
    use super::Line;
    const LINES: usize = 32;

    unsafe extern "C" {
        fn studio_snap(
            moving: *const f64,
            size: *const f64,
            others: *const f64,
            count: usize,
            reach: f64,
            by: *mut f64,
            lines: *mut f64,
            limit: usize,
        ) -> usize;
        fn studio_snap_edge(
            edge: *const f64,
            vertical: bool,
            size: *const f64,
            others: *const f64,
            count: usize,
            reach: f64,
            value: *mut f64,
            lines: *mut f64,
            limit: usize,
        ) -> usize;
        fn studio_tap();
    }
    pub fn moving(
        moving: [f64; 4],
        size: [f64; 2],
        others: &[f64],
        reach: f64,
    ) -> ([f64; 2], Vec<Line>) {
        let (mut by, mut lines) = ([0.; 2], vec![[0.; 4]; LINES]);
        // SAFETY: Every pointer covers the length passed, and Swift writes at most LINES lines.
        let n = unsafe {
            studio_snap(
                moving.as_ptr(),
                size.as_ptr(),
                others.as_ptr(),
                others.len() / 4,
                reach,
                by.as_mut_ptr(),
                lines.as_mut_ptr().cast(),
                LINES,
            )
        };
        lines.truncate(n);
        (by, lines)
    }
    /// `edge` is its value, the opposite edge, and the extent across it.
    pub fn edge(
        edge: [f64; 4],
        vertical: bool,
        size: [f64; 2],
        others: &[f64],
        reach: f64,
    ) -> (Option<f64>, Vec<Line>) {
        let (mut value, mut lines) = (f64::NAN, vec![[0.; 4]; LINES]);
        // SAFETY: As above.
        let n = unsafe {
            studio_snap_edge(
                edge.as_ptr(),
                vertical,
                size.as_ptr(),
                others.as_ptr(),
                others.len() / 4,
                reach,
                &mut value,
                lines.as_mut_ptr().cast(),
                LINES,
            )
        };
        lines.truncate(n);
        ((!value.is_nan()).then_some(value), lines)
    }
    pub fn tap() {
        // SAFETY: Called on the main thread.
        unsafe { studio_tap() }
    }
}
#[cfg(not(target_os = "macos"))]
mod snap {
    use super::Line;
    pub fn moving(_: [f64; 4], _: [f64; 2], _: &[f64], _: f64) -> ([f64; 2], Vec<Line>) {
        Default::default()
    }
    pub fn edge(_: [f64; 4], _: bool, _: [f64; 2], _: &[f64], _: f64) -> (Option<f64>, Vec<Line>) {
        Default::default()
    }
    pub fn tap() {}
}

#[cfg(test)]
mod tests {
    use super::*;

    fn layer() -> Layer {
        let mut l = Layer::new("a.png".into());
        (l.x, l.y, l.w, l.h) = (100., 100., 200., 100.);
        l
    }
    fn none(_: f32, _: f32, _: bool, _: [f32; 2]) -> Option<f32> {
        None
    }

    #[test]
    fn seams_show_only_where_a_layer_crosses_them() {
        let mut deck = Deck::new();
        deck.slides = (0..3).map(|_| crate::Slide::blank()).collect();
        let (w, h) = (deck.w as f32, deck.h as f32);
        assert!(crossed_seams([10., 10., w - 10., 50.], &deck).is_empty());
        assert_eq!(
            crossed_seams([w - 10., -20., 20., 100.], &deck),
            [[w, 0., 80.]]
        );
        assert_eq!(
            crossed_seams([0., 0., w * 3., h + 5.], &deck),
            [[w, 0., h], [w * 2., 0., h]]
        );
        assert!(crossed_seams([w - 10., h + 1., 20., 100.], &deck).is_empty());
    }

    #[test]
    fn corners_keep_proportions_and_the_opposite_corner() {
        let l = layer();
        let keep = Modifiers::default();
        assert_eq!(
            resize(&l, (1, 1), [500., 200.], keep, none),
            [100., 100., 400., 200.]
        );
        assert_eq!(
            resize(&l, (-1, -1), [200., 150.], keep, none),
            [200., 150., 100., 50.]
        );
        let free = Modifiers {
            shift: true,
            ..keep
        };
        assert_eq!(
            resize(&l, (1, 1), [500., 250.], free, none),
            [100., 100., 400., 150.]
        );
        let center = Modifiers { alt: true, ..keep };
        assert_eq!(
            resize(&l, (1, 1), [400., 200.], center, none),
            [0., 50., 400., 200.]
        );
    }

    #[test]
    fn sides_resize_one_axis_and_never_flip_or_vanish() {
        let (l, m) = (layer(), Modifiers::default());
        assert_eq!(
            resize(&l, (1, 0), [350., 900.], m, none),
            [100., 100., 250., 100.]
        );
        assert_eq!(
            resize(&l, (-1, 0), [900., 0.], m, none),
            [292., 100., 8., 100.]
        );
        let snapped = resize(&l, (0, 1), [0., 205.], m, |_, _, vertical, across| {
            assert_eq!((vertical, across), (false, [100., 300.]));
            Some(220.)
        });
        assert_eq!(snapped, [100., 100., 200., 120.]);
    }

    #[test]
    fn corners_stop_at_the_smallest_size_in_proportion_and_in_place() {
        let (l, m) = (layer(), Modifiers::default());
        // Far past the opposite corner.
        assert_eq!(
            resize(&l, (1, 1), [-900., -900.], m, none),
            [100., 100., 16., 8.]
        );
        assert_eq!(
            resize(&l, (-1, -1), [900., 900.], m, none),
            [284., 192., 16., 8.]
        );
        let center = Modifiers { alt: true, ..m };
        assert_eq!(
            resize(&l, (1, 1), [200., 150.], center, none),
            [192., 146., 16., 8.]
        );
    }

    #[test]
    fn rotated_layers_resize_along_their_own_axes() {
        let mut l = layer();
        l.angle = 90.;
        let [x, y, w, h] = resize(&l, (1, 0), [200., 350.], Modifiers::default(), none);
        // Its right side points down. The far side stays at y = 50.
        assert!((w - 300.).abs() < 0.01 && (h - 100.).abs() < 0.01);
        assert!((y + h / 2. - w / 2. - 50.).abs() < 0.01 && (x + w / 2. - 200.).abs() < 0.01);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn snaps_to_the_slide_and_to_equal_gaps() {
        let size = [1080., 1350.];
        let (by, lines) = snap::moving([4., 500., 200., 200.], size, &[], 6.);
        assert_eq!((by[0], lines.len()), (-4., 1));
        assert_eq!(lines[0][0], 0.);
        // Two boxes 50 apart pull a third to the same distance.
        let others = [0., 0., 100., 1350., 150., 0., 100., 1350.];
        let (by, lines) = snap::moving([303., 333., 100., 100.], size, &others, 6.);
        assert!((by[0] + 3.).abs() < 1e-6 && lines.len() >= 2);
        let (value, _) = snap::edge([1076., 500., 0., 100.], true, size, &[], 6.);
        assert_eq!(value, Some(1080.));
        assert_eq!(
            snap::edge([900., 500., 0., 100.], true, size, &[], 6.).0,
            None
        );
    }

    #[test]
    fn hidden_layers_are_excluded_from_snap_targets() {
        let mut deck = Deck::new();
        let mut a = layer();
        a.id = "a".into();
        let mut hidden = layer();
        hidden.id = "hidden".into();
        hidden.visible = false;
        let mut visible = layer();
        visible.id = "visible".into();
        visible.x = 400.;
        deck.layers = vec![a, hidden, visible];
        let boxes = others(&deck, 0);
        assert_eq!(boxes, [400., 100., 200., 100.]);
    }

    #[test]
    fn marquee_selects_visible_unlocked_layers_and_preserves_base() {
        let mut deck = Deck::new();
        let mut a = layer();
        (a.id, a.x, a.y, a.w, a.h) = ("a".into(), 50., 50., 100., 100.);
        let mut locked = layer();
        (locked.id, locked.x, locked.y, locked.locked) = ("locked".into(), 80., 80., true);
        let mut hidden = layer();
        (hidden.id, hidden.x, hidden.y, hidden.visible) = ("hidden".into(), 80., 80., false);
        let mut far = layer();
        (far.id, far.x, far.y) = ("far".into(), 700., 700.);
        deck.layers = vec![a, locked, hidden, far];

        let hits = marquee_hits(&deck, 0, [0., 0., 200., 200.], &[]);
        assert_eq!(hits, ["a"]);

        let additive = marquee_hits(&deck, 0, [0., 0., 200., 200.], &["far".into()]);
        assert_eq!(additive, ["a", "far"]);
    }

    #[test]
    fn crop_pan_pans_clamps_and_follows_rotation() {
        let mut l = layer();
        (l.w, l.h, l.crop) = (200., 200., 2.);
        // 400x400 image in 200x200 box at crop 2.0 -> covered size is 400x400 -> slack is 200 on each axis.
        let moved = crop_pan(&l, [400., 400.], [100., 100.], [150., 50.]);
        // Dragging image right by 50 moves origin right (+50), so offset shifts by -50/200 = -0.25.
        assert!((moved[0] + 0.25).abs() < 0.01);
        assert!((moved[1] - 0.25).abs() < 0.01);

        // Huge drag clamps to [-0.5, 0.5].
        let clamped = crop_pan(&l, [400., 400.], [0., 0.], [5000., -5000.]);
        assert_eq!(clamped, [-0.5, 0.5]);

        // Rotated 90° clockwise: dragging down (+y) in canvas moves right (+local_x) in layer space.
        l.angle = 90.;
        let rot = crop_pan(&l, [400., 400.], [100., 100.], [100., 150.]);
        assert!((rot[0] + 0.25).abs() < 0.01);
        assert!(rot[1].abs() < 0.01);
    }
}
