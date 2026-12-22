//! Keeps what's on screen drawn: photos GPUI can place itself, cached sprites for standalone
//! styled/text/shape layers, and composites for seam-blend groups, videos, and non-plain
//! backgrounds. Work runs in the background, newest state first, with one batch at a time.
use crate::{
    Studio,
    backend::{self, Picture},
    drag::Drag,
    scene::{Deck, Kind, Layer, Part, Request, SpriteRequest, VideoTrim},
};
use gpui::{AppContext as _, Context, Window};
use std::{
    collections::{HashMap, HashSet},
    ops::Range,
    path::{Path, PathBuf},
    rc::Rc,
    sync::Arc,
    time::{Duration, Instant},
};

const PHOTO_BUDGET: usize = 96 * 1024 * 1024;

/// Preview photo decode tiers: finer steps above 1024 keep panoramas at 2560 instead of 4096,
/// cutting decode and GPUI Metal atlas upload latency without dropping below displayed pixels.
fn photo_tier(pixels: f32) -> u32 {
    [512u32, 1024, 1536, 2048, 2560, 3072, 4096]
        .into_iter()
        .find(|&t| t as f32 >= pixels)
        .unwrap_or(4096)
}

/// Tighter decode tiers for standalone movies, matching `Images.videoTier`.
fn video_tier(pixels: f32) -> u32 {
    [256u32, 512, 768, 1080, 1440, 2048, 4096]
        .into_iter()
        .find(|&t| t as f32 >= pixels)
        .unwrap_or(4096)
}

#[derive(Clone)]
struct GroupLayerSnap {
    id: String,
    /// Slide-local `[x, y, w, h]`.
    rect: [f32; 4],
    angle: f32,
    opacity: f32,
    crop: f32,
    offset: [f32; 2],
    path: PathBuf,
    data: Arc<serde_json::Value>,
    seam: Option<Arc<serde_json::Value>>,
}

#[derive(Clone)]
struct GroupSnap {
    slide: usize,
    slide_w: f32,
    slide_h: f32,
    bg_color: u32,
    layers: Vec<GroupLayerSnap>,
}

fn seam_same_for_translation(
    a: &Option<Arc<serde_json::Value>>,
    b: &Option<Arc<serde_json::Value>>,
) -> bool {
    match (a, b) {
        (None, None) => true,
        (Some(a), Some(b)) if Arc::ptr_eq(a, b) => true,
        (Some(a), Some(b)) => {
            let (Some(ao), Some(bo)) = (a.as_object(), b.as_object()) else {
                return a == b;
            };
            if ao.len() != bo.len() {
                return false;
            }
            for (k, av) in ao {
                let Some(bv) = bo.get(k) else {
                    return false;
                };
                if k != "analysis" {
                    if av != bv {
                        return false;
                    }
                    continue;
                }
                if av == bv {
                    continue;
                }
                // `keep_matches` rebases only `foreground`/`background` on pure translation.
                let (Some(aa), Some(ba)) = (av.as_object(), bv.as_object()) else {
                    return false;
                };
                if aa.len() != ba.len() {
                    return false;
                }
                for (ak, aav) in aa {
                    if ak == "foreground" || ak == "background" {
                        continue;
                    }
                    if ba.get(ak) != Some(aav) {
                        return false;
                    }
                }
            }
            true
        }
        _ => false,
    }
}

impl GroupSnap {
    fn capture(deck: &Deck, slide: usize, layers: &[usize]) -> Option<Self> {
        let s = deck.slides.get(slide)?;
        if !s.plain || layers.is_empty() {
            return None;
        }
        let left = slide as f32 * deck.w as f32;
        let items = layers
            .iter()
            .map(|&idx| {
                let l = &deck.layers[idx];
                GroupLayerSnap {
                    id: l.id.clone(),
                    rect: [l.x - left, l.y, l.w, l.h],
                    angle: l.angle,
                    opacity: l.opacity,
                    crop: l.crop,
                    offset: l.offset,
                    path: l.path.clone(),
                    data: l.data.clone(),
                    seam: l.seam.clone(),
                }
            })
            .collect();
        Some(Self {
            slide,
            slide_w: deck.w as f32,
            slide_h: deck.h as f32,
            bg_color: s.color,
            layers: items,
        })
    }

    /// Returns the uniform `[dx, dy]` translation when every layer in this group shifted together
    /// without changing size/crop/blend or uncovering pixels previously clipped off the slide.
    fn translation(&self, deck: &Deck, layers: &[usize]) -> Option<[f32; 2]> {
        let slide = deck.slides.get(self.slide)?;
        if !slide.plain || slide.color != self.bg_color || layers.len() != self.layers.len() {
            return None;
        }
        let left = self.slide as f32 * self.slide_w;
        let l0 = deck.layers.get(*layers.first()?)?;
        let dx = (l0.x - left) - self.layers[0].rect[0];
        let dy = l0.y - self.layers[0].rect[1];
        for (snap, &idx) in self.layers.iter().zip(layers) {
            let l = deck.layers.get(idx)?;
            if l.id != snap.id
                || l.path != snap.path
                || (l.w - snap.rect[2]).abs() > 1e-3
                || (l.h - snap.rect[3]).abs() > 1e-3
                || (l.angle - snap.angle).abs() > 1e-3
                || (l.opacity - snap.opacity).abs() > 1e-4
                || (l.crop - snap.crop).abs() > 1e-4
                || (l.offset[0] - snap.offset[0]).abs() > 1e-4
                || (l.offset[1] - snap.offset[1]).abs() > 1e-4
                || ((l.x - left) - snap.rect[0] - dx).abs() > 1e-2
                || (l.y - snap.rect[1] - dy).abs() > 1e-2
                || !(Arc::ptr_eq(&l.data, &snap.data) || *l.data == *snap.data)
                || !seam_same_for_translation(&snap.seam, &l.seam)
            {
                return None;
            }
            let (s, c) = snap.angle.to_radians().sin_cos();
            let bw = snap.rect[2] * c.abs() + snap.rect[3] * s.abs();
            let bh = snap.rect[3] * c.abs() + snap.rect[2] * s.abs();
            let bx = snap.rect[0] + (snap.rect[2] - bw) / 2.;
            let by = snap.rect[1] + (snap.rect[3] - bh) / 2.;
            if (dx > 0. && bx < -1e-2)
                || (dx < 0. && bx + bw > self.slide_w + 1e-2)
                || (dy > 0. && by < -1e-2)
                || (dy < 0. && by + bh > self.slide_h + 1e-2)
            {
                return None;
            }
        }
        Some([dx, dy])
    }
}

