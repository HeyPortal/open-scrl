//! The document: slides side by side on one horizontal canvas, and the layers on them.
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
};

/// The part of a layer's video that plays, in seconds of the original file.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct VideoTrim {
    pub start: f64,
    pub end: f64,
}
/// Shortest clip the trimmer allows, in seconds (matches `ClipRange.minimumLength`).
pub const MIN_CLIP_LENGTH: f64 = 0.1;

impl VideoTrim {
    /// Reads a valid trim from JSON. Matches `ProjectFile.swift`'s layer decoding.
    pub fn from_json(value: &Value) -> Option<Self> {
        let (start, end) = (value["start"].as_f64()?, value["end"].as_f64()?);
        (start.is_finite() && end.is_finite() && start >= 0. && end > start)
            .then_some(Self { start, end })
    }
    pub fn to_json(self) -> Value {
        json!({"start": self.start, "end": self.end})
    }
    /// Playable `[start, end]` in seconds. Matches `ClipRange.init(_:duration:)`.
    pub fn resolve(trim: Option<Self>, duration: f64) -> (f64, f64) {
        let full = if duration.is_finite() && duration > 0. {
            duration
        } else {
            0.
        };
        let Some(t) = trim.filter(|t| t.start.is_finite() && t.end.is_finite()) else {
            return (0., full);
        };
        let start = t.start.max(0.);
        let end = if full > 0. { full.min(t.end) } else { t.end };
        if end - start < MIN_CLIP_LENGTH / 2. {
            return (0., full);
        }
        (start, end)
    }
    /// What to store for a trim against `duration`: `None` when it covers the whole video.
    /// Matches `ClipRange.trim(of:)`.
    pub fn normalize(trim: Option<Self>, duration: f64) -> Option<Self> {
        let t = trim?;
        if !t.start.is_finite() || !t.end.is_finite() || t.start < 0. || t.end <= t.start {
            return None;
        }
        if duration.is_finite() && duration > 0. {
            let (start, end) = Self::resolve(Some(t), duration);
            if start < 0.001 && end > duration - 0.001 {
                return None;
            }
            return Some(Self {
                start: (start * 1000.).round() / 1000.,
                end: (end * 1000.).round() / 1000.,
            });
        }
        Some(Self {
            start: (t.start * 1000.).round() / 1000.,
            end: (t.end * 1000.).round() / 1000.,
        })
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Kind {
    Image,
    Video,
    Text,
    Shape,
}
impl Kind {
    pub fn label(self) -> &'static str {
        match self {
            Self::Image => "image",
            Self::Video => "video",
            Self::Text => "text",
            Self::Shape => "shape",
        }
    }
    pub fn media(self) -> bool {
        matches!(self, Self::Image | Self::Video)
    }
}

#[derive(Clone)]
struct SavedLayer {
    id: String,
    name: String,
    visible: bool,
    locked: bool,
    geo: [f32; 9],
    seam: Option<Arc<Value>>,
    data: Arc<Value>,
    path: PathBuf,
}

#[derive(Clone)]
pub struct Layer {
    pub id: String,
    /// The saved layer this came from, which keeps everything not stored here.
    pub base: Option<String>,
    pub name: String,
    pub kind: Kind,
    pub path: PathBuf,
    pub slide: usize,
    pub visible: bool,
    pub locked: bool,
    /// Drawn as just a cropped photo: no mask, corner, border or shadow.
    pub plain: bool,
    pub seam: Option<Arc<Value>>,
    /// Position on the whole canvas, so a layer can span slides.
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub angle: f32,
    pub opacity: f32,
    pub crop: f32,
    pub offset: [f32; 2],
    /// Complete flat saved/edited layer JSON (ProjectFile.swift keys, plus unknown keys).
    pub data: Arc<Value>,
    saved: Option<SavedLayer>,
}
#[derive(Clone)]
pub struct Slide {
    pub id: String,
    base: Option<String>,
    pub color: u32,
    /// The background is one opaque color.
    pub plain: bool,
    pub background: Arc<Value>,
    saved_bg: Option<Arc<Value>>,
    /// Original slide JSON, kept so `grid` and unknown slide keys survive Save a Copy.
    pub saved_record: Option<Arc<Value>>,
}
/// Where a library item came from, as `MediaOrigin` in the Mac app records it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Origin {
    /// Copied into the project by an older version, with nothing to link to.
    Copied,
    /// A file that stays where it is.
    File(PathBuf),
    /// An item in this Mac's Photos library, by its local identifier.
    Photos(String),
    /// Pasted, or from somewhere files don't last. Saved only while it's on a slide.
    Pasted,
}
impl Default for Origin {
    fn default() -> Self {
        Self::File(PathBuf::new())
    }
}
impl Origin {
    pub fn of(asset: &Value) -> Self {
        let origin = &asset["origin"];
        let text = |key: &str| origin[key].as_str().unwrap_or_default();
        match text("kind") {
            "file" => Self::File(text("path").into()),
            "photos" => Self::Photos(text("photosID").into()),
            "pasted" => Self::Pasted,
            _ => Self::Copied,
        }
    }
    /// A save can keep the link alone when the original can't be read.
    pub fn linked(&self) -> bool {
        matches!(self, Self::File(_) | Self::Photos(_))
    }
}
#[derive(Clone, Default)]
pub struct Media {
    pub id: String,
    pub name: String,
    /// What to read. Empty until a linked original is found or comes from Photos.
    pub path: PathBuf,
    pub video: bool,
    pub size: [f32; 2],
    /// How long it plays, in seconds. Zero for photos.
    pub duration: f64,
    pub origin: Origin,
    /// What finds a linked file after it's moved or renamed, as projects record it.
    pub bookmark: Option<String>,
    /// Its type, and its length when the project was saved or it was added.
    pub mime: String,
    pub bytes: u64,
}
impl Media {
    /// True for real video files, false for photos and animated images (GIF/APNG/WebP).
    pub fn is_video_clip(&self) -> bool {
        self.video
            && !self.mime.starts_with("image/")
            && !self.mime.contains("gif")
            && !self.path.extension().is_some_and(|e| {
                ["gif", "png", "webp", "apng", "heic", "heif"]
                    .iter()
                    .any(|x| e.eq_ignore_ascii_case(x))
            })
    }
    /// How a project file records where it came from.
    pub fn origin_json(&self) -> Value {
        let file = match &self.origin {
            Origin::Copied => return Value::Null,
            Origin::Photos(id) => return json!({"kind": "photos", "photosID": id}),
            Origin::Pasted => return json!({"kind": "pasted"}),
            Origin::File(original) if !original.as_os_str().is_empty() => original.clone(),
            Origin::File(_) => { self.path.canonicalize() }.unwrap_or_else(|_| self.path.clone()),
        };
        let mut json = json!({"kind": "file", "path": file});
        if let Some(bookmark) = &self.bookmark {
            json["bookmark"] = json!(bookmark);
        }
        json
    }
}
#[derive(Clone)]
pub struct Deck {
    pub name: String,
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub format: String,
    pub project: Option<PathBuf>,
    pub w: u32,
    pub h: u32,
    pub slides: Vec<Slide>,
    pub layers: Vec<Layer>,
    pub media: Arc<Vec<Media>>,
    /// Original `project.json` when opened, so Save preserves unknown fields and assets.
    pub saved_doc: Option<Arc<Value>>,
    /// Disk fingerprint captured when opened, used by Save to refuse overwriting external edits.
    pub opened_stamp: Option<crate::save::DiskStamp>,
    /// Layers and effects this platform's renderer leaves out.
    pub skipped: usize,
    pub effects: usize,
}

/// Everything that decides a slide's pixels. Equal requests draw equal slides.
#[derive(Clone, Debug, PartialEq)]
pub struct Request {
    pub json: String,
    pub w: u32,
    pub h: u32,
    pub animated: bool,
    /// Includes the layers. Otherwise it is the background alone, under photos GPUI places.
    pub full: bool,
}

/// Position-independent render request for one standalone static layer (text, shape, rotated/masked/
/// shadowed/translucent photo). Equal requests draw equal layer sprites anywhere on the canvas.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct SpriteRequest {
    pub json: String,
}

/// One paint step for a slide, in bottom-to-top order.
#[derive(Clone, Debug, PartialEq)]
pub enum Part {
    /// Solid opaque slide background, painted directly by GPUI.
    Solid(u32),
    /// Plain photo (including optional rounded corners and inner rect border), painted directly by GPUI.
    Photo(usize),
    /// Standalone unblended movie placed directly by GPUI as a GPU video surface.
    Video(usize),
    /// Standalone static layer rendered once at `(0, 0)` and placed by GPUI.
    Sprite {
        layer: usize,
        request: SpriteRequest,
    },
    /// Slide-sized composite (non-plain background, seam-blend group, or video group).
    Group {
        key: String,
        request: Request,
        layers: Vec<usize>,
    },
}

/// Ten-character lowercase alphanumeric identifier, matching `UID.make()` in the Mac app.
pub fn uid() -> String {
    const ALPHABET: &[u8] = b"0123456789abcdefghijklmnopqrstuvwxyz";
    static NEXT: AtomicUsize = AtomicUsize::new(1);
    let n = NEXT.fetch_add(1, Ordering::Relaxed) as u64;
    let t = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos() as u64);
    let mut x = t ^ (u64::from(std::process::id()) << 32) ^ n.wrapping_mul(0x9e37_79b9_7f4a_7c15);
    let mut out = String::with_capacity(10);
    for _ in 0..10 {
        x = x.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = x;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^= z >> 31;
        out.push(ALPHABET[(z % ALPHABET.len() as u64) as usize] as char);
    }
    out
}
#[cfg(test)]
fn unique(prefix: &str) -> String {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    format!("{prefix}-{}", NEXT.fetch_add(1, Ordering::Relaxed))
}
/// Movies and GIFs: media that plays, and exports as video.
pub fn is_video(path: &Path) -> bool {
    is_movie(path)
        || path
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("gif"))
}
/// Hardware-decoded movie container (excludes animated images such as GIF/APNG/WebP).
pub fn is_movie(path: &Path) -> bool {
    path.extension().is_some_and(|e| {
        ["mov", "mp4", "m4v"]
            .iter()
            .any(|v| e.eq_ignore_ascii_case(v))
    })
}
/// Parses #rgb, #rgba, #rrggbb and #rrggbbaa into 0xrrggbbaa.
pub fn rgba_hex(text: &str) -> Option<u32> {
    let hex = text.trim().trim_start_matches('#');
    if !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let wide: String = match hex.len() {
        3 | 4 => hex.chars().flat_map(|c| [c, c]).collect(),
        6 | 8 => hex.into(),
        _ => return None,
    };
    let rgb = u32::from_str_radix(&wide[..6], 16).ok()?;
    let alpha = if wide.len() == 8 {
        u32::from_str_radix(&wide[6..], 16).ok()?
    } else {
        0xff
    };
    Some((rgb << 8) | alpha)
}
/// Parses #rgb, #rgba, #rrggbb and #rrggbbaa into a color and whether it is opaque.
fn color(text: &str) -> Option<(u32, bool)> {
    let c = rgba_hex(text)?;
    Some((c >> 8, (c & 0xff) == 0xff))
}
fn bg_info(bg: &Value) -> (u32, bool) {
    let parsed = bg["color"].as_str().and_then(color);
    (
        parsed.map_or(0xffffff, |c| c.0),
        bg["kind"] == "solid" && parsed.is_none_or(|c| c.1),
    )
}
fn geo_close(a: &[f32; 9], b: &[f32; 9]) -> bool {
    (0..5).all(|i| (a[i] - b[i]).abs() < 0.01) && (5..9).all(|i| (a[i] - b[i]).abs() < 1e-4)
}
fn geo_shape_close(a: &[f32; 9], b: &[f32; 9]) -> bool {
    (2..5).all(|i| (a[i] - b[i]).abs() < 0.01) && (5..9).all(|i| (a[i] - b[i]).abs() < 1e-4)
}