struct Frame {
    request: Request,
    picture: Picture,
    scale: f32,
    stamp: isize,
    /// Drawn while changing, so it is redrawn in full once it stops.
    live: bool,
    /// Has all the detail it is going to get. Otherwise it was drawn from what was ready.
    done: bool,
    snap: Option<GroupSnap>,
}
struct SpriteFrame {
    request: SpriteRequest,
    picture: Picture,
    /// Logical `[origin_x, origin_y, width, height]` relative to the layer's `(x, y)`.
    rect: [f32; 4],
    scale: f32,
    done: bool,
}
struct VideoFrame {
    path: PathBuf,
    trim: Option<VideoTrim>,
    edge: u32,
    picture: Picture,
    stamp: isize,
}
#[derive(Default)]
struct Photo {
    picture: Option<Picture>,
    /// The longest side asked for, so a photo isn't decoded again for detail it doesn't have.
    edge: u32,
    loading: bool,
    failed: bool,
    used: Option<Instant>,
}
type Plans = Rc<Vec<(usize, Vec<Part>)>>;

enum Task {
    Group {
        key: String,
        request: Request,
        live: bool,
        prepared: bool,
        stamp: isize,
        snap: Option<GroupSnap>,
    },
    Sprite {
        id: String,
        request: SpriteRequest,
        prepared: bool,
    },
    Video {
        id: String,
        path: PathBuf,
        trim: Option<VideoTrim>,
        edge: u32,
        time: f64,
        stamp: isize,
    },
}

enum Done {
    Group {
        key: String,
        request: Request,
        live: bool,
        prepared: bool,
        stamp: isize,
        snap: Option<GroupSnap>,
        result: anyhow::Result<Option<(Picture, bool)>>,
    },
    Sprite {
        id: String,
        request: SpriteRequest,
        prepared: bool,
        result: anyhow::Result<(Picture, [f32; 4], bool)>,
    },
    Video {
        id: String,
        path: PathBuf,
        trim: Option<VideoTrim>,
        edge: u32,
        stamp: isize,
        result: anyhow::Result<Option<Picture>>,
    },
}

#[derive(Default)]
pub struct Frames {
    /// Composites by group key (`{slide_id}#0`, `{slide_id}#bg`).
    frames: HashMap<String, Frame>,
    failed: HashMap<String, Request>,
    /// Standalone static layer sprites by layer ID.
    sprites: HashMap<String, SpriteFrame>,
    failed_sprites: HashMap<String, SpriteRequest>,
    /// Standalone unblended movies placed directly by GPUI, keyed by layer ID.
    videos: HashMap<String, VideoFrame>,
    failed_videos: HashMap<String, PathBuf>,
    /// Groups and sprites whose photos are being decoded, and what each was last prepared for.
    preparing: HashSet<String>,
    prepared: HashMap<String, (Request, f32)>,
    preparing_sprites: HashSet<String>,
    prepared_sprites: HashMap<String, (SpriteRequest, f32)>,
    /// Pictures that are right although the files they were drawn from are somewhere else now.
    /// They stay until there's one with every photo, because a draft would have none.
    relocated: HashSet<String>,
    /// Every photo has been read once at a small size, so jumping to its slide shows it at once.
    warmed: bool,
    photos: HashMap<PathBuf, Photo>,
    /// What the slides in view need, for one revision of the document.
    plans: Option<(u64, Range<usize>, Plans)>,
    /// Counts projects opened, so work for an earlier one is thrown away.
    session: u64,
    /// Separate lanes so an off-screen neighbor composite never blocks jumping to a new slide.
    busy_active: bool,
    busy_bg: bool,
    in_flight: HashSet<String>,
    /// Play every visible movie, not just the selected layer and what it blends with.
    all: bool,
    elapsed: f64,
    started: Option<Instant>,
    /// Clock ticks since the window last drew. It stops drawing while covered.
    unseen: u32,
    /// Composites shown, and how long each took from asking for it to having it, in milliseconds.
    pub shown: u64,
    pub times: Option<Vec<f64>>,
    /// Times the window has drawn, for the loading benchmark.
    pub draws: u64,
}

impl Frames {
    pub fn playing(&self) -> bool {
        self.all
    }
    pub fn play_all(&mut self, play: bool) {
        self.all = play;
    }
    fn time(&self) -> f64 {
        self.elapsed + self.started.map_or(0., |t| t.elapsed().as_secs_f64())
    }
    /// A photo's file is somewhere else now, such as in the project after saving it, so what was
    /// decoded from the old place serves for the new one.
    pub fn moved(&mut self, from: &Path, to: &Path) {
        if from == to {
            return;
        }
        for video in self.videos.values_mut().filter(|v| v.path == from) {
            video.path = to.into();
        }
        let groups = { self.frames.iter() }.filter(|(_, f)| f.done);
        let sprites = { self.sprites.iter() }.filter(|(_, f)| f.done);
        let done = { groups.map(|(key, _)| key) }.chain(sprites.map(|(id, _)| id));
        self.relocated.extend(done.cloned());
        if self.photos.contains_key(to) {
            return;
        }
        let ready = { self.photos.get(from) }.is_some_and(|p| p.picture.is_some() && !p.loading);
        if ready && let Some(photo) = self.photos.remove(from) {
            self.photos.insert(to.into(), photo);
        }
    }
    /// Forgets everything drawn when another project opens.
    pub fn reset(&mut self, window: &mut Window) {
        let mut old = std::mem::take(self);
        self.session = old.session + 1;
        self.times = old.times.take();
        self.shown = old.shown;
        self.draws = old.draws;
        let photos = old.photos.into_values().filter_map(|p| p.picture);
        let sprites = old.sprites.into_values().map(|s| s.picture);
        let videos = old.videos.into_values().map(|v| v.picture);
        for picture in old
            .frames
            .into_values()
            .map(|f| f.picture)
            .chain(sprites)
            .chain(videos)
            .chain(photos)
        {
            picture.retire(window);
        }
        backend::trim_cache();
    }
    /// The latest composite for a group key, and its visual `[dx, dy]` translation if the whole
    /// group moved together without recompositing.
    pub fn group_at(
        &self,
        key: &str,
        deck: &Deck,
        layers: &[usize],
    ) -> Option<(Picture, [f32; 2])> {
        let f = self.frames.get(key)?;
        let shift = f
            .snap
            .as_ref()
            .and_then(|sn| sn.translation(deck, layers))
            .unwrap_or([0., 0.]);
        Some((f.picture.clone(), shift))
    }
    /// The latest cached sprite for a standalone layer, and its logical rect relative to `(x, y)`.
    pub fn sprite(&self, id: &str) -> Option<(Picture, [f32; 4])> {
        let s = self.sprites.get(id)?;
        Some((s.picture.clone(), s.rect))
    }
    /// The latest GPU video surface for a standalone unblended movie layer.
    pub fn video(&self, id: &str) -> Option<Picture> {
        Some(self.videos.get(id)?.picture.clone())
    }
    /// Cached paint plan for slide `i`, if built during this frame's `refresh`.
    pub fn plan(&self, i: usize) -> Option<&[Part]> {
        let (_, _, plans) = self.plans.as_ref()?;
        plans
            .iter()
            .find(|(slide, _)| *slide == i)
            .map(|(_, parts)| parts.as_slice())
    }
    pub fn photo(&self, path: &Path) -> Option<Picture> {
        self.photos.get(path)?.picture.clone()
    }
    pub fn error(&self) -> bool {
        !self.failed.is_empty()
            || !self.failed_sprites.is_empty()
            || !self.failed_videos.is_empty()
            || self.photos.values().any(|p| p.failed)
    }
    /// Whether everything asked for has been drawn.
    pub fn settled(&self) -> bool {
        !self.busy_active
            && !self.busy_bg
            && self.preparing.is_empty()
            && self.preparing_sprites.is_empty()
            && !self.photos.values().any(|p| p.loading)
    }
    /// Whether a slide shows something, and whether it has all the detail it is going to get.
    pub fn shows(&self, deck: &Deck, i: usize) -> (bool, bool) {
        let (mut shown, mut sharp) = (true, true);
        for part in deck.plan(i) {
            let (s, d) = match part {
                Part::Solid(_) => (true, true),
                Part::Photo(idx) => {
                    let p = self.photos.get(&deck.layers[idx].path);
                    (
                        p.is_some_and(|p| p.picture.is_some()),
                        p.is_some_and(|p| p.failed || p.edge > 0 && !p.loading),
                    )
                }
                Part::Video(idx) => {
                    let l = &deck.layers[idx];
                    let trim = l.trim();
                    let failed = self.failed_videos.get(&l.id) == Some(&l.path);
                    let v = self
                        .videos
                        .get(&l.id)
                        .filter(|v| v.path == l.path && v.trim == trim);
                    (v.is_some() || failed, v.is_some() || failed)
                }
                Part::Sprite { layer, request } => {
                    let id = &deck.layers[layer].id;
                    let failed = self.failed_sprites.get(id) == Some(&request);
                    let sp = self.sprites.get(id);
                    (sp.is_some(), failed || sp.is_some_and(|s| s.done))
                }
                Part::Group { key, request, .. } => {
                    let failed = self.failed.get(&key) == Some(&request);
                    let f = self.frames.get(&key);
                    (f.is_some(), failed || f.is_some_and(|f| f.done))
                }
            };
            shown &= s;
            sharp &= d;
        }
        (shown, sharp)
    }
}

impl std::fmt::Debug for Frames {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Frames")
            .field("busy", &(self.busy_active || self.busy_bg))
            .field("clock", &self.started.is_some())
            .field(
                "failed",
                &(self.failed.len() + self.failed_sprites.len() + self.failed_videos.len()),
            )
            .field("composites", &self.shown)
            .finish()
    }
}