impl Slide {
    pub fn blank() -> Self {
        Self {
            id: uid(),
            base: None,
            color: 0xffffff,
            plain: true,
            background: Arc::new(json!({"kind": "solid", "color": "#ffffff"})),
            saved_bg: None,
            saved_record: None,
        }
    }
    pub fn set_background(&mut self, bg: Value) {
        let (c, plain) = bg_info(&bg);
        self.color = c;
        self.plain = plain;
        self.background = Arc::new(bg);
    }
    pub fn background_changed(&self) -> bool {
        match &self.saved_bg {
            Some(saved) => !Arc::ptr_eq(saved, &self.background) && *saved != self.background,
            None => self.background["kind"] != "solid" || !self.plain || self.color != 0xffffff,
        }
    }
    pub fn background_asset_id(&self) -> Option<&str> {
        (self.background["kind"] == "image")
            .then(|| self.background["assetId"].as_str())
            .flatten()
    }
}
impl Layer {
    pub fn new(path: PathBuf) -> Self {
        let name = path
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned();
        let id = uid();
        let kind = if is_video(&path) {
            Kind::Video
        } else {
            Kind::Image
        };
        let data = Arc::new(json!({
            "id": id,
            "kind": "image",
            "name": name,
            "x": 0.0,
            "y": 0.0,
            "width": 1080.0,
            "height": 1350.0,
            "rotation": 0.0,
            "opacity": 1.0,
            "visible": true,
            "locked": false,
            "assetId": Value::Null,
            "cornerRadius": 0.0,
            "cropOffsetX": 0.0,
            "cropOffsetY": 0.0,
            "cropScale": 1.0,
            "mask": "rect",
            "stroke": "#ffffff",
            "strokeWidth": 0.0,
        }));
        let mut layer = Self {
            id,
            base: None,
            name,
            kind,
            path,
            slide: 0,
            visible: true,
            locked: false,
            plain: true,
            seam: None,
            x: 0.,
            y: 0.,
            w: 1080.,
            h: 1350.,
            angle: 0.,
            opacity: 1.,
            crop: 1.,
            offset: [0.; 2],
            data,
            saved: None,
        };
        layer.refresh_plain();
        layer
    }
    /// Builds a new centered photo or video layer for a media item.
    pub fn from_media(m: &Media, slide: usize, deck_w: f32, deck_h: f32) -> Self {
        let mut l = Self::new(m.path.clone());
        l.name = m.name.clone();
        if m.video {
            l.kind = Kind::Video;
        }
        let k = (deck_w / m.size[0]).min(deck_h / m.size[1]) * 0.7;
        (l.w, l.h) = ((m.size[0] * k).max(8.), (m.size[1] * k).max(8.));
        l.slide = slide;
        l.x = (slide as f32 + 0.5) * deck_w - l.w / 2.;
        l.y = (deck_h - l.h) / 2.;
        if let Some(obj) = Arc::make_mut(&mut l.data).as_object_mut() {
            obj.insert("name".into(), json!(l.name));
            obj.insert("assetId".into(), json!(m.id));
            obj.insert("x".into(), json!(f64::from(l.x - slide as f32 * deck_w)));
            obj.insert("y".into(), json!(f64::from(l.y)));
            obj.insert("width".into(), json!(f64::from(l.w)));
            obj.insert("height".into(), json!(f64::from(l.h)));
        }
        l.refresh_plain();
        l
    }
    /// Builds a new non-media layer (text or shape) from its flat JSON and slide-local `[x, y, w, h]`.
    pub fn from_data(
        kind: Kind,
        name: String,
        slide: usize,
        [local_x, y, w, h]: [f32; 4],
        deck_w: f32,
        mut data: Value,
    ) -> Self {
        let id = uid();
        if let Some(obj) = data.as_object_mut() {
            obj.insert("id".into(), json!(id));
            obj.insert("kind".into(), json!(kind.label()));
            obj.insert("name".into(), json!(name));
            obj.insert("x".into(), json!(f64::from(local_x)));
            obj.insert("y".into(), json!(f64::from(y)));
            obj.insert("width".into(), json!(f64::from(w)));
            obj.insert("height".into(), json!(f64::from(h)));
            obj.entry("rotation").or_insert_with(|| json!(0.0));
            obj.entry("opacity").or_insert_with(|| json!(1.0));
            obj.entry("visible").or_insert_with(|| json!(true));
            obj.entry("locked").or_insert_with(|| json!(false));
        }
        let opacity = data["opacity"].as_f64().unwrap_or(1.).clamp(0., 1.) as f32;
        let angle = data["rotation"].as_f64().unwrap_or(0.) as f32;
        Self {
            id,
            base: None,
            name,
            kind,
            path: PathBuf::new(),
            slide,
            visible: true,
            locked: false,
            plain: false,
            seam: None,
            x: slide as f32 * deck_w + local_x,
            y,
            w,
            h,
            angle,
            opacity,
            crop: 1.,
            offset: [0.; 2],
            data: Arc::new(data),
            saved: None,
        }
    }
    /// Changes where its file is, and was when it was saved. `moved` gives the new place of a path.
    pub fn point(&mut self, moved: impl Fn(&Path) -> Option<PathBuf>) {
        let saved = self.saved.iter_mut().map(|s| &mut s.path);
        for path in saved.chain([&mut self.path]) {
            if let Some(new) = moved(path) {
                *path = new;
            }
        }
    }
    pub fn clear_saved(&mut self) {
        self.base = None;
        self.saved = None;
    }
    pub fn asset_id(&self) -> Option<&str> {
        self.data["assetId"].as_str()
    }
    /// Valid trim stored on this layer, if any.
    pub fn trim(&self) -> Option<VideoTrim> {
        self.data.get("trim").and_then(VideoTrim::from_json)
    }
    pub fn group_id(&self) -> Option<&str> {
        self.data["groupId"].as_str()
    }
    pub fn group_kind(&self) -> Option<&str> {
        self.data["groupKind"].as_str()
    }
    pub fn set_group(&mut self, id: Option<&str>, kind: Option<&str>) {
        if !self.data.is_object() {
            self.data = Arc::new(json!({}));
        }
        if let Some(obj) = Arc::make_mut(&mut self.data).as_object_mut() {
            match id {
                Some(g) => {
                    obj.insert("groupId".into(), json!(g));
                    match kind {
                        Some(k) => {
                            obj.insert("groupKind".into(), json!(k));
                        }
                        None => {
                            obj.remove("groupKind");
                        }
                    }
                }
                None => {
                    obj.remove("groupId");
                    obj.remove("groupKind");
                }
            }
        }
    }
    /// Recomputes whether GPUI can place this layer directly as a cropped photo texture
    /// (including rectangular rounded corners and inner borders).
    pub fn refresh_plain(&mut self) {
        self.plain = self.kind == Kind::Image
            && !self.path.as_os_str().is_empty()
            && self.data["shadow"].is_null()
            && self.data["mask"].as_str().is_none_or(|m| m == "rect");
    }
    /// Rounded-rectangle corner radius in canvas pixels, clamped to non-negative.
    pub fn corner_radius(&self) -> f32 {
        (self.data["cornerRadius"].as_f64().unwrap_or(0.) as f32).max(0.)
    }
    /// Inner border `(0xrrggbbaa, width)` when a visible border is set on a plain photo.
    pub fn border(&self) -> Option<(u32, f32)> {
        let width = self.data["strokeWidth"].as_f64().unwrap_or(0.) as f32;
        if width <= 0. {
            return None;
        }
        let color = self.data["stroke"]
            .as_str()
            .and_then(rgba_hex)
            .filter(|c| (c & 0xff) > 0)?;
        Some((color, width))
    }
    pub fn bounds(&self) -> [f32; 4] {
        let (s, c) = self.angle.to_radians().sin_cos();
        let w = self.w * c.abs() + self.h * s.abs();
        let h = self.h * c.abs() + self.w * s.abs();
        [self.x + (self.w - w) / 2., self.y + (self.h - h) / 2., w, h]
    }
    pub fn contains(&self, x: f32, y: f32) -> bool {
        self.reaches(x, y, 0.)
    }
    /// Whether a point is on the layer or within `by` of it.
    pub fn reaches(&self, x: f32, y: f32, by: f32) -> bool {
        let (s, c) = self.angle.to_radians().sin_cos();
        let dx = x - self.x - self.w / 2.;
        let dy = y - self.y - self.h / 2.;
        (dx * c + dy * s).abs() <= self.w / 2. + by && (dy * c - dx * s).abs() <= self.h / 2. + by
    }
    /// Where the whole photo lands when it covers the layer, from the layer's corner.
    pub fn cover(&self, width: f32, height: f32) -> [f32; 4] {
        let k = (self.w / width).max(self.h / height) * self.crop;
        let (w, h) = (width * k, height * k);
        [
            (self.w - w) * 0.5 + self.offset[0] * (self.w - w),
            (self.h - h) * 0.5 + self.offset[1] * (self.h - h),
            w,
            h,
        ]
    }
    /// Whether two versions of a layer look the same.
    pub fn same(&self, other: &Self) -> bool {
        self.geometry(0.) == other.geometry(0.)
            && self.seam == other.seam
            && self.data == other.data
            && self.visible == other.visible
            && self.locked == other.locked
            && self.name == other.name
    }
    fn geometry(&self, width: f32) -> [f32; 9] {
        [
            self.x - self.slide as f32 * width,
            self.y,
            self.w,
            self.h,
            self.angle,
            self.opacity,
            self.crop,
            self.offset[0],
            self.offset[1],
        ]
    }
    /// `geometry` as it is drawn and saved: values the user hasn't changed keep the precision
    /// they were saved with, so a blend's match still fits its photos.
    pub fn exact_geometry(&self, width: f32) -> [f64; 9] {
        const KEYS: [&str; 9] = [
            "x",
            "y",
            "width",
            "height",
            "rotation",
            "opacity",
            "cropScale",
            "cropOffsetX",
            "cropOffsetY",
        ];
        let geometry = self.geometry(width);
        std::array::from_fn(|i| {
            // Moving a slide shifts x by far less than this, and isn't an edit.
            let close = if i < 5 { 0.01 } else { 1e-6 };
            let saved = self.saved.as_ref();
            saved
                .filter(|s| (s.geo[i] - geometry[i]).abs() < close)
                .and_then(|_| self.data[KEYS[i]].as_f64())
                .unwrap_or_else(|| f64::from(geometry[i]))
        })
    }
    /// GPUI can place it as a texture without drawing it again.
    pub fn simple(&self) -> bool {
        self.simple_media() && self.seam.is_none()
    }
    /// Plain upright opaque image, ignoring any seam blend that has no effect on a given slide.
    fn simple_media(&self) -> bool {
        self.kind == Kind::Image && self.plain && self.angle % 360. == 0. && self.opacity >= 0.999
    }
    /// Plain upright opaque rectangular movie that GPUI can place directly via `paint_surface`.
    fn plain_video(&self) -> bool {
        cfg!(target_os = "macos")
            && self.kind == Kind::Video
            && is_movie(&self.path)
            && !self.path.as_os_str().is_empty()
            && self.data["shadow"].is_null()
            && self.data["mask"].as_str().is_none_or(|m| m == "rect")
            && self.corner_radius() <= 0.
            && self.border().is_none()
            && self.angle % 360. == 0.
            && self.opacity >= 0.999
    }
    fn intersects_slide(&self, i: usize, w: f32, h: f32) -> bool {
        let left = i as f32 * w;
        let [x, y, bw, bh] = self.bounds();
        x + bw > left && x < left + w && y + bh > 0. && y < h
    }
    /// Whether this layer's seam blend can alter pixels outside its overlap with the partner
    /// (glow and light leaks, manual offset, or a still-matching saved analysis for
    /// alignment/color match). A double exposure only changes the overlap itself, unless it shows
    /// just the subjects in its partner and hides the rest.
    fn seam_affects_outside_overlap(&self, deck_w: f32) -> bool {
        let Some(seam) = self.seam.as_deref() else {
            return false;
        };
        if seam["style"] == "doubleExposure" {
            return seam["exposureArea"] == "subject";
        }
        if matches!(seam["edgeStyle"].as_str(), Some("glow" | "leak")) {
            return true;
        }
        if seam["offsetX"].as_f64().is_some_and(|v| v.abs() > 0.01)
            || seam["offsetY"].as_f64().is_some_and(|v| v.abs() > 0.01)
        {
            return true;
        }
        let analysis = &seam["analysis"];
        if analysis.is_null() {
            return false;
        }
        // Saved analysis only applies while the foreground still matches its analyzed frame.
        let fg = &analysis["foreground"];
        let geo = self.geometry(deck_w);
        let close = |k: &str, v: f32| {
            fg[k]
                .as_f64()
                .is_some_and(|a| (a - f64::from(v)).abs() < 0.01)
        };
        close("x", geo[0])
            && close("y", geo[1])
            && close("width", geo[2])
            && close("height", geo[3])
    }
    /// Complete flat layer JSON (slide-local x/y) for panels, text measurement, and render requests.
    pub fn flat_json(&self, width: f32) -> Value {
        self.build_json(width, false)
    }
    /// Flat layer JSON for Save a Copy. Untouched layers return their original JSON verbatim.
    pub fn saved_json(&self, width: f32) -> Value {
        self.build_json(width, true)
    }
    fn build_json(&self, width: f32, for_save: bool) -> Value {
        let geometry = self.geometry(width);
        if let Some(saved) = &self.saved {
            let same_data = Arc::ptr_eq(&saved.data, &self.data) || *saved.data == *self.data;
            let same_seam = match (&saved.seam, &self.seam) {
                (Some(a), Some(b)) => Arc::ptr_eq(a, b) || *a == *b,
                (a, b) => a.is_none() && b.is_none(),
            };
            if for_save
                && same_data
                && same_seam
                && saved.geo == geometry
                && self.id == saved.id
                && self.name == saved.name
                && self.visible == saved.visible
                && self.locked == saved.locked
            {
                return (*self.data).clone();
            }
        }
        let mut val = (*self.data).clone();
        if !val.is_object() {
            val = json!({});
        }
        let obj = val.as_object_mut().unwrap();
        let exact = self.exact_geometry(width);
        let set_num = |obj: &mut serde_json::Map<String, Value>, idx: usize, key: &str| {
            if obj.get(key).and_then(Value::as_f64) != Some(exact[idx]) {
                obj.insert(key.into(), json!(exact[idx]));
            }
        };
        if self.saved.as_ref().is_none_or(|s| s.id != self.id) || !obj.contains_key("id") {
            obj.insert("id".into(), json!(self.id));
        }
        if !obj.contains_key("kind") {
            let kind = match self.kind {
                Kind::Image | Kind::Video => "image",
                Kind::Text => "text",
                Kind::Shape => "shape",
            };
            obj.insert("kind".into(), json!(kind));
        }
        if self.saved.as_ref().is_none_or(|s| s.name != self.name)
            || (!for_save && !obj.contains_key("name"))
        {
            obj.insert("name".into(), json!(self.name));
        }
        if self
            .saved
            .as_ref()
            .is_none_or(|s| s.visible != self.visible)
            || (!for_save && !obj.contains_key("visible"))
        {
            obj.insert("visible".into(), json!(self.visible));
        }
        if self.saved.as_ref().is_none_or(|s| s.locked != self.locked)
            || (!for_save && !obj.contains_key("locked"))
        {
            obj.insert("locked".into(), json!(self.locked));
        }
        for (idx, key) in [
            (0, "x"),
            (1, "y"),
            (2, "width"),
            (3, "height"),
            (4, "rotation"),
            (5, "opacity"),
        ] {
            set_num(obj, idx, key);
        }
        if self.kind.media() {
            for (idx, key) in [(6, "cropScale"), (7, "cropOffsetX"), (8, "cropOffsetY")] {
                set_num(obj, idx, key);
            }
            let same_seam = self
                .saved
                .as_ref()
                .is_some_and(|s| match (&s.seam, &self.seam) {
                    (Some(a), Some(b)) => Arc::ptr_eq(a, b) || *a == *b,
                    (a, b) => a.is_none() && b.is_none(),
                });
            if !same_seam {
                match &self.seam {
                    Some(seam) => {
                        obj.insert("seamBlend".into(), (**seam).clone());
                    }
                    None => {
                        obj.remove("seamBlend");
                    }
                }
            }
        }
        val
    }
    fn json(&self, width: f32) -> Value {
        let mut out = json!({"id": self.id, "slide": self.slide});
        let geometry = self.geometry(width);
        // Untouched values stay out, because saved seam matches need them exactly as saved.
        match &self.saved {
            Some(saved) => {
                let same_data = Arc::ptr_eq(&saved.data, &self.data) || *saved.data == *self.data;
                let same_seam = match (&saved.seam, &self.seam) {
                    (Some(a), Some(b)) => Arc::ptr_eq(a, b) || *a == *b,
                    (a, b) => a.is_none() && b.is_none(),
                };
                let same_geo = geo_close(&saved.geo, &geometry);
                if !same_seam {
                    out["seam"] = self.seam.as_deref().cloned().unwrap_or(Value::Null);
                }
                if same_data {
                    out["base"] = json!(self.base);
                } else {
                    if self.base.is_some() {
                        out["base"] = json!(self.base);
                    }
                    out["layer"] = self.flat_json(width);
                    if self.kind.media() && !self.path.as_os_str().is_empty() {
                        out["path"] = json!(self.path);
                        out["video"] = json!(self.kind == Kind::Video);
                    }
                }
                if !same_geo || !cfg!(target_os = "macos") {
                    out["geo"] = json!(self.exact_geometry(width));
                    if !self.path.as_os_str().is_empty() {
                        out["path"] = json!(self.path);
                    }
                }
                // Found since opening, so the native side doesn't know where it is.
                if self.path != saved.path && !self.path.as_os_str().is_empty() {
                    out["path"] = json!(self.path);
                }
            }
            None => {
                out["layer"] = self.flat_json(width);
                if self.kind.media() {
                    out["path"] = json!(self.path);
                    out["video"] = json!(self.kind == Kind::Video);
                }
                if let Some(seam) = &self.seam {
                    out["seam"] = (**seam).clone();
                }
                out["geo"] = json!(self.exact_geometry(width));
            }
        }
        out
    }
    /// Position-independent layer JSON for standalone sprite caching (slide 0, x = 0, y = 0).
    fn sprite_item_json(&self, width: f32) -> Value {
        let mut out = json!({"id": self.id, "slide": 0});
        let mut geometry = self.geometry(width);
        geometry[0] = 0.;
        geometry[1] = 0.;
        match &self.saved {
            Some(saved) => {
                let same_data = Arc::ptr_eq(&saved.data, &self.data) || *saved.data == *self.data;
                let same_shape = geo_shape_close(&saved.geo, &geometry);
                if same_data {
                    out["base"] = json!(self.base);
                } else {
                    if self.base.is_some() {
                        out["base"] = json!(self.base);
                    }
                    let mut flat = self.flat_json(width);
                    if let Some(obj) = flat.as_object_mut() {
                        obj.insert("x".into(), json!(0.0));
                        obj.insert("y".into(), json!(0.0));
                        obj.remove("seamBlend");
                    }
                    out["layer"] = flat;
                    if self.kind.media() && !self.path.as_os_str().is_empty() {
                        out["path"] = json!(self.path);
                        out["video"] = json!(self.kind == Kind::Video);
                    }
                }
                if !same_shape {
                    out["geo"] = json!(geometry);
                    if !self.path.as_os_str().is_empty() {
                        out["path"] = json!(self.path);
                    }
                }
                // Found since opening, so the native side doesn't know where it is.
                if self.path != saved.path && !self.path.as_os_str().is_empty() {
                    out["path"] = json!(self.path);
                }
            }
            None => {
                let mut flat = self.flat_json(width);
                if let Some(obj) = flat.as_object_mut() {
                    obj.insert("x".into(), json!(0.0));
                    obj.insert("y".into(), json!(0.0));
                    obj.remove("seamBlend");
                }
                out["layer"] = flat;
                if self.kind.media() {
                    out["path"] = json!(self.path);
                    out["video"] = json!(self.kind == Kind::Video);
                }
                out["geo"] = json!(geometry);
            }
        }
        out
    }
    pub fn target(&self) -> Option<&str> {
        self.seam.as_ref()?["targetLayerID"].as_str()
    }
}