fn plans(s: &mut Studio, near: Range<usize>) -> Plans {
    if let Some((revision, range, plans)) = &s.frames.plans
        && *revision == s.revision
        && *range == near
    {
        return plans.clone();
    }
    let plans: Plans = Rc::new(near.clone().map(|i| (i, s.deck.plan(i))).collect());
    s.frames.plans = Some((s.revision, near, plans.clone()));
    plans
}

/// Starts whatever work the current view needs. `tick` also advances movies that are playing.
pub fn refresh(s: &mut Studio, window: &mut Window, cx: &mut Context<Studio>, tick: bool) {
    let visible = s.visible_slides();
    let count = s.deck.slides.len();
    let near = visible.start.saturating_sub(1)..(visible.end + 1).min(count);
    let plans = plans(s, near);
    let shown = s.zoom * window.scale_factor();
    if !tick {
        s.frames.draws += 1;
        tidy(s, &plans, &visible, shown, window, cx);
    }
    // Draw at the size shown, in quarter steps so zooming doesn't redraw continuously.
    let scale = ((shown * 4.).ceil() / 4.).clamp(0.25, 1.);
    let live_text = s.live_text();
    if let Some((i, layer)) = live_text.as_ref().filter(|_| !tick) {
        let alone = |p: &Part| matches!(p, Part::Sprite { layer, .. } if layer == i);
        if plans.iter().any(|(_, parts)| parts.iter().any(alone)) {
            draw_now(s, layer, scale, window);
        }
    }
    let live_text = live_text.map(|(i, _)| i);
    let time = s.frames.time();
    let moving = s.moving_slides();
    let dragged_layer = s
        .drag
        .as_ref()
        .is_some_and(Drag::edits)
        .then(|| s.selection())
        .flatten();

    let collect_slide = |s: &Studio, i: usize, parts: &[Part]| -> Vec<(String, Task)> {
        let mut out = vec![];
        let mut seen_sprites = HashSet::new();
        let mut seen_videos = HashSet::new();
        for part in parts {
            match part {
                Part::Solid(_) | Part::Photo(_) => {}
                Part::Video(idx) => {
                    let l = &s.deck.layers[*idx];
                    let tag = format!("v:{}", l.id);
                    if !seen_videos.insert(l.id.clone())
                        || s.frames.in_flight.contains(&tag)
                        || s.frames.failed_videos.get(&l.id) == Some(&l.path)
                    {
                        continue;
                    }
                    let covered = s
                        .deck
                        .media
                        .iter()
                        .find(|m| m.path == l.path)
                        .map(|m| {
                            let [_, _, pw, ph] = l.cover(m.size[0], m.size[1]);
                            pw.max(ph)
                        })
                        .unwrap_or_else(|| l.w.max(l.h) * l.crop);
                    let edge = video_tier(covered * shown.min(2.));
                    let is_moving = moving.contains(&i)
                        && (s.frames.playing() || s.selection.iter().any(|id| id == &l.id));
                    let trim = l.trim();
                    let existing = s.frames.videos.get(&l.id);
                    let fresh = existing
                        .is_some_and(|v| v.path == l.path && v.trim == trim && v.edge >= edge);
                    if fresh && !(tick && is_moving) {
                        continue;
                    }
                    let stamp = existing.filter(|_| fresh).map_or(0, |v| v.stamp);
                    out.push((
                        tag,
                        Task::Video {
                            id: l.id.clone(),
                            path: l.path.clone(),
                            trim,
                            edge,
                            time: if is_moving { time } else { 0. },
                            stamp,
                        },
                    ));
                }
                Part::Group {
                    key,
                    request,
                    layers,
                } => {
                    let tag = format!("g:{key}");
                    if s.frames.in_flight.contains(&tag)
                        || s.frames.failed.get(key) == Some(request)
                    {
                        continue;
                    }
                    let is_moving = request.animated && moving.contains(&i);
                    let is_dragged = dragged_layer.is_some_and(|idx| layers.contains(&idx));
                    let live = is_moving || is_dragged;
                    let frame = s.frames.frames.get(key);
                    let translated = is_dragged
                        && !request.animated
                        && frame.is_some_and(|f| {
                            f.scale >= scale
                                && (f.done || s.frames.preparing.contains(key))
                                && f.snap
                                    .as_ref()
                                    .is_some_and(|sn| sn.translation(&s.deck, layers).is_some())
                        });
                    let fresh = translated
                        || frame.is_some_and(|f| {
                            f.request == *request
                                && f.scale >= scale
                                && (live || !f.live)
                                && (f.done || s.frames.preparing.contains(key))
                        });
                    if fresh && !(tick && is_moving) {
                        continue;
                    }
                    let stamp = frame.filter(|_| fresh).map_or(0, |f| f.stamp);
                    let prepared = s.frames.prepared.get(key);
                    let prepared = prepared.is_some_and(|(r, at)| r == request && *at >= scale);
                    // Only a settled picture can be shifted. Holding on to a live one's layers
                    // would make every step of a drag copy them.
                    let snap = (!request.animated && !live)
                        .then(|| GroupSnap::capture(&s.deck, i, layers))
                        .flatten();
                    out.push((
                        tag,
                        Task::Group {
                            key: key.clone(),
                            request: request.clone(),
                            live,
                            prepared,
                            stamp,
                            snap,
                        },
                    ));
                }
                Part::Sprite { layer, .. } if live_text == Some(*layer) => {}
                Part::Sprite { layer, request } => {
                    let id = &s.deck.layers[*layer].id;
                    let tag = format!("s:{id}");
                    if !seen_sprites.insert(id.clone())
                        || s.frames.in_flight.contains(&tag)
                        || s.frames.failed_sprites.get(id) == Some(request)
                    {
                        continue;
                    }
                    let sp = s.frames.sprites.get(id);
                    let fresh = sp.is_some_and(|f| {
                        f.request == *request
                            && f.scale >= scale
                            && (f.done || s.frames.preparing_sprites.contains(id))
                    });
                    if fresh {
                        continue;
                    }
                    let prepared = s.frames.prepared_sprites.get(id);
                    let prepared = prepared.is_some_and(|(r, at)| r == request && *at >= scale);
                    out.push((
                        tag,
                        Task::Sprite {
                            id: id.clone(),
                            request: request.clone(),
                            prepared,
                        },
                    ));
                }
            }
        }
        out
    };

    // The active slide has its own lane, so it never waits for the others.
    if !s.frames.busy_active
        && let Some((_, parts)) = plans.iter().find(|(i, _)| *i == s.active)
    {
        let batch = collect_slide(s, s.active, parts);
        if !batch.is_empty() {
            spawn_batch(s, batch, true, time, scale, window, cx);
        }
    }

    if s.frames.busy_bg {
        return;
    }
    // Movies on other slides in view play along with the active slide's, which never rests.
    if tick {
        let mut batch: Vec<(String, Task)> = vec![];
        for (i, parts) in plans.iter() {
            if *i != s.active && moving.contains(i) {
                for task in collect_slide(s, *i, parts) {
                    // A layer across a seam is on both slides.
                    if !batch.iter().any(|(tag, _)| *tag == task.0) {
                        batch.push(task);
                    }
                }
            }
        }
        if !batch.is_empty() {
            spawn_batch(s, batch, false, time, scale, window, cx);
            return;
        }
    }
    // Then other slides in view, then those next to them, one at a time from the nearest, once
    // the active slide is done.
    if s.frames.busy_active {
        return;
    }
    let mut others: Vec<_> = plans.iter().filter(|(i, _)| *i != s.active).collect();
    others.sort_by_key(|(i, _)| (!visible.contains(i), i.abs_diff(s.active), *i < s.active));
    for (i, parts) in others {
        let batch = collect_slide(s, *i, parts);
        if !batch.is_empty() {
            spawn_batch(s, batch, false, time, scale, window, cx);
            return;
        }
    }
    warm(s, window, cx);
}

fn spawn_batch(
    s: &mut Studio,
    batch: Vec<(String, Task)>,
    active_lane: bool,
    time: f64,
    scale: f32,
    window: &Window,
    cx: &mut Context<Studio>,
) {
    if active_lane {
        s.frames.busy_active = true;
    } else {
        s.frames.busy_bg = true;
    }
    let mut tags = Vec::with_capacity(batch.len());
    let mut tasks = Vec::with_capacity(batch.len());
    for (tag, task) in batch {
        s.frames.in_flight.insert(tag.clone());
        tags.push(tag);
        tasks.push(task);
    }
    let session = s.frames.session;
    let asked = Instant::now();
    let job = cx.background_spawn(async move {
        tasks
            .into_iter()
            .map(|task| match task {
                Task::Group {
                    key,
                    request,
                    live,
                    prepared,
                    mut stamp,
                    snap,
                } => {
                    let result = backend::picture(&request, time, scale, live, &mut stamp);
                    Done::Group {
                        key,
                        request,
                        live,
                        prepared,
                        stamp,
                        snap,
                        result,
                    }
                }
                Task::Sprite {
                    id,
                    request,
                    prepared,
                } => {
                    let result = backend::sprite(&request, scale);
                    Done::Sprite {
                        id,
                        request,
                        prepared,
                        result,
                    }
                }
                Task::Video {
                    id,
                    path,
                    trim,
                    edge,
                    time,
                    mut stamp,
                } => {
                    let result = backend::video_frame(&path, trim, edge, time, &mut stamp);
                    Done::Video {
                        id,
                        path,
                        trim,
                        edge,
                        stamp,
                        result,
                    }
                }
            })
            .collect::<Vec<_>>()
    });
    cx.spawn_in(window, async move |view, cx| {
        let drawn = job.await;
        view.update_in(cx, |s, window, cx| {
            if s.frames.session != session {
                return;
            }
            if active_lane {
                s.frames.busy_active = false;
            } else {
                s.frames.busy_bg = false;
            }
            for tag in tags {
                s.frames.in_flight.remove(&tag);
            }
            let live_text = s.live_text().map(|(_, l)| l.id);
            let mut changed = false;
            for done in drawn {
                match done {
                    Done::Group {
                        key,
                        request,
                        live,
                        prepared,
                        stamp,
                        snap,
                        result,
                    } => match result {
                        Ok(None) => {}
                        // A frame the user has already edited past still beats an older one.
                        Ok(Some((picture, sharp))) => {
                            if !sharp && !prepared {
                                prepare(s, &key, &request, scale, window, cx);
                            }
                            let relocated = s.frames.relocated.remove(&key);
                            if !sharp
                                && !prepared
                                && relocated
                                && let Some(old) = s.frames.frames.get_mut(&key)
                                && old.scale >= scale
                            {
                                (old.request, old.live, old.done) = (request, live, false);
                                picture.retire(window);
                                continue;
                            }
                            changed = true;
                            s.frames.shown += 1;
                            if let Some(times) = &mut s.frames.times {
                                times.push(asked.elapsed().as_secs_f64() * 1000.);
                            }
                            s.frames.failed.remove(&key);
                            let frame = Frame {
                                request,
                                picture,
                                scale,
                                stamp,
                                live,
                                done: sharp || prepared,
                                snap,
                            };
                            if let Some(old) = s.frames.frames.insert(key, frame) {
                                old.picture.retire(window);
                            }
                        }
                        Err(e) => {
                            changed = true;
                            s.say(format!("{e:#}"));
                            s.frames.failed.insert(key, request);
                        }
                    },
                    // It has been drawn since, with newer text.
                    Done::Sprite { id, .. } if live_text.as_ref() == Some(&id) => {}
                    Done::Sprite {
                        id,
                        request,
                        prepared,
                        result,
                    } => match result {
                        Ok((picture, rect, sharp)) => {
                            if !sharp && !prepared {
                                prepare_sprite(s, &id, &request, scale, window, cx);
                            }
                            let relocated = s.frames.relocated.remove(&id);
                            if !sharp
                                && !prepared
                                && relocated
                                && let Some(old) = s.frames.sprites.get_mut(&id)
                                && old.scale >= scale
                            {
                                (old.request, old.done) = (request, false);
                                picture.retire(window);
                                continue;
                            }
                            changed = true;
                            s.frames.shown += 1;
                            if let Some(times) = &mut s.frames.times {
                                times.push(asked.elapsed().as_secs_f64() * 1000.);
                            }
                            s.frames.failed_sprites.remove(&id);
                            let sprite = SpriteFrame {
                                request,
                                picture,
                                rect,
                                scale,
                                done: sharp || prepared,
                            };
                            if let Some(old) = s.frames.sprites.insert(id, sprite) {
                                old.picture.retire(window);
                            }
                        }
                        Err(e) => {
                            changed = true;
                            s.say(format!("{e:#}"));
                            s.frames.failed_sprites.insert(id, request);
                        }
                    },
                    Done::Video {
                        id,
                        path,
                        trim,
                        edge,
                        stamp,
                        result,
                    } => match result {
                        Ok(None) => {
                            if stamp == 0 {
                                // Audio-only or unplayable movie: stop retrying without an error banner.
                                s.frames.failed_videos.insert(id, path);
                            }
                        }
                        Ok(Some(picture)) => {
                            changed = true;
                            s.frames.shown += 1;
                            if let Some(times) = &mut s.frames.times {
                                times.push(asked.elapsed().as_secs_f64() * 1000.);
                            }
                            s.frames.failed_videos.remove(&id);
                            let frame = VideoFrame {
                                path,
                                trim,
                                edge,
                                picture,
                                stamp,
                            };
                            if let Some(old) = s.frames.videos.insert(id, frame) {
                                old.picture.retire(window);
                            }
                        }
                        Err(e) => {
                            changed = true;
                            s.say(format!("{e:#}"));
                            s.frames.failed_videos.insert(id, path);
                        }
                    },
                }
            }
            if changed {
                cx.notify();
            } else {
                refresh(s, window, cx, false);
            }
        })
        .ok();
    })
    .detach();
}