/// A canvas size and its name.
#[derive(Clone, Debug, PartialEq)]
pub struct Format {
    pub name: String,
    pub w: u32,
    pub h: u32,
}

impl Deck {
    /// A new project as the Mac app starts one, with a single slide.
    pub fn blank(format: Format) -> Self {
        Self {
            format: format.name,
            w: format.w,
            h: format.h,
            slides: vec![Slide::blank()],
            ..Self::new()
        }
    }
    /// Changes the canvas. Like the Mac app, layers keep their place on their own slide.
    /// False if it already has this format.
    pub fn set_format(&mut self, format: Format) -> bool {
        let valid = |v| (1..=16384).contains(&v);
        if format.name.is_empty() || !valid(format.w) || !valid(format.h) {
            return false;
        }
        if (&self.format, self.w, self.h) == (&format.name, format.w, format.h) {
            return false;
        }
        let by = format.w as f32 - self.w as f32;
        for l in &mut self.layers {
            l.x += l.slide as f32 * by;
        }
        (self.format, self.w, self.h) = (format.name, format.w, format.h);
        true
    }
    pub fn new() -> Self {
        Self {
            name: "Untitled".into(),
            format: "IG Portrait".into(),
            project: None,
            w: 1080,
            h: 1350,
            slides: (0..5).map(|_| Slide::blank()).collect(),
            layers: vec![],
            media: Arc::default(),
            saved_doc: None,
            opened_stamp: None,
            skipped: 0,
            effects: 0,
        }
    }