/// Draws a text layer before returning, which takes a millisecond or two.
fn draw_now(s: &mut Studio, layer: &Layer, scale: f32, window: &mut Window) {
    let request = s.deck.sprite_request(layer);
    let old = s.frames.sprites.get(&layer.id);
    if old.is_some_and(|f| f.request == request && f.scale >= scale) {
        return;
    }
    let Ok((picture, rect, _)) = backend::sprite(&request, scale) else {
        return;
    };
    s.frames.shown += 1;
    let sprite = SpriteFrame {
        request,
        picture,
        rect,
        scale,
        done: true,
    };
    if let Some(old) = s.frames.sprites.insert(layer.id.clone(), sprite) {
        old.picture.retire(window);
    }
}

/// Decodes everything a composite group needs, then draws it again.
fn prepare(
    s: &mut Studio,
    key: &str,
    request: &Request,
    scale: f32,
    window: &Window,
    cx: &mut Context<Studio>,
) {
    if !s.frames.preparing.insert(key.to_owned()) {
        return;
    }
    let (key, request, time) = (key.to_owned(), request.clone(), s.frames.time());
    let session = s.frames.session;
    let job = cx.background_spawn(async move {
        backend::prepare(&request, time, scale);
        request
    });
    cx.spawn_in(window, async move |view, cx| {
        let request = job.await;
        view.update_in(cx, |s, window, cx| {
            if s.frames.session == session {
                s.frames.preparing.remove(&key);
                s.frames.prepared.insert(key, (request, scale));
                refresh(s, window, cx, false);
            }
        })
        .ok();
    })
    .detach();
}

/// Decodes what a standalone layer sprite's draft lacked, then draws it again.
fn prepare_sprite(
    s: &mut Studio,
    id: &str,
    request: &SpriteRequest,
    scale: f32,
    window: &Window,
    cx: &mut Context<Studio>,
) {
    if !s.frames.preparing_sprites.insert(id.to_owned()) {
        return;
    }
    let (id, request) = (id.to_owned(), request.clone());
    let session = s.frames.session;
    let job = cx.background_spawn(async move {
        backend::prepare_sprite(&request, scale);
        request
    });
    cx.spawn_in(window, async move |view, cx| {
        let request = job.await;
        view.update_in(cx, |s, window, cx| {
            if s.frames.session == session {
                s.frames.preparing_sprites.remove(&id);
                s.frames.prepared_sprites.insert(id, (request, scale));
                refresh(s, window, cx, false);
            }
        })
        .ok();
    })
    .detach();
}