    /// Reads a saved Mac project without registering it in the native renderer.
    pub fn open_from_disk(dir: &Path) -> Result<Self> {
        let dir = dir.canonicalize()?;
        let file = dir.join("project.json").canonicalize()?;
        ensure!(file.parent() == Some(&dir), "Invalid project path");
        let raw_json = fs::read(file)?;
        let opened_stamp = crate::save::DiskStamp::capture_with_json(&dir, &raw_json)?;
        let p: Value = serde_json::from_slice(&raw_json)?;
        ensure!(
            p["schemaVersion"] == 2 && p["packageVersion"].as_i64().unwrap_or(2) <= 2,
            "This project was saved by a newer or unsupported version"
        );
        let dim = |key: &str| p["format"][key].as_f64().unwrap_or_default() as u32;
        let (w, h) = (dim("width"), dim("height"));
        let order = p["slideOrder"].as_array().context("Missing slide order")?;
        ensure!(
            (1..=100).contains(&order.len())
                && w > 0
                && h > 0
                && u64::from(w) * u64::from(h) <= 24_000_000,
            "Unsupported dimensions"
        );
        let folder = dir.join("Media");
        let mut media = vec![];
        for a in p["assets"].as_array().context("Missing assets")? {
            let (Some(id), Some(file)) = (a["id"].as_str(), a["fileName"].as_str()) else {
                continue;
            };
            // Media that isn't on a slide is only linked, and can be anywhere or missing.
            let stored = folder.join(file).canonicalize().ok();
            let origin = Origin::of(a);
            let path = stored
                .filter(|f| f.parent() == Some(folder.as_path()))
                .or_else(|| match &origin {
                    Origin::File(path) => path.is_file().then(|| path.clone()),
                    _ => None,
                });
            media.push(Media {
                id: id.into(),
                name: a["name"].as_str().unwrap_or(file).into(),
                path: path.unwrap_or_default(),
                // Animated PNGs and WebPs are saved as "gif" too.
                video: matches!(a["mediaKind"].as_str(), Some("video" | "gif"))
                    || a["mime"]
                        .as_str()
                        .is_some_and(|m| m.starts_with("video/") || m == "image/gif"),
                size: ["width", "height"].map(|k| a[k].as_f64().unwrap_or(1.).max(1.) as f32),
                duration: a["duration"].as_f64().unwrap_or(0.),
                origin,
                bookmark: a["origin"]["bookmark"].as_str().map(Into::into),
                mime: ["mime", "contentType"]
                    .iter()
                    .filter_map(|k| a[*k].as_str().map(str::trim))
                    .find(|t| !t.is_empty())
                    .unwrap_or(if a["mediaKind"] == "gif" {
                        "image/gif"
                    } else {
                        ""
                    })
                    .into(),
                bytes: a["size"].as_f64().unwrap_or(0.) as u64,
            });
        }
        let by_id: HashMap<_, _> = media.iter().map(|m| (m.id.as_str(), m)).collect();
        let mut deck = Self {
            name: dir
                .file_stem()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned(),
            format: p["format"]["name"].as_str().unwrap_or("Custom").into(),
            w,
            h,
            slides: vec![],
            ..Self::new()
        };
        let mut seen = HashSet::new();
        for (i, id) in order.iter().enumerate() {
            let id = id.as_str().context("Bad slide ID")?;
            let slide = &p["slides"][id];
            let bg = if slide["background"].is_object() {
                slide["background"].clone()
            } else {
                json!({"kind": "solid", "color": "#ffffff"})
            };
            let (bg_color, bg_plain) = bg_info(&bg);
            let bg_arc = Arc::new(bg);
            deck.slides.push(Slide {
                id: id.into(),
                base: Some(id.into()),
                color: bg_color,
                plain: bg_plain,
                background: bg_arc.clone(),
                saved_bg: Some(bg_arc),
                saved_record: slide.is_object().then(|| Arc::new(slide.clone())),
            });
            for key in slide["layerOrder"]
                .as_array()
                .context("Missing layer order")?
            {
                let id = key.as_str().context("Bad layer ID")?;
                ensure!(seen.insert(id), "Duplicate layer ID");
                let l = &p["layers"][id];
                let visible = l["visible"] != false;
                let asset = l["assetId"].as_str().and_then(|id| by_id.get(id));
                let kind = match l["kind"].as_str() {
                    Some("text") => Kind::Text,
                    Some("image") if asset.is_some_and(|a| a.video) => Kind::Video,
                    Some("image") => Kind::Image,
                    _ => Kind::Shape,
                };
                // Photos originals come later. Nothing else does.
                let lost = asset.is_none_or(|a| {
                    a.path.as_os_str().is_empty() && !matches!(a.origin, Origin::Photos(_))
                });
                if visible && kind.media() && lost && !l["assetId"].is_null() {
                    deck.skipped += 1;
                }
                let num = |key: &str, d: f32| {
                    l[key]
                        .as_f64()
                        .map(|n| n as f32)
                        .filter(|v| v.is_finite() && v.abs() < 1e6)
                        .unwrap_or(d)
                };
                let mut layer = Layer::new(asset.map_or_else(PathBuf::new, |a| a.path.clone()));
                layer.id = id.into();
                layer.base = Some(id.into());
                layer.name = l["name"]
                    .as_str()
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned)
                    .unwrap_or_else(|| match (asset, l["text"].as_str()) {
                        (Some(a), _) => a.name.clone(),
                        (_, Some(text)) => text.lines().next().unwrap_or("Text").into(),
                        _ => kind.label().into(),
                    });
                layer.kind = kind;
                layer.slide = i;
                layer.visible = visible;
                layer.locked = l["locked"] == true;
                layer.seam = (!l["seamBlend"].is_null()).then(|| Arc::new(l["seamBlend"].clone()));
                layer.x = i as f32 * w as f32 + num("x", 0.);
                layer.y = num("y", 0.);
                layer.w = num("width", 100.).max(1.);
                layer.h = num("height", 100.).max(1.);
                layer.angle = num("rotation", 0.);
                layer.crop = num("cropScale", 1.).max(1.);
                layer.opacity = num("opacity", 1.).clamp(0., 1.);
                layer.offset = [num("cropOffsetX", 0.), num("cropOffsetY", 0.)];
                layer.data = Arc::new(l.clone());
                layer.refresh_plain();
                layer.saved = Some(SavedLayer {
                    id: layer.id.clone(),
                    name: layer.name.clone(),
                    visible: layer.visible,
                    locked: layer.locked,
                    geo: layer.geometry(w as f32),
                    seam: layer.seam.clone(),
                    data: layer.data.clone(),
                    path: layer.path.clone(),
                });
                deck.layers.push(layer);
            }
        }
        drop(by_id);
        deck.media = Arc::new(media);
        deck.saved_doc = Some(Arc::new(p));
        deck.opened_stamp = Some(opened_stamp);
        if !cfg!(target_os = "macos") {
            let others = |l: &&Layer| l.visible && l.kind != Kind::Image;
            deck.skipped += deck.layers.iter().filter(others).count();
            deck.effects += deck.slides.iter().filter(|s| !s.plain).count();
            deck.effects += deck
                .layers
                .iter()
                .filter(|l| l.visible && l.kind == Kind::Image && (!l.plain || l.seam.is_some()))
                .count();
        }
        deck.project = Some(dir);
        Ok(deck)
    }

    /// Reads a saved Mac project and opens it in the native renderer.
    pub fn open(dir: &Path) -> Result<Self> {
        let deck = Self::open_from_disk(dir)?;
        if cfg!(target_os = "macos")
            && let Some(project) = &deck.project
        {
            crate::backend::open(project)?;
        }
        Ok(deck)
    }

    /// Indices of layers that can show on a slide, in paint order, with the blend partners they need.
    pub fn on_slide_indices(&self, i: usize) -> Vec<usize> {
        let left = i as f32 * self.w as f32;
        let mut show: Vec<bool> = self
            .layers
            .iter()
            .map(|l| {
                if !l.visible {
                    return false;
                }
                let [x, y, w, h] = l.bounds();
                x + w > left && x < left + self.w as f32 && y + h > 0. && y < self.h as f32
            })
            .collect();
        // A shadow or text stroke can reach past its frame, so its own slide keeps the layer.
        for (l, show) in self.layers.iter().zip(&mut show) {
            *show |= l.visible && l.slide == i && !l.plain;
        }
        // Partners sit below the layers that name them, so one pass from the top finds them all.
        for at in (0..self.layers.len()).rev() {
            if let (true, Some(target)) = (show[at], self.layers[at].target())
                && let Some(partner) = self.layers[..at]
                    .iter()
                    .position(|l| l.visible && l.id == target)
            {
                show[partner] = true;
            }
        }
        show.into_iter()
            .enumerate()
            .filter_map(|(idx, show)| show.then_some(idx))
            .collect()
    }

    /// Layers that can show on a slide, in paint order, with the blend partners they need.
    pub fn on_slide(&self, i: usize) -> Vec<&Layer> {
        self.on_slide_indices(i)
            .into_iter()
            .map(|idx| &self.layers[idx])
            .collect()
    }

    /// Media item backing a photo or video layer, if any.
    pub fn media_of(&self, layer: &Layer) -> Option<&Media> {
        layer
            .asset_id()
            .and_then(|id| self.media.iter().find(|m| m.id == id))
            .or_else(|| {
                (!layer.path.as_os_str().is_empty())
                    .then(|| self.media.iter().find(|m| m.path == layer.path))
                    .flatten()
            })
    }

    /// Whether a layer can be trimmed: a non-empty video clip (not a photo or GIF).
    /// Matches `EditorController.canTrim`.
    pub fn can_trim(&self, layer: &Layer) -> bool {
        layer.kind == Kind::Video
            && layer
                .asset_id()
                .is_some_and(|id| self.media.iter().any(|m| m.id == id && m.is_video_clip()))
    }

    /// Whether a layer is a movie or is blended, through any number of layers, with one.
    pub fn moves(&self, id: &str) -> bool {
        if !self.layers.iter().any(|l| l.visible && l.id == id) {
            return false;
        }
        let mut group = HashSet::from([id]);
        loop {
            let before = group.len();
            for l in self.layers.iter().filter(|l| l.visible) {
                if let Some(target) = l.target()
                    && self.layers.iter().any(|p| p.visible && p.id == target)
                    && (group.contains(target) || group.contains(l.id.as_str()))
                {
                    group.extend([target, l.id.as_str()]);
                }
            }
            if group.len() == before {
                break;
            }
        }
        self.layers
            .iter()
            .any(|l| l.visible && l.kind == Kind::Video && group.contains(l.id.as_str()))
    }

    pub(crate) fn describe(&self, i: usize, layers: &[&Layer], full: bool) -> Request {
        let slide = &self.slides[i];
        let layers = if full { layers } else { &[] };
        let mut body = json!({
            "project": self.project, "slide": i, "w": self.w, "h": self.h,
            "background": slide.base, "color": format!("#{:06x}", slide.color),
            "layers": layers.iter().map(|l| l.json(self.w as f32)).collect::<Vec<_>>(),
        });
        let changed = slide.background_changed();
        if changed {
            body["backgroundValue"] = (*slide.background).clone();
        }
        // A photo added or found since opening isn't among the saved media.
        let photo = slide.background_asset_id();
        if let Some(m) = photo.and_then(|id| self.media.iter().find(|m| m.id == id))
            && !m.path.as_os_str().is_empty()
            && (changed || !{ self.project.as_ref() }.is_some_and(|p| m.path.starts_with(p)))
        {
            body["backgroundPath"] = json!(m.path);
        }
        Request {
            json: body.to_string(),
            w: self.w,
            h: self.h,
            animated: layers.iter().any(|l| l.kind == Kind::Video),
            full,
        }
    }
    /// Position-independent sprite request for one standalone static layer.
    pub fn sprite_request(&self, layer: &Layer) -> SpriteRequest {
        let body = json!({
            "project": self.project,
            "w": self.w,
            "h": self.h,
            "item": layer.sprite_item_json(self.w as f32),
        });
        SpriteRequest {
            json: body.to_string(),
        }
    }
    /// The whole slide, as it exports.
    pub fn request(&self, i: usize) -> Request {
        self.describe(i, &self.on_slide(i), true)
    }
    /// What the editor must render for a slide, or `None` when GPUI can draw it all.
    #[cfg_attr(not(test), allow(dead_code))]
    pub fn composite(&self, i: usize) -> Option<Request> {
        let layers = self.on_slide(i);
        let full = layers.iter().any(|l| !l.simple());
        (full || !self.slides[i].plain).then(|| self.describe(i, &layers, full))
    }
    /// Whether other artwork sits between a double exposure's photos. Their pixels can't be mixed
    /// then, so the renderer draws all of the upper one translucent instead.
    fn is_translucent_exposure(&self, partner: usize, at: usize) -> bool {
        let exposure =
            { self.layers[at].seam.as_ref() }.is_some_and(|s| s["style"] == "doubleExposure");
        exposure
            && self.layers[partner + 1..at]
                .iter()
                .any(|l| l.visible && l.opacity > 0.)
    }
    /// Partitions a slide into bottom-to-top paint steps so GPUI places plain photos and cached
    /// standalone layers directly, while only seam-blend groups, videos, and non-plain backgrounds
    /// use the scene compositor.
    pub fn plan(&self, i: usize) -> Vec<Part> {
        let (sw, sh) = (self.w as f32, self.h as f32);
        let mut show: Vec<bool> = self
            .layers
            .iter()
            .map(|l| l.visible && (l.intersects_slide(i, sw, sh) || (l.slide == i && !l.plain)))
            .collect();
        // Pull a blend partner onto this slide only when the blend can actually affect pixels
        // inside slide `i` (overlap reaches slide `i`, or glow/offset/matching analysis reaches
        // outside the overlap). Otherwise dragging a full-width blended photo across a slide seam
        // would turn the neighboring slide into a full-slide composite on every mouse event.
        let mut active_blend = vec![false; self.layers.len()];
        let mut in_blend = vec![false; self.layers.len()];
        for at in (0..self.layers.len()).rev() {
            if let (true, Some(target)) = (show[at], self.layers[at].target())
                && let Some(partner) = self.layers[..at]
                    .iter()
                    .position(|l| l.visible && l.id == target)
                && (self.layers[partner].intersects_slide(i, sw, sh)
                    || self.layers[at].seam_affects_outside_overlap(sw)
                    || self.is_translucent_exposure(partner, at))
            {
                show[partner] = true;
                active_blend[at] = true;
                in_blend[at] = true;
                in_blend[partner] = true;
            }
        }
        let on: Vec<usize> = show
            .into_iter()
            .enumerate()
            .filter_map(|(idx, s)| s.then_some(idx))
            .collect();

        // Any seam-blend group or styled/blended video stays anchored at index 0 so it includes the
        // opaque slide background and uses GPUI's zero-copy NV12 surface while live. Independent
        // photos, standalone plain movies, text, shapes and styled layers above it stay in GPUI.
        let mut group_end: Option<usize> = None;
        for (k, &idx) in on.iter().enumerate() {
            let l = &self.layers[idx];
            if active_blend[idx] || (l.kind == Kind::Video && (in_blend[idx] || !l.plain_video())) {
                group_end = Some(k);
            } else if !cfg!(target_os = "macos") && !l.simple_media() {
                group_end = Some(on.len() - 1);
            }
        }

        let slide = &self.slides[i];
        let mut parts = vec![];
        let mut cursor = 0;
        if let Some(b) = group_end {
            let group_indices = on[0..=b].to_vec();
            let group_refs: Vec<_> = group_indices.iter().map(|&idx| &self.layers[idx]).collect();
            parts.push(Part::Group {
                key: format!("{}#0", slide.id),
                request: self.describe(i, &group_refs, true),
                layers: group_indices,
            });
            cursor = b + 1;
        } else if slide.plain {
            parts.push(Part::Solid(slide.color));
        } else {
            parts.push(Part::Group {
                key: format!("{}#bg", slide.id),
                request: self.describe(i, &[], false),
                layers: vec![],
            });
        }

        for &idx in &on[cursor..] {
            if self.layers[idx].kind == Kind::Video {
                parts.push(Part::Video(idx));
            } else if self.layers[idx].simple_media() {
                parts.push(Part::Photo(idx));
            } else {
                parts.push(Part::Sprite {
                    layer: idx,
                    request: self.sprite_request(&self.layers[idx]),
                });
            }
        }
        parts
    }

    /// Rebuilds the deck from slides at their old positions. `None` adds a blank slide, and a
    /// repeated position copies that slide.
    pub fn arrange(&mut self, order: &[Option<usize>]) {
        let width = self.w as f32;
        let (old_slides, old_layers) = (self.slides.clone(), std::mem::take(&mut self.layers));
        self.slides.clear();
        let mut used = HashSet::new();
        for (at, from) in order.iter().enumerate() {
            let Some(from) = *from else {
                self.slides.push(Slide::blank());
                continue;
            };
            let copy = !used.insert(from);
            let mut slide = old_slides[from].clone();
            let mut ids = HashMap::new();
            let mut groups = HashMap::new();
            for layer in old_layers.iter().filter(|l| l.slide == from) {
                let mut layer = layer.clone();
                layer.slide = at;
                layer.x += (at as f32 - from as f32) * width;
                if copy {
                    let id = uid();
                    ids.insert(std::mem::replace(&mut layer.id, id.clone()), id);
                    // A partner on another slide isn't copied, and would be too far away.
                    let new = layer.target().and_then(|t| ids.get(t)).cloned();
                    layer.seam = layer.seam.filter(|_| new.is_some());
                    if let (Some(seam), Some(new)) = (&mut layer.seam, new) {
                        Arc::make_mut(seam)["targetLayerID"] = json!(new);
                    }
                    if let Some(group) = layer.data["groupId"].as_str() {
                        let new = groups.entry(group.to_owned()).or_insert_with(uid).clone();
                        Arc::make_mut(&mut layer.data)["groupId"] = json!(new);
                    }
                }
                self.layers.push(layer);
            }
            if copy {
                slide.id = uid();
                if let Some(grid) = slide.saved_record.as_mut().map(Arc::make_mut)
                    && let Some(grid) = grid.get_mut("grid").filter(|g| g.is_object())
                {
                    // Slots line up with the grid's cells, so a deleted one keeps its place.
                    let new = |id: &Value| id.as_str().and_then(|id| ids.get(id)).cloned();
                    if let Some(slots) = grid["slotIds"].as_array() {
                        let slots = slots.iter().map(|id| new(id).unwrap_or_else(uid));
                        grid["slotIds"] = slots.collect();
                    }
                    if let Some(free) = grid["detachedSlotIds"].as_array() {
                        grid["detachedSlotIds"] = free.iter().filter_map(new).collect();
                    }
                }
            }
            self.slides.push(slide);
        }
        self.drop_lost_blends();
    }
    /// Removes blends whose partner is gone or no longer underneath.
    pub fn drop_lost_blends(&mut self) {
        let mut below = HashSet::new();
        for l in &mut self.layers {
            if l.target().is_some_and(|t| !below.contains(t)) {
                l.seam = None;
            }
            below.insert(l.id.clone());
        }
    }

    pub fn export(&self, dir: &Path) -> Result<()> {
        fs::create_dir(dir)?;
        let save = |i: usize| {
            let movie = cfg!(target_os = "macos") && self.request(i).animated;
            let kind = if movie { "mp4" } else { "png" };
            crate::backend::export(self, i, &dir.join(format!("{:02}.{kind}", i + 1)))
                .with_context(|| format!("Slide {}", i + 1))
        };
        // Half a carousel looks like a whole one, so a failed export leaves nothing.
        (0..self.slides.len())
            .try_for_each(save)
            .inspect_err(|_| _ = fs::remove_dir_all(dir))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("scrl-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(root.join("Media")).unwrap();
        image::RgbaImage::from_fn(8, 4, |x, _| image::Rgba([x as u8 * 30, 10, 20, 255]))
            .save(root.join("Media/photo.png"))
            .unwrap();
        let doc = json!({
            "schemaVersion": 2, "revision": 0, "id": "p", "name": "p", "createdAt": 0, "updatedAt": 0,
            "format": {"name": "Test", "width": 4, "height": 4}, "slideOrder": ["a", "b"],
            "slides": {"a": {"id": "a", "background": {"kind": "solid", "color": "#fff"}, "layerOrder": []},
                "b": {"id": "b", "background": {"kind": "solid", "color": "#000000"}, "layerOrder": ["image"]}},
            "layers": {"image": {"id": "image", "assetId": "p", "kind": "image", "x": -4, "y": 0, "width": 8, "height": 4, "mask": "rect"}},
            "assets": [{"id": "p", "name": "photo.png", "mime": "image/png", "contentType": "public.png", "fileName": "photo.png",
                "width": 8, "height": 4, "size": 1, "hash": "h", "mediaKind": "image", "duration": 0}]
        });
        fs::write(root.join("project.json"), doc.to_string()).unwrap();
        root
    }
    fn change(root: &Path, edit: impl FnOnce(&mut Value)) {
        let path = root.join("project.json");
        let mut p: Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        edit(&mut p);
        fs::write(path, p.to_string()).unwrap();
    }
    fn pixels(deck: &Deck, i: usize) -> image::RgbaImage {
        let out = std::env::temp_dir().join(format!("scrl-{}.png", unique("pixels")));
        crate::backend::export(deck, i, &out).unwrap();
        let image = image::open(&out).unwrap().into_rgba8();
        fs::remove_file(out).unwrap();
        image
    }

    #[test]
    fn new_projects_start_with_one_slide_in_the_chosen_format() {
        let deck = Deck::blank(Format {
            name: "IG Square".into(),
            w: 1080,
            h: 1080,
        });
        assert_eq!((deck.w, deck.h, deck.slides.len()), (1080, 1080, 1));
        assert_eq!(deck.format, "IG Square");
        assert!(deck.project.is_none() && deck.layers.is_empty());
    }

    #[test]
    fn panorama_keeps_source_pixels_across_slides() {
        let root = fixture("panorama");
        let deck = Deck::open(&root).unwrap();
        assert_eq!((deck.skipped, deck.effects), (0, 0));
        assert!(deck.composite(0).is_none());
        for i in 0..2 {
            let png = pixels(&deck, i);
            for x in 0..4 {
                let want = (i as u32 * 4 + x) as i16 * 30;
                assert!((i16::from(png.get_pixel(x, 1)[0]) - want).abs() <= 1);
            }
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn hit_testing_follows_rotation() {
        let mut layer = Layer::new("a.png".into());
        (layer.w, layer.h, layer.angle) = (8., 4., 90.);
        assert!(layer.contains(4., -1.));
        assert!(!layer.contains(1., 2.));
    }

    #[test]
    fn export_never_changes_the_project_or_an_existing_folder() {
        let root = fixture("readonly");
        let before = fs::read(root.join("project.json")).unwrap();
        let deck = Deck::open(&root).unwrap();
        let out = std::env::temp_dir().join(unique("scrl-export"));
        let _ = fs::remove_dir_all(&out);
        deck.export(&out).unwrap();
        assert!(deck.export(&out).is_err());
        assert_eq!(fs::read(root.join("project.json")).unwrap(), before);
        assert_eq!(image::image_dimensions(out.join("02.png")).unwrap(), (4, 4));
        fs::remove_dir_all(out).unwrap();
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn rejects_future_schemas_and_repeated_layers() {
        let root = fixture("reject");
        change(&root, |p| p["slides"]["a"]["layerOrder"] = json!(["image"]));
        assert!(Deck::open(&root).is_err());
        change(&root, |p| p["schemaVersion"] = json!(3));
        assert!(Deck::open(&root).is_err());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn parses_short_and_translucent_colors() {
        assert_eq!(color("#fff"), Some((0xffffff, true)));
        assert_eq!(color("#111111ff"), Some((0x111111, true)));
        assert_eq!(color("#11223380"), Some((0x112233, false)));
        assert_eq!(color("transparent"), None);
    }

    #[test]
    fn requests_carry_only_edits_and_follow_undo() {
        let root = fixture("edits");
        let mut deck = Deck::open(&root).unwrap();
        let first = deck.request(1);
        assert_eq!(first.json.contains("geo"), !cfg!(target_os = "macos"));
        deck.layers[0].x += 1.;
        assert!(deck.request(1).json.contains("geo"));
        deck.layers[0].x -= 1.;
        assert!(deck.request(1) == first);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn slides_render_blend_partners_that_sit_on_another_slide() {
        let mut deck = Deck::new();
        for (i, id) in ["low", "mid", "top"].iter().enumerate() {
            let mut l = Layer::new("a.png".into());
            l.id = (*id).into();
            l.x = i as f32 * 1080.;
            l.slide = i;
            if i > 0 {
                let target = if i == 1 { "low" } else { "mid" };
                l.seam = Some(Arc::new(json!({"targetLayerID": target, "edge": "left"})));
            }
            deck.layers.push(l);
        }
        let ids: Vec<_> = deck.on_slide(2).iter().map(|l| l.id.clone()).collect();
        assert_eq!(ids, ["low", "mid", "top"]);
        assert!(deck.composite(0).is_none());
        deck.layers.remove(0);
        deck.drop_lost_blends();
        assert!(deck.layers[0].seam.is_none() && deck.layers[1].seam.is_some());
    }

    #[test]
    fn arranging_slides_moves_and_copies_their_layers() {
        let mut deck = Deck::new();
        for id in ["under", "over"] {
            let mut l = Layer::new("a.png".into());
            (l.id, l.slide, l.x) = (id.into(), 1, 1090.);
            l.seam = (id == "over").then(|| Arc::new(json!({"targetLayerID": "under"})));
            deck.layers.push(l);
        }
        deck.arrange(&[Some(1), Some(1), None]);
        assert_eq!(deck.slides.len(), 3);
        assert_eq!(deck.layers.len(), 4);
        assert_eq!((deck.layers[0].x, deck.layers[2].x), (10., 1090.));
        assert_eq!(deck.layers[1].target(), Some("under"));
        assert_eq!(deck.layers[3].target(), Some(deck.layers[2].id.as_str()));
        assert_ne!(deck.layers[2].id, "under");
    }

    #[test]
    fn copied_slides_leave_blends_with_other_slides_behind() {
        let mut deck = Deck::new();
        for (slide, id) in ["under", "over"].iter().enumerate() {
            let mut l = Layer::new("a.png".into());
            (l.id, l.slide) = ((*id).into(), slide);
            l.seam = (slide == 1).then(|| Arc::new(json!({"targetLayerID": "under"})));
            deck.layers.push(l);
        }
        deck.arrange(&[Some(0), Some(1), Some(1)]);
        assert_eq!(deck.layers[1].target(), Some("under"));
        assert_eq!(deck.layers[2].target(), None);
    }

    #[test]
    fn animated_images_play_and_failed_exports_leave_nothing() {
        let root = fixture("animated");
        change(&root, |p| p["assets"][0]["mediaKind"] = json!("gif"));
        let mut deck = Deck::open(&root).unwrap();
        assert!(deck.media[0].video && deck.moves("image"));
        assert_eq!(deck.layers[0].kind, Kind::Video);
        deck.slides[1].base = None;
        deck.layers[0].base = Some("gone".into());
        let out = std::env::temp_dir().join(unique("scrl-partial"));
        if cfg!(target_os = "macos") {
            assert!(deck.export(&out).is_err() && !out.exists());
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn editor_frames_match_exports_and_keep_channel_order() {
        let root = fixture("orientation");
        image::RgbaImage::from_fn(8, 4, |_, y| {
            image::Rgba(if y < 2 {
                [240, 0, 0, 255]
            } else {
                [0, 0, 240, 255]
            })
        })
        .save(root.join("Media/photo.png"))
        .unwrap();
        let deck = Deck::open(&root).unwrap();
        let full = pixels(&deck, 0);
        assert!(full.get_pixel(1, 0)[0] > 200 && full.get_pixel(1, 3)[2] > 200);
        let mut stamp = 0;
        let frame = crate::backend::draw(&deck.request(0), 0., 1., &mut stamp)
            .unwrap()
            .unwrap();
        assert!(frame.get_pixel(1, 0)[2] > 200 && frame.get_pixel(1, 3)[0] > 200);

        // Slides being changed stay on the GPU as video pixels, and must look the same.
        let live = crate::backend::surface_pixels(&deck.request(0), 1.).unwrap();
        for (a, b) in frame.pixels().zip(live.pixels()) {
            assert!((0..3).all(|c| a[c].abs_diff(b[c]) <= 3), "{a:?} {b:?}");
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn text_shapes_and_effects_render() {
        let root = fixture("effects");
        let deck = Deck::open(&root).unwrap();
        let plain = pixels(&deck, 1);
        change(&root, |p| {
            p["layers"]["box"] = json!({"id": "box", "kind": "shape", "shape": "rect", "fill": "#00ff00",
                "x": 1, "y": 1, "width": 2, "height": 2});
            p["slides"]["b"]["layerOrder"] = json!(["image", "box"]);
        });
        let deck = Deck::open(&root).unwrap();
        assert!(deck.composite(1).is_some_and(|r| r.full));
        assert_ne!(pixels(&deck, 1), plain);
        assert!(pixels(&deck, 1).get_pixel(2, 2)[1] > 200);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn hidden_layers_stay_in_deck_but_out_of_requests_and_playback() {
        let root = fixture("hidden");
        change(&root, |p| {
            p["layers"]["secret"] = json!({
                "id": "secret", "assetId": "p", "kind": "image", "name": "Secret",
                "x": 0, "y": 0, "width": 4, "height": 4, "visible": false
            });
            p["slides"]["a"]["layerOrder"] = json!(["secret"]);
            p["assets"][0]["mediaKind"] = json!("gif");
        });
        let deck = Deck::open(&root).unwrap();
        assert_eq!(deck.layers.len(), 2);
        let secret = deck.layers.iter().find(|l| l.id == "secret").unwrap();
        assert!(!secret.visible);
        assert!(deck.on_slide(0).iter().all(|l| l.id != "secret"));
        let req = deck.request(0);
        assert!(!req.json.contains("\"secret\""));
        assert!(!deck.moves("secret"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn style_edit_recomputes_plain_and_undo_restores_exact_request() {
        let root = fixture("style-undo");
        let mut deck = Deck::open(&root).unwrap();
        let before = deck.clone();
        let first_req = deck.request(1);
        assert!(deck.layers[0].simple());
        assert!(deck.composite(1).is_none());

        let vals = json!({"cornerRadius": 12.0, "shadow": {"color": "#000000", "opacity": 0.4, "blur": 8.0, "offsetX": 0.0, "offsetY": 4.0}});
        assert!(crate::edit::apply_style(&mut deck, 0, vals.as_object().unwrap()).is_some());
        assert!(!deck.layers[0].plain && !deck.layers[0].simple());
        assert!(deck.composite(1).is_some_and(|r| r.full));
        let edited_req = deck.request(1);
        assert!(edited_req != first_req);
        let parsed: Value = serde_json::from_str(&edited_req.json).unwrap();
        assert_eq!(parsed["layers"][0]["layer"]["cornerRadius"], json!(12.0));
        assert_eq!(parsed["layers"][0]["layer"]["x"], json!(-4));

        // Undo restores the prior deck and identical render request.
        deck = before;
        assert!(deck.layers[0].simple());
        assert!(deck.composite(1).is_none());
        assert!(deck.request(1) == first_req);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn background_edit_emits_background_value_and_undo_clears_it() {
        let root = fixture("bg-undo");
        let mut deck = Deck::open(&root).unwrap();
        let before = deck.clone();
        let first_req = deck.request(0);
        assert!(!first_req.json.contains("backgroundValue"));

        let grad = json!({"kind": "gradient", "type": "linear", "angle": 90, "stops": [{"offset": 0, "color": "#ff0000"}, {"offset": 1, "color": "#0000ff"}]});
        assert!(crate::edit::set_background(&mut deck, 0, &grad));
        let edited_req = deck.request(0);
        let parsed: Value = serde_json::from_str(&edited_req.json).unwrap();
        assert_eq!(parsed["backgroundValue"], grad);
        assert!(deck.composite(0).is_some());

        deck = before;
        assert!(deck.request(0) == first_req);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn rounded_and_bordered_photos_stay_plain_for_gpui() {
        let mut deck = Deck::new();
        let mut l = Layer::new("a.png".into());
        l.id = "p".into();
        deck.layers.push(l);
        let style = json!({"cornerRadius": 12.5, "strokeWidth": 13.0, "stroke": "#ffffff80"});
        assert!(crate::edit::apply_style(&mut deck, 0, style.as_object().unwrap()).is_some());
        assert!(deck.layers[0].simple());
        assert_eq!(deck.layers[0].corner_radius(), 12.5);
        assert_eq!(deck.layers[0].border(), Some((0xffffff80, 13.0)));

        // Transparent stroke reports no border.
        let clear = json!({"stroke": "transparent"});
        assert!(crate::edit::apply_style(&mut deck, 0, clear.as_object().unwrap()).is_some());
        assert_eq!(deck.layers[0].border(), None);
    }

    #[test]
    fn plan_isolates_blend_groups_and_keeps_sprite_requests_position_independent() {
        let mut deck = Deck::new();
        let mut a = Layer::new("a.png".into());
        (a.id, a.slide, a.x, a.y, a.w, a.h) = ("a".into(), 0, 0., 0., 500., 500.);
        let mut b = Layer::new("b.png".into());
        (b.id, b.slide, b.x, b.y, b.w, b.h) = ("b".into(), 0, 200., 0., 500., 500.);
        b.seam = Some(Arc::new(json!({"targetLayerID": "a", "edge": "left"})));
        let mut top_photo = Layer::new("c.png".into());
        (
            top_photo.id,
            top_photo.slide,
            top_photo.x,
            top_photo.y,
            top_photo.w,
            top_photo.h,
        ) = ("c".into(), 0, 400., 100., 400., 400.);
        let text = crate::edit::make_text(&deck, 0, None);
        deck.layers = vec![a, b, top_photo, text];

        let plan = deck.plan(0);
        // Sprite requests are always position-independent on all platforms.
        let before_sprite = deck.sprite_request(&deck.layers[3]);
        deck.layers[3].x += 123.;
        deck.layers[3].y += 45.;
        assert_eq!(deck.sprite_request(&deck.layers[3]), before_sprite);
        deck.layers[3].x -= 123.;
        deck.layers[3].y -= 45.;

        if cfg!(target_os = "macos") {
            // Bottom blend pair [a, b] forms one opaque group; c is a direct GPUI photo; text is a sprite.
            assert!(matches!(&plan[0], Part::Group { layers, .. } if layers == &[0, 1]));
            assert_eq!(plan.len(), 3);
            assert!(matches!(plan[1], Part::Photo(2)));
            let Part::Sprite {
                request: before_req,
                ..
            } = &plan[2]
            else {
                panic!("expected sprite for text layer");
            };
            let before_req = before_req.clone();
            let before_group = plan[0].clone();

            // Moving the photo above the blend group leaves the blend group's request untouched.
            deck.layers[2].x += 50.;
            assert_eq!(deck.plan(0)[0], before_group);

            // Moving the text layer leaves its sprite request byte-for-byte identical.
            deck.layers[3].x += 123.;
            deck.layers[3].y += 45.;
            let Part::Sprite {
                request: after_req, ..
            } = &deck.plan(0)[2]
            else {
                panic!("expected sprite for text layer");
            };
            assert_eq!(after_req, &before_req);
        } else {
            assert!(matches!(&plan[0], Part::Group { layers, .. } if layers == &[0, 1, 2, 3]));
        }
    }

    #[test]
    fn plan_skips_group_on_neighbor_slide_when_blend_partner_does_not_reach_it() {
        let mut deck = Deck::new();
        let mut a = Layer::new("a.png".into());
        (a.id, a.slide, a.x, a.y, a.w, a.h) = ("a".into(), 0, 0., 0., 1080., 700.);
        let mut b = Layer::new("b.png".into());
        // Dragged 30px past slide 0 into slide 1 while its partner stays strictly on slide 0.
        (b.id, b.slide, b.x, b.y, b.w, b.h) = ("b".into(), 0, 30., 500., 1080., 700.);
        b.seam = Some(Arc::new(json!({"targetLayerID": "a", "edge": "top"})));
        deck.layers = vec![a, b];

        // Slide 0 contains the overlap and composites both layers.
        let p0 = deck.plan(0);
        assert!(matches!(&p0[0], Part::Group { layers, .. } if layers == &[0, 1]));

        // Slide 1 only sees the unblended overhang of `b` and stays a plain GPUI photo.
        let p1 = deck.plan(1);
        assert!(matches!(p1[0], Part::Solid(_)));
        assert!(matches!(p1[1], Part::Photo(1)));
        assert_eq!(p1.len(), 2);

        // A double exposure only changes the overlap, unless it hides all but its partner's subjects.
        let seam = deck.layers[1].seam.clone();
        for (area, parts) in [("everywhere", false), ("subject", true)] {
            deck.layers[1].seam = Some(Arc::new(json!({
                "targetLayerID": "a", "style": "doubleExposure", "exposureArea": area
            })));
            assert_eq!(
                matches!(deck.plan(1)[0], Part::Group { .. }),
                parts,
                "{area}"
            );
        }
        deck.layers[1].seam = seam;

        // Once the partner also reaches slide 1, slide 1 forms a blend group.
        deck.layers[0].x = 20.;
        let p1_overlap = deck.plan(1);
        assert!(matches!(&p1_overlap[0], Part::Group { layers, .. } if layers == &[0, 1]));
    }

    /// Blends are drawn one way while they change and another when they are still or exported.
    #[cfg(target_os = "macos")]
    #[test]
    fn live_blends_match_still_ones() {
        let root = fixture("live-seam");
        let picture = |name: &str, tint: [u8; 3]| {
            image::RgbImage::from_fn(600, 480, |x, y| {
                let wave = ((x as f32 / 23.).sin() * (y as f32 / 31.).cos() * 50.) as i32;
                let base = [x as i32 / 4, y as i32 / 4, (x + y) as i32 / 8];
                image::Rgb(
                    [0, 1, 2]
                        .map(|c| (i32::from(tint[c]) / 2 + base[c] + wave).clamp(0, 255) as u8),
                )
            })
            .save(root.join("Media").join(name))
            .unwrap();
        };
        picture("a.png", [40, 120, 220]);
        picture("b.png", [230, 90, 40]);
        let asset = |id: &str| {
            json!({"id": id, "name": id, "mime": "image/png", "contentType": "public.png",
                "fileName": format!("{id}.png"), "width": 600, "height": 480, "size": 1,
                "hash": id, "mediaKind": "image", "duration": 0})
        };
        let layer = |id: &str, x: i32, y: i32| json!({"id": id, "assetId": id, "kind": "image", "x": x, "y": y, "width": 600, "height": 480, "mask": "rect"});
        let (mut failures, mut looks) = (vec![], std::collections::HashSet::new());
        let shapes = [
            json!({}),
            json!({"tilt": 0.5, "curve": 0.4, "wave": 0.3, "waveCount": 3, "taper": 0.5, "position": 0.4}),
            json!({"offsetX": 12, "offsetY": -7, "seed": 3, "roughness": 0.6, "textureScale": 1.7}),
            json!({"analysis": true}),
            json!({"analysis": true, "colorReach": "wholePhoto", "colorMatch": 0.7, "alignment": 0.5, "adaptiveWidth": true}),
            json!({"analysis": true, "toneMatch": 0.6}),
        ];
        let exposures = [
            json!({}),
            json!({"exposureMode": "screen", "exposureMix": 0.3, "exposureColor": 0}),
            json!({"exposureMode": "lighten", "exposureMix": 0.7, "exposureContrast": 1}),
            json!({"exposureMode": "multiply", "exposureFade": 0.6}),
            json!({"exposureMode": "overlay", "exposureMix": 0.4, "exposureContrast": 0.4, "exposureColor": 0.5}),
        ];
        // Version 2 is the first refined look, which saved blends keep. The Brush changed since.
        let seams: &[(i32, &str)] = &[
            (2, "clean"),
            (2, "organic"),
            (2, "brush"),
            (2, "grain"),
            (3, "brush"),
        ];
        let styles: &[(&str, &[(i32, &str)])] = &[
            ("soft", seams),
            ("seamless", seams),
            ("doubleExposure", &[(3, "clean")]),
        ];
        for (edge, x, y) in [
            ("top", 0, 240),
            ("bottom", 0, -240),
            ("left", 300, 0),
            ("right", -300, 0),
        ] {
            for (style, textures) in styles {
                for (version, texture) in *textures {
                    for shape in if *style == "doubleExposure" {
                        &exposures[..]
                    } else {
                        &shapes[..]
                    } {
                        let mut blend = json!({"version": version, "targetLayerID": "a", "edge": edge,
                            "style": style, "edgeStyle": texture, "width": 120, "position": 0.5});
                        for (k, v) in shape.as_object().unwrap() {
                            blend[k] = v.clone();
                        }
                        if blend["analysis"] == true {
                            let source = |id: &str, x: i32, y: i32| {
                                json!({"assetID": id, "x": x, "y": y, "width": 600, "height": 480, "rotation": 0,
                                    "cropOffsetX": 0, "cropOffsetY": 0, "cropScale": 1, "cornerRadius": 0, "mask": "rect"})
                            };
                            blend["analysis"] = json!({
                                "foreground": source("b", x, y), "background": source("a", 0, 0), "edge": edge,
                                "gain": [1.1, 0.9, 1.2], "bias": [0.01, 0., -0.01], "shiftX": 4, "shiftY": -3,
                                "alignmentFound": true, "path": [0.4, 0.55, 0.6, 0.45], "softPath": [0.6, 0.5, 0.4],
                                "regionGain": [1.1, 0.9, 1.2, 0.8, 1.1, 1.0], "regionBias": [0.01, 0, 0, 0, 0.02, 0],
                                "regionTone": [1.8, 1.5, 1.2, 0.6, 0.7, 0.9],
                                "regionShift": [4, -3, -2, 5], "widthProfile": [0.6, 1.4, 1.0]
                            });
                        }
                        let name = format!("{edge} {style} {texture} v{version} {shape}");
                        change(&root, |p| {
                            p["format"] = json!({"name": "Test", "width": 600, "height": 720});
                            p["assets"] = json!([asset("a"), asset("b")]);
                            p["slides"]["a"]["layerOrder"] = json!(["a", "b"]);
                            p["slides"]["b"]["layerOrder"] = json!([]);
                            p["layers"] = json!({"a": layer("a", 0, 0), "b": layer("b", x, y)});
                            p["layers"]["b"]["seamBlend"] = blend;
                        });
                        let request = Deck::open(&root).unwrap().request(0);
                        let still = crate::backend::draw(&request, 0., 1., &mut 0)
                            .unwrap()
                            .unwrap();
                        let live = crate::backend::surface_pixels(&request, 1.).unwrap();
                        let (mean, max) = crate::gesture::difference(&still, &live, 2);
                        looks.insert(still.into_raw());
                        if mean > 1. || max > 12. {
                            failures.push(format!("{name}: mean {mean:.2}, max {max:.0}"));
                        }
                    }
                }
            }
        }
        fs::remove_dir_all(root).unwrap();
        assert!(
            failures.is_empty(),
            "{} differ:\n{}",
            failures.len(),
            failures.join("\n")
        );
    }

    #[test]
    fn plan_places_standalone_plain_movies_directly_and_keeps_blended_videos_grouped() {
        let mut deck = Deck::new();
        let mut v1 = Layer::new("clip1.mp4".into());
        (v1.id, v1.slide, v1.x, v1.y, v1.w, v1.h) = ("v1".into(), 0, 40., 60., 998., 560.);
        let mut v2 = Layer::new("clip2.mp4".into());
        (v2.id, v2.slide, v2.x, v2.y, v2.w, v2.h) = ("v2".into(), 0, 40., 690., 998., 560.);
        deck.layers = vec![v1, v2];

        let plan = deck.plan(0);
        if cfg!(target_os = "macos") {
            assert_eq!(plan.len(), 3);
            assert!(matches!(plan[0], Part::Solid(_)));
            assert!(matches!(plan[1], Part::Video(0)));
            assert!(matches!(plan[2], Part::Video(1)));

            // Blending v2 onto v1 puts both back into a single compositor group.
            deck.layers[1].seam = Some(Arc::new(json!({"targetLayerID": "v1", "edge": "top"})));
            let blended = deck.plan(0);
            assert_eq!(blended.len(), 1);
            assert!(matches!(&blended[0], Part::Group { layers, .. } if layers == &[0, 1]));

            // Removing the blend but adding a corner radius forces v2 into a group while v1 stays direct only if above;
            // since group anchors at 0, v2 at index 1 groups [0, 1].
            deck.layers[1].seam = None;
            Arc::make_mut(&mut deck.layers[1].data)["cornerRadius"] = json!(16.0);
            let rounded = deck.plan(0);
            assert!(matches!(&rounded[0], Part::Group { layers, .. } if layers == &[0, 1]));
        } else {
            assert!(matches!(&plan[0], Part::Group { layers, .. } if layers == &[0, 1]));
        }
    }
}