/// Once the view is complete, reads every other photo at a small size, nearest slides first.
fn warm(s: &mut Studio, window: &Window, cx: &mut Context<Studio>) {
    if s.frames.warmed || s.deck.layers.is_empty() || !s.frames.settled() {
        return;
    }
    s.frames.warmed = true;
    let session = s.frames.session;
    let mut media: Vec<_> = {
        let shown =
            |l: &&Layer| l.visible && l.kind == Kind::Image && !l.path.as_os_str().is_empty();
        s.deck.layers.iter().filter(shown).collect()
    };
    media.sort_by_key(|l| l.slide.abs_diff(s.active));
    let media: Vec<_> = media
        .iter()
        .map(|l| (l.path.clone(), l.kind == Kind::Video))
        .collect();
    cx.spawn_in(window, async move |view, cx| {
        for (path, video) in media {
            cx.background_spawn(async move { backend::warm(&path, video) })
                .await;
            if !view
                .read_with(cx, |s, _| s.frames.session == session)
                .unwrap_or(false)
            {
                return;
            }
        }
    })
    .detach();
}

/// Loads the photos in view and lets go of pictures that aren't needed.
fn tidy(
    s: &mut Studio,
    plans: &Plans,
    visible: &Range<usize>,
    shown: f32,
    window: &mut Window,
    cx: &mut Context<Studio>,
) {
    let mut keep_groups: HashSet<&str> = HashSet::new();
    let mut keep_sprites: HashSet<&str> = HashSet::new();
    let mut keep_videos: HashSet<&str> = HashSet::new();
    // Map photo path -> (required edge, priority: 0 = active slide, 1 = other visible, 2 = neighbor).
    let mut needed: HashMap<PathBuf, (u32, u8)> = HashMap::new();
    for (slide_idx, parts) in plans.iter() {
        let prio = if *slide_idx == s.active {
            0
        } else if visible.contains(slide_idx) {
            1
        } else {
            2
        };
        for part in parts {
            match part {
                Part::Solid(_) => {}
                Part::Group { key, .. } => {
                    keep_groups.insert(key.as_str());
                }
                Part::Sprite { layer, .. } => {
                    keep_sprites.insert(s.deck.layers[*layer].id.as_str());
                }
                Part::Video(idx) => {
                    keep_videos.insert(s.deck.layers[*idx].id.as_str());
                }
                Part::Photo(idx) => {
                    let l = &s.deck.layers[*idx];
                    let covered = s
                        .deck
                        .media
                        .iter()
                        .find(|m| m.path == l.path)
                        .map(|m| {
                            let [_, _, pw, ph] = l.cover(m.size[0], m.size[1]);
                            pw.max(ph)
                        })
                        .unwrap_or_else(|| l.w.max(l.h) * l.crop);
                    let tier = photo_tier(covered * shown.min(2.));
                    let entry = needed.entry(l.path.clone()).or_insert((0, 2));
                    entry.0 = entry.0.max(tier);
                    entry.1 = entry.1.min(prio);
                }
            }
        }
    }
    let mut retired = vec![];
    s.frames
        .failed
        .retain(|id, _| keep_groups.contains(id.as_str()));
    s.frames
        .prepared
        .retain(|id, _| keep_groups.contains(id.as_str()));
    let old = s
        .frames
        .frames
        .extract_if(|id, _| !keep_groups.contains(id.as_str()));
    let mut evicted_slide = false;
    for (_, frame) in old {
        evicted_slide = true;
        retired.push(frame.picture);
    }

    s.frames
        .failed_sprites
        .retain(|id, _| keep_sprites.contains(id.as_str()));
    s.frames
        .prepared_sprites
        .retain(|id, _| keep_sprites.contains(id.as_str()));
    let old_sprites = s
        .frames
        .sprites
        .extract_if(|id, _| !keep_sprites.contains(id.as_str()));
    retired.extend(old_sprites.map(|(_, sprite)| sprite.picture));
    s.frames
        .failed_videos
        .retain(|id, _| keep_videos.contains(id.as_str()));
    let old_videos = s
        .frames
        .videos
        .extract_if(|id, _| !keep_videos.contains(id.as_str()));
    retired.extend(old_videos.map(|(_, video)| video.picture));
    if evicted_slide {
        backend::trim_cache();
    }

    s.frames
        .photos
        .retain(|path, p| !p.failed || needed.contains_key(path));
    let mut loading = s.frames.photos.values().filter(|p| p.loading).count();
    let mut order: Vec<(&PathBuf, u32, u8)> = needed
        .iter()
        .map(|(path, &(edge, prio))| (path, edge, prio))
        .collect();
    order.sort_by_key(|&(_, _, prio)| prio);
    for (path, edge, prio) in order {
        let photo = s.frames.photos.entry(path.clone()).or_default();
        photo.used = Some(Instant::now());
        if photo.loading || photo.failed || photo.edge >= edge {
            continue;
        }
        // Active-slide photos always get priority and two extra decode slots so neighbors never starve them.
        let limit = if prio == 0 { 6 } else { 4 };
        if loading < limit {
            loading += 1;
            let has_picture = photo.picture.is_some();
            photo.loading = true;
            load_photo(
                path.clone(),
                edge,
                has_picture,
                s.frames.session,
                window,
                cx,
            );
        }
    }
    let size = |p: &Photo| p.picture.as_ref().map_or(0, Picture::bytes);
    let mut total: usize = s.frames.photos.values().map(size).sum();
    while total > PHOTO_BUDGET {
        let oldest = s
            .frames
            .photos
            .iter()
            .filter(|(path, p)| p.picture.is_some() && !p.loading && !needed.contains_key(*path))
            .min_by_key(|(_, p)| p.used)
            .map(|(path, _)| path.clone());
        let Some(photo) = oldest.and_then(|path| s.frames.photos.remove(&path)) else {
            break;
        };
        total -= size(&photo);
        retired.extend(photo.picture);
    }
    for picture in retired {
        picture.retire(window);
    }
}

fn load_photo(
    path: PathBuf,
    edge: u32,
    has_picture: bool,
    session: u64,
    window: &Window,
    cx: &mut Context<Studio>,
) {
    let files = [path.clone(), path.clone()];
    cx.spawn_in(window, async move |view, cx| {
        let [quick, full] = files;
        let early =
            (!has_picture).then(|| cx.background_spawn(async move { backend::glimpse(&quick) }));
        let job = cx.background_spawn(async move { backend::still(&full, edge) });
        if let Some(early) = early
            && let Some(early) = early.await
        {
            view.update_in(cx, |s, _, cx| {
                if s.frames.session == session {
                    let photo = s.frames.photos.entry(path.clone()).or_default();
                    photo.picture.get_or_insert(early);
                    cx.notify();
                }
            })
            .ok();
        }
        let result = job.await;
        view.update_in(cx, |s, window, cx| {
            if s.frames.session != session {
                return;
            }
            let photo = s.frames.photos.entry(path).or_default();
            photo.loading = false;
            photo.edge = edge;
            match result {
                Ok(picture) => {
                    if let Some(old) = photo.picture.replace(picture) {
                        old.retire(window);
                    }
                }
                Err(e) => {
                    photo.failed = true;
                    s.say(format!("{e:#}"));
                }
            }
            cx.notify();
        })
        .ok();
    })
    .detach();
}

/// Starts or stops the movie clock to suit the selection, each time the window draws. Nothing runs while movies are still.
pub fn animate(s: &mut Studio, window: &Window, cx: &mut Context<Studio>) {
    s.frames.unseen = 0;
    let moving = !s.moving_slides().is_empty();
    if moving == s.frames.started.is_some() {
        return;
    }
    s.frames.elapsed = s.frames.time();
    s.frames.started = moving.then(Instant::now);
    let Some(run) = s.frames.started else { return };
    cx.spawn_in(window, async move |view, cx| {
        loop {
            let running = view.update_in(cx, |s, window, cx| {
                if s.frames.started != Some(run) {
                    return false;
                }
                s.frames.unseen += 1;
                if s.frames.unseen > 60 {
                    // Nobody can see the window. Drawing it again restarts the clock.
                    s.frames.elapsed = s.frames.time();
                    s.frames.started = None;
                    return false;
                }
                refresh(s, window, cx, true);
                true
            });
            if !matches!(running, Ok(true)) {
                break;
            }
            cx.background_executor()
                .timer(Duration::from_millis(16))
                .await;
        }
    })
    .detach();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn photo_tiers_match_rendered_pixels() {
        assert_eq!(photo_tier(400.), 512);
        assert_eq!(photo_tier(512.), 512);
        assert_eq!(photo_tier(988.), 1024);
        assert_eq!(photo_tier(1101.), 1536);
        assert_eq!(photo_tier(1600.), 2048);
        assert_eq!(photo_tier(2160.), 2560);
        assert_eq!(photo_tier(8000.), 4096);
        assert_eq!(video_tier(1080.), 1080);
        assert_eq!(video_tier(1100.), 1440);
    }

    #[test]
    fn group_snap_reuses_uniform_translation_and_rejects_uncovered_clip_or_single_move() {
        let mut deck = Deck::new();
        let mut a = Layer::new("a.jpg".into());
        (a.id, a.slide, a.x, a.y, a.w, a.h) = ("a".into(), 0, 0., 0., 1080., 700.);
        let mut b = Layer::new("b.jpg".into());
        (b.id, b.slide, b.x, b.y, b.w, b.h) = ("b".into(), 0, 0., 500., 1080., 850.);
        b.seam = Some(Arc::new(serde_json::json!({
            "targetLayerID": "a",
            "edge": "top",
            "analysis": {"foreground": {"x": 0.0, "y": 500.0}, "background": {"x": 0.0, "y": 0.0}, "sameScene": false}
        })));
        deck.layers = vec![a, b];

        let snap = GroupSnap::capture(&deck, 0, &[0, 1]).unwrap();
        // Moving both layers together (even with rebased analysis bounds) reuses the cached frame.
        deck.layers[0].x += 40.;
        deck.layers[0].y -= 25.;
        deck.layers[1].x += 40.;
        deck.layers[1].y -= 25.;
        let seam = Arc::make_mut(deck.layers[1].seam.as_mut().unwrap());
        seam["analysis"]["foreground"]["x"] = serde_json::json!(40.0);
        seam["analysis"]["foreground"]["y"] = serde_json::json!(475.0);
        seam["analysis"]["background"]["x"] = serde_json::json!(40.0);
        seam["analysis"]["background"]["y"] = serde_json::json!(-25.0);
        assert_eq!(snap.translation(&deck, &[0, 1]), Some([40., -25.]));

        // Moving only one layer changes the seam and must recomposite.
        deck.layers[1].y += 5.;
        assert_eq!(snap.translation(&deck, &[0, 1]), None);

        // Moving a previously off-slide layer back onto the slide uncovers clipped pixels.
        deck.layers[0].x = -30.;
        deck.layers[0].y = 0.;
        deck.layers[1].x = -30.;
        deck.layers[1].y = 500.;
        let clipped = GroupSnap::capture(&deck, 0, &[0, 1]).unwrap();
        deck.layers[0].x += 20.;
        deck.layers[1].x += 20.;
        assert_eq!(clipped.translation(&deck, &[0, 1]), None);
    }
}
