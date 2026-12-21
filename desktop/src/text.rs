//! Text boxes: how big they are, and typing in them right on the canvas. The renderer keeps
//! drawing the layer while it is edited, so nothing shifts when typing starts or ends.
use crate::{
    ACCENT, Studio, backend,
    drag::turn,
    edit, looks,
    scene::{Deck, Kind, Layer, rgba_hex},
};
use gpui::{
    Bounds, ClipboardItem, Context, EntityInputHandler, Pixels, Point, UTF16Selection, Window, px,
};
use serde_json::{Value, json};
use std::{
    ops::Range,
    sync::Arc,
    time::{Duration, Instant},
};
use unicode_segmentation::UnicodeSegmentation;

/// Shown in an empty box until something is typed. It is never part of the document.
pub const HINT: &str = "Type something";
/// The most of a slide's width a box takes before its text wraps.
const ROOM: f32 = 0.9;
const BLINK: Duration = Duration::from_millis(530);

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Line {
    pub top: f32,
    /// Offsets into the text where the caret can go, and how far right each one is.
    pub carets: Vec<(usize, f32)>,
}
impl Line {
    fn start(&self) -> usize {
        self.carets.first().map_or(0, |c| c.0)
    }
    fn end(&self) -> usize {
        self.carets.last().map_or(0, |c| c.0)
    }
    fn x(&self, at: usize) -> f32 {
        let past = self.carets.partition_point(|c| c.0 < at);
        let caret = self.carets.get(past).or(self.carets.last());
        caret.map_or(0., |c| c.1)
    }
}
/// Where a layer's text is drawn, from the layer's corner.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Layout {
    pub height: f32,
    pub step: f32,
    /// The font size in use, which Shrink to Fit can make smaller than the layer's.
    pub size: f32,
    /// The widest line's width when nothing wraps.
    pub natural: f32,
    pub lines: Vec<Line>,
}
impl Layout {
    /// Reads what Swift sends, turning its UTF-16 offsets into byte offsets.
    #[cfg_attr(not(any(target_os = "macos", test)), allow(dead_code))]
    pub fn parse(map: &Value, text: &str) -> Option<Self> {
        let number = |v: &Value| v.as_f64().map(|v| v as f32).filter(|v| v.is_finite());
        let mut bytes = vec![];
        for (i, c) in text.char_indices() {
            bytes.push(Some(i));
            bytes.extend(std::iter::repeat_n(None, c.len_utf16() - 1));
        }
        bytes.push(Some(text.len()));
        let line = |l: &Value| {
            let start = l["start"].as_u64()? as usize;
            let carets = l["carets"].as_array()?.iter().enumerate();
            let carets = carets.filter_map(|(i, x)| Some(((*bytes.get(start + i)?)?, number(x)?)));
            Some(Line {
                top: number(&l["top"])?,
                carets: carets.collect(),
            })
        };
        Some(Self {
            height: number(&map["height"])?,
            step: number(&map["step"])?,
            size: number(&map["size"])?,
            natural: number(&map["natural"])?,
            lines: map["lines"].as_array()?.iter().filter_map(line).collect(),
        })
    }
}

fn words(l: &Layer) -> &str {
    l.data["text"].as_str().unwrap_or_default()
}
fn set_words(l: &mut Layer, text: &str) {
    Arc::make_mut(&mut l.data)["text"] = json!(text);
}
/// An empty box is as big as its hint, with the caret where the hint starts.
fn layout(l: &Layer, deck_w: f32) -> Option<Layout> {
    if !words(l).is_empty() {
        return backend::text_layout(&l.flat_json(deck_w));
    }
    let mut hint = l.clone();
    set_words(&mut hint, HINT);
    let mut layout = backend::text_layout(&hint.flat_json(deck_w))?;
    layout.lines.truncate(1);
    for line in &mut layout.lines {
        line.carets.truncate(1);
    }
    Some(layout)
}

/// How a text box gets its size.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Sizing {
    /// It is as wide as its text, until that fills the slide.
    Auto,
    /// Its width is the user's, and text wraps inside it.
    Fixed,
    /// Both sides are the user's, and text gets smaller to fit.
    Shrink,
}
impl Sizing {
    pub fn label(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Fixed => "fixed",
            Self::Shrink => "shrink",
        }
    }
}
/// The width of a box around its text. The room to spare keeps the web app, which measures
/// slightly differently, from wrapping the last word.
fn snug(layout: &Layout, l: &Layer, deck_w: f32) -> f32 {
    loose(layout, l).min((deck_w * ROOM).floor())
}
/// The width of a box that never wraps its text.
fn loose(layout: &Layout, l: &Layer) -> f32 {
    let spacing = l.data["letterSpacing"].as_f64().unwrap_or(0.).max(0.) as f32;
    (layout.natural * 1.01 + spacing).ceil() + 2.
}
/// Whether a box follows its text shows in its width, so the project format needs no new field.
pub fn sizing(l: &Layer, deck_w: f32) -> Sizing {
    if l.data["autoFit"] == true {
        return Sizing::Shrink;
    }
    match layout(l, deck_w) {
        Some(found) if (snug(&found, l, deck_w) - l.w).abs() < 1.5 => Sizing::Auto,
        _ => Sizing::Fixed,
    }
}
/// The point of a box that stays put when its text changes its size: the top, on the side the
/// text is aligned to.
pub fn anchor(l: &Layer) -> [f32; 2] {
    let x = match l.data["align"].as_str() {
        Some("center") => 0.5,
        Some("right") => 1.,
        _ => 0.,
    };
    [x, 0.]
}
/// Sizes a box to its text. The point `[across, down]` of `old`, as fractions, stays put.
pub fn fit(l: &mut Layer, old: &Layer, sizing: Sizing, [ax, ay]: [f32; 2], deck_w: f32) {
    if sizing != Sizing::Shrink {
        if sizing == Sizing::Auto
            && let Some(found) = layout(l, deck_w)
        {
            l.w = snug(&found, l, deck_w);
        }
        if let Some(found) = layout(l, deck_w) {
            l.h = found.height.max(1.);
        }
    }
    let pin = turn(old, [old.x + ax * old.w, old.y + ay * old.h], false);
    let (s, c) = l.angle.to_radians().sin_cos();
    let (dx, dy) = ((0.5 - ax) * l.w, (0.5 - ay) * l.h);
    l.x = pin[0] + dx * c - dy * s - l.w / 2.;
    l.y = pin[1] + dx * s + dy * c - l.h / 2.;
}
/// After a change of style, keeps a box's sizing and its place.
pub fn refit(l: &mut Layer, old: &Layer, deck_w: f32) {
    if l.kind != Kind::Text || l.data["autoFit"] == true {
        return;
    }
    let sizing = sizing(old, deck_w);
    let at = anchor(l);
    fit(l, old, sizing, at, deck_w);
}
/// Changes how a text box gets its size. `to` is a `Sizing` label.
fn set_sizing(l: &mut Layer, to: &str, width: f32) -> bool {
    if l.kind != Kind::Text || l.locked || sizing(l, width).label() == to {
        return false;
    }
    let old = l.clone();
    if let Some(data) = Arc::make_mut(&mut l.data).as_object_mut() {
        data.remove("autoFit");
        if to == "shrink" {
            data.insert("autoFit".into(), json!(true));
        }
    }
    let sizing = match to {
        "auto" => Sizing::Auto,
        "shrink" => Sizing::Shrink,
        _ => Sizing::Fixed,
    };
    let at = anchor(l);
    if sizing == Sizing::Fixed {
        l.w = width * 0.8;
    }
    fit(l, &old, sizing, at, width);
    true
}
/// Scales the letters and everything measured against them.
pub fn scale(l: &mut Layer, by: f32) {
    let data = Arc::make_mut(&mut l.data);
    let mut times = |path: &[&str]| {
        let mut at = &mut *data;
        for key in path {
            match at.get_mut(*key) {
                Some(next) => at = next,
                None => return,
            }
        }
        if let Some(v) = at.as_f64() {
            *at = json!((v * f64::from(by) * 1000.).round() / 1000.);
        }
    };
    for path in [
        &["fontSize"][..],
        &["letterSpacing"],
        &["strokeWidth"],
        &["highlight", "padding"],
        &["highlight", "radius"],
        &["shadow", "blur"],
        &["shadow", "offsetX"],
        &["shadow", "offsetY"],
    ] {
        times(path);
    }
}

/// Resizes a text box. Corners scale its letters, and sides set the width it wraps at. `width`
/// is what the dragged handle asks for, and `center` keeps the middle in place.
pub fn resize(
    l: &mut Layer,
    old: &Layer,
    sizing: Sizing,
    (hx, hy): (i8, i8),
    width: f32,
    center: bool,
    deck_w: f32,
) {
    let side = |h: i8| {
        if center { 0.5 } else { f32::from(1 - h) / 2. }
    };
    l.data = old.data.clone();
    l.w = width;
    if hy == 0 {
        // Narrower than a letter, every letter would get a line of its own.
        let size = old.data["fontSize"].as_f64().unwrap_or(96.) as f32;
        l.w = l.w.max(size.min(old.w));
        fit(l, old, Sizing::Fixed, [side(hx), 0.], deck_w);
    } else {
        scale(l, width / old.w.max(1.));
        // Text that wraps, or is about to, keeps its lines while it grows or shrinks.
        let full = (deck_w * ROOM).floor();
        let wraps = |l: &Layer| layout(l, deck_w).is_none_or(|found| loose(&found, l) > full);
        let sizing = if sizing == Sizing::Auto && (wraps(old) || wraps(l)) {
            Sizing::Fixed
        } else {
            sizing
        };
        fit(l, old, sizing, [side(hx), side(hy)], deck_w);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Motion {
    Left,
    Right,
    WordLeft,
    WordRight,
    Up,
    Down,
    LineStart,
    LineEnd,
    Start,
    End,
}
#[derive(Clone, Copy, PartialEq)]
enum Change {
    Type,
    Erase,
    Other,
}

/// The text being typed and its selection, in byte offsets.
#[derive(Default)]
pub struct Editor {
    pub text: String,
    /// Where the selection began, and the end that moves.
    anchor: usize,
    head: usize,
    /// What an input method is still composing.
    marked: Option<Range<usize>>,
    /// How far right Up and Down aim for.
    goal: Option<f32>,
    past: Vec<(String, usize, usize)>,
    future: Vec<(String, usize, usize)>,
    last: Option<Change>,
    pub layout: Layout,
}
impl Editor {
    fn new(text: String) -> Self {
        let head = text.len();
        Self {
            text,
            head,
            ..Default::default()
        }
    }
    pub fn range(&self) -> Range<usize> {
        self.anchor.min(self.head)..self.anchor.max(self.head)
    }
    fn select(&mut self, anchor: usize, head: usize) {
        (self.anchor, self.head) = (anchor, head);
        (self.goal, self.last) = (None, None);
    }
    fn state(&self) -> (String, usize, usize) {
        (self.text.clone(), self.anchor, self.head)
    }
    fn replace(&mut self, range: Range<usize>, new: &str, change: Change) {
        // A run of typing or erasing is one step, broken at each new word.
        let joins = change != Change::Other
            && self.last == Some(change)
            && !new.starts_with(char::is_whitespace);
        if !joins {
            self.past.push(self.state());
        }
        self.future.clear();
        let at = range.start + new.len();
        self.text.replace_range(range, new);
        self.select(at, at);
        self.last = Some(change);
    }
    fn insert(&mut self, range: Option<Range<usize>>, new: &str) {
        let composed = self.marked.take();
        let range = range
            .or_else(|| composed.clone())
            .unwrap_or_else(|| self.range());
        let new = new.replace("\r\n", "\n").replace('\r', "\n");
        let new: String = new
            .chars()
            .filter(|c| !c.is_control() || matches!(c, '\n' | '\t'))
            .collect();
        if new.is_empty() && range.is_empty() {
            return;
        }
        if composed.is_some() {
            // The step began with the composition.
            self.text.replace_range(range.clone(), &new);
            let at = range.start + new.len();
            return self.select(at, at);
        }
        let typed = range.is_empty() && new.graphemes(true).count() == 1;
        let change = if typed { Change::Type } else { Change::Other };
        self.replace(range, &new, change);
    }
    fn compose(&mut self, range: Option<Range<usize>>, new: &str, select: Option<Range<usize>>) {
        let range = range
            .or_else(|| self.marked.clone())
            .unwrap_or_else(|| self.range());
        if self.marked.is_none() {
            self.past.push(self.state());
            self.future.clear();
        }
        self.text.replace_range(range.clone(), new);
        let start = range.start;
        self.marked = (!new.is_empty()).then(|| start..start + new.len());
        let select = select.unwrap_or(new.len()..new.len());
        self.select(start + select.start, start + select.end);
    }
    fn erase(&mut self, motion: Motion) {
        let range = match self.range() {
            r if r.is_empty() => {
                let to = self.target(motion);
                self.head.min(to)..self.head.max(to)
            }
            r => r,
        };
        if !range.is_empty() {
            self.replace(range, "", Change::Erase);
        }
    }
    fn step(&mut self, back: bool) -> bool {
        let state = self.state();
        let (from, to) = if back {
            (&mut self.past, &mut self.future)
        } else {
            (&mut self.future, &mut self.past)
        };
        let Some((text, anchor, head)) = from.pop() else {
            return false;
        };
        to.push(state);
        self.text = text;
        self.marked = None;
        self.select(anchor, head);
        true
    }
    fn go(&mut self, motion: Motion, extend: bool) {
        let range = self.range();
        // An arrow key leaves a selection at the side it points to.
        let to = match motion {
            Motion::Left if !extend && !range.is_empty() => range.start,
            Motion::Right if !extend && !range.is_empty() => range.end,
            _ => self.target(motion),
        };
        let vertical = matches!(motion, Motion::Up | Motion::Down);
        let goal = vertical.then(|| self.goal.unwrap_or_else(|| self.caret().1));
        self.select(if extend { self.anchor } else { to }, to);
        self.goal = goal;
    }
    fn target(&self, motion: Motion) -> usize {
        let (text, at) = (&self.text, self.head);
        let (line, _) = self.caret();
        let vertical = |to: Option<usize>, edge: usize| match to {
            Some(to) if to < self.layout.lines.len() => {
                self.nearest(to, self.goal.unwrap_or_else(|| self.caret().1))
            }
            _ => edge,
        };
        match motion {
            Motion::Left => text[..at]
                .grapheme_indices(true)
                .next_back()
                .map_or(0, |g| g.0),
            Motion::Right => text[at..]
                .graphemes(true)
                .next()
                .map_or(at, |g| at + g.len()),
            Motion::WordLeft => text
                .unicode_word_indices()
                .rfind(|w| w.0 < at)
                .map_or(0, |w| w.0),
            Motion::WordRight => text
                .unicode_word_indices()
                .map(|(i, w)| i + w.len())
                .find(|end| *end > at)
                .unwrap_or(text.len()),
            Motion::Up => vertical(line.checked_sub(1), 0),
            Motion::Down => vertical(Some(line + 1), text.len()),
            Motion::LineStart => self.layout.lines.get(line).map_or(0, Line::start),
            Motion::LineEnd => self.line_end(line),
            Motion::Start => 0,
            Motion::End => text.len(),
        }
    }
    /// The line the caret is on, and how far right it is.
    fn caret(&self) -> (usize, f32) {
        let lines = &self.layout.lines;
        let line = lines.partition_point(|l| l.start() <= self.head).max(1) - 1;
        (line, lines.get(line).map_or(0., |l| l.x(self.head)))
    }
    /// The last place for the caret on a line. Where text wraps, that is before the space.
    fn line_end(&self, line: usize) -> usize {
        let Some(l) = self.layout.lines.get(line) else {
            return self.text.len();
        };
        let wraps = self.layout.lines.get(line + 1);
        if wraps.is_some_and(|next| next.start() == l.end()) && l.end() > l.start() {
            let last = self.text[..l.end()].grapheme_indices(true).next_back();
            return last.map_or(0, |g| g.0);
        }
        l.end()
    }
    fn nearest(&self, line: usize, x: f32) -> usize {
        let end = self.line_end(line);
        let carets = self.layout.lines[line].carets.iter();
        carets
            .filter(|c| c.0 <= end && self.starts(c.0))
            .min_by(|a, b| (a.1 - x).abs().total_cmp(&(b.1 - x).abs()))
            .map_or(end, |c| c.0)
    }
    /// Whether the caret may stand here, and not inside an emoji or accented letter.
    fn starts(&self, at: usize) -> bool {
        use unicode_segmentation::GraphemeCursor;
        let mut cursor = GraphemeCursor::new(at, self.text.len(), true);
        cursor.is_boundary(&self.text, 0).unwrap_or(true)
    }
    /// The closest place for the caret to a point, from the layer's corner.
    fn index(&self, [x, y]: [f32; 2]) -> usize {
        let lines = &self.layout.lines;
        if lines.is_empty() {
            return 0;
        }
        let line = lines.partition_point(|l| l.top <= y).max(1) - 1;
        self.nearest(line, x)
    }
    /// The word, or the space between words, around an offset.
    fn word(&self, at: usize) -> Range<usize> {
        let mut words = self.text.split_word_bound_indices();
        let found = words.rfind(|(i, _)| *i <= at);
        found.map_or(at..at, |(i, w)| i..i + w.len())
    }
    fn paragraph(&self, at: usize) -> Range<usize> {
        let start = self.text[..at].rfind('\n').map_or(0, |i| i + 1);
        start
            ..self.text[at..]
                .find('\n')
                .map_or(self.text.len(), |i| at + i)
    }
    /// Boxes `[left, top, right, bottom]` around part of the text, one for each line.
    fn boxes(&self, range: Range<usize>) -> Vec<[f32; 4]> {
        let lines = self.layout.lines.iter();
        lines
            .filter(|l| l.start() < range.end && l.end() >= range.start)
            .map(|l| {
                let from = l.x(range.start.max(l.start()));
                let mut to = l.x(range.end.min(l.end()));
                // A selected line break shows as a sliver.
                if range.end > l.end() && to - from < 1. {
                    to = from + self.layout.size * 0.25;
                }
                [from, l.top, to, l.top + self.layout.step]
            })
            .collect()
    }
    fn caret_box(&self) -> [f32; 4] {
        let (line, x) = self.caret();
        let top = self.layout.lines.get(line).map_or(0., |l| l.top);
        // Wide line spacing doesn't make a taller caret.
        let tall = self.layout.step.min(self.layout.size * 1.2);
        let top = top + (self.layout.step - tall) / 2.;
        [x, top, x, top + tall]
    }

    fn to_utf16(&self, at: usize) -> usize {
        self.text[..at].encode_utf16().count()
    }
    fn bytes(&self, range: &Range<usize>) -> Range<usize> {
        let start = offset(&self.text, range.start);
        start..offset(&self.text, range.end).max(start)
    }
}
/// The byte offset of a UTF-16 offset.
fn offset(text: &str, at: usize) -> usize {
    let mut units = 0;
    for (i, c) in text.char_indices() {
        if units >= at {
            return i;
        }
        units += c.len_utf16();
    }
    text.len()
}

/// A text box open for typing.
pub struct Typing {
    pub id: String,
    /// The document before, for a single undo step.
    pub before: Deck,
    /// This made the box, so leaving it empty takes it away again.
    added: bool,
    sizing: Sizing,
    pub editor: Editor,
    /// When the caret last moved. It starts each blink visible.
    moved: Instant,
}
impl Typing {
    /// How long the panels should still wait, because nobody reads them while typing and their
    /// thumbnails take time to redraw.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub fn rushing(&self) -> Option<Duration> {
        let typed = self.editor.last.is_some() || self.editor.marked.is_some();
        let pause = Duration::from_millis(200);
        pause.checked_sub(self.moved.elapsed()).filter(|_| typed)
    }
}
/// What to paint over the text: polygons on the whole canvas.
pub struct Marks {
    pub selection: Vec<[[f32; 2]; 4]>,
    /// The caret, and what underlines text an input method is composing.
    pub lines: Vec<[[f32; 2]; 2]>,
    /// The caret is the color of the text, so it shows wherever the text does.
    pub color: u32,
}

impl Typing {
    /// A canvas point from the layer's corner, along its own axes.
    fn local(l: &Layer, p: [f32; 2]) -> [f32; 2] {
        let [x, y] = turn(l, p, true);
        [x - l.x, y - l.y]
    }
    pub fn marks(&self, l: &Layer) -> Marks {
        let at = |x: f32, y: f32| turn(l, [l.x + x, l.y + y], false);
        let quad = |[a, b, c, d]: [f32; 4]| [at(a, b), at(c, b), at(c, d), at(a, d)];
        let e = &self.editor;
        let lines = e.marked.clone().map(|m| e.boxes(m)).unwrap_or_default();
        let on = (self.moved.elapsed().as_millis() / BLINK.as_millis()).is_multiple_of(2);
        let [x, top, _, bottom] = e.caret_box();
        let color = l.data["fill"].as_str().and_then(rgba_hex);
        Marks {
            color: color
                .filter(|c| c & 0xff > 0x80)
                .unwrap_or(ACCENT << 8 | 0xff),
            selection: e.boxes(e.range()).into_iter().map(quad).collect(),
            lines: lines
                .iter()
                .map(|[a, _, c, d]| [at(*a, *d), at(*c, *d)])
                .chain((on && e.range().is_empty()).then(|| [at(x, top), at(x, bottom)]))
                .collect(),
        }
    }
}

/// Whether what is behind a box around a point is dark, so light text reads better there. Only
/// the first `top` layers of the deck are behind it.
pub fn dark_behind(deck: &Deck, top: usize, slide: usize, at: [f32; 2], size: [f32; 2]) -> bool {
    let luma = |[r, g, b]: [f32; 3]| (0.299 * r + 0.587 * g + 0.114 * b) / 255.;
    // The light of a picture around a spot, where `place` finds a canvas point on it as a fraction.
    let around = |path: &std::path::Path, place: &dyn Fn([f32; 2], [f32; 2]) -> [f32; 2]| {
        let image = backend::glance(path)?;
        let (w, h) = image.dimensions();
        let pixel = |x: f32, y: f32| {
            let [x, y] = place([x, y], [w as f32, h as f32]);
            let x = (x * w as f32).clamp(0., w as f32 - 1.);
            let y = (y * h as f32).clamp(0., h as f32 - 1.);
            image.get_pixel(x as u32, y as u32).0.map(f32::from)
        };
        let step = |i: i32, size: f32| i as f32 / 16. * size;
        let spots = (-8..=8).flat_map(|i| (-8..=8).map(move |j| (i, j)));
        let spots = spots.map(|(i, j)| pixel(at[0] + step(i, size[0]), at[1] + step(j, size[1])));
        Some(spots.map(|[b, g, r, _]| luma([r, g, b])).sum::<f32>() / 289.)
    };
    let under: Vec<&Layer> = deck.layers[..top.min(deck.layers.len())]
        .iter()
        .filter(|l| l.visible && l.slide == slide && l.contains(at[0], at[1]))
        .collect();
    let photo = under.iter().enumerate().rev().find_map(|(i, l)| {
        let place = |p: [f32; 2], [w, h]: [f32; 2]| {
            let [px, py, pw, ph] = l.cover(w, h);
            let [x, y] = Typing::local(l, p);
            [(x - px) / pw, (y - py) / ph]
        };
        let light = l.kind.media().then(|| around(&l.path, &place)).flatten()?;
        Some((i + 1, light))
    });
    let (over, mut light) = photo.unwrap_or_else(|| {
        let back = &deck.slides[slide];
        let (w, h) = (deck.w as f32, deck.h as f32);
        let on_slide = [at[0] - slide as f32 * w, at[1]];
        let picture = back.background_asset_id().and_then(|id| {
            let path = &deck.media.iter().find(|m| m.id == id)?.path;
            // It covers the slide, so one pair of its sides is cut off.
            let place = |p: [f32; 2], [iw, ih]: [f32; 2]| {
                let k = (w / iw).max(h / ih);
                let x = (p[0] - slide as f32 * w - w / 2.) / (iw * k) + 0.5;
                [x, (p[1] - h / 2.) / (ih * k) + 0.5]
            };
            let dim = back.background["dim"].as_f64().unwrap_or(0.) as f32;
            Some(around(path, &place)? * (1. - dim))
        });
        let gradient = || looks::gradient_color(&back.background, on_slide, [w, h]);
        let light = picture.or_else(|| {
            let [r, g, b, _] = (back.background["kind"] == "gradient").then(gradient)??;
            Some(luma([r, g, b]))
        });
        let [_, r, g, b] = back.color.to_be_bytes().map(f32::from);
        (0, light.unwrap_or_else(|| luma([r, g, b])))
    });
    // Shapes on top of that cover it as far as they are opaque.
    for l in under[over..].iter().filter(|l| l.kind == Kind::Shape) {
        if let Some([r, g, b, a]) = l.data["fill"].as_str().and_then(looks::rgba) {
            let a = a / 255. * l.opacity;
            light += (luma([r, g, b]) - light) * a;
        }
    }
    light < 0.5
}

impl Studio {
    /// Adds a text box and starts typing in it, around a canvas point or the slide's middle.
    pub(crate) fn add_text(&mut self, c: &Value, at: Option<[f32; 2]>, cx: &mut Context<Self>) {
        let (w, h) = (self.deck.w as f32, self.deck.h as f32);
        let at = at.unwrap_or([(self.active as f32 + 0.5) * w, h / 2.]);
        let values = c["values"].as_object();
        let mut layer = edit::make_text(&self.deck, self.active, values);
        let dark = dark_behind(
            &self.deck,
            self.deck.layers.len(),
            self.active,
            at,
            [layer.w, layer.h],
        );
        if let Some(values) = c["dark"].as_object().filter(|_| dark) {
            // An effect measured from light letters, as outlines and highlights depend on them.
            layer = edit::make_text(&self.deck, self.active, Some(values));
        } else if dark && values.is_none_or(|v| !v.contains_key("fill")) {
            Arc::make_mut(&mut layer.data)["fill"] = json!("#ffffff");
        }
        (layer.x, layer.y) = (at[0] - layer.w / 2., at[1] - layer.h / 2.);
        let before = self.deck.clone();
        let id = edit::insert_on_slide(&mut self.deck, layer);
        self.revision += 1;
        self.begin(id, before, true, cx);
    }
    /// Starts typing in a text box, with everything selected or the caret at a canvas point.
    pub(crate) fn start_typing(&mut self, id: &str, at: Option<[f32; 2]>, cx: &mut Context<Self>) {
        let layer = self.deck.layers.iter().find(|l| l.id == id);
        if layer.is_none_or(|l| l.kind != Kind::Text || l.locked || !l.visible) {
            return;
        }
        self.begin(id.to_owned(), self.deck.clone(), false, cx);
        if let Some(at) = at {
            self.press_text(at, 1, false);
        }
    }
    fn begin(&mut self, id: String, before: Deck, added: bool, cx: &mut Context<Self>) {
        self.stop_typing();
        self.stop_crop();
        self.select_one(Some(id.clone()));
        self.space_down = false;
        let Some(i) = self.selection() else { return };
        let l = &self.deck.layers[i];
        self.typing = Some(Typing {
            id,
            before,
            added,
            sizing: sizing(l, self.deck.w as f32),
            editor: Editor::new(words(l).to_owned()),
            moved: Instant::now(),
        });
        self.measure_typing();
        self.keys_to_canvas(true);
        self.dirty = true;
        cx.notify();
        cx.spawn(async move |view, cx| {
            loop {
                let wait = view.update(cx, |s, cx| {
                    let t = s.typing.as_ref()?;
                    cx.notify();
                    let ran = t.moved.elapsed().as_millis() % BLINK.as_millis();
                    Some(BLINK - Duration::from_millis(ran as u64))
                });
                let Ok(Some(wait)) = wait else { return };
                cx.background_executor().timer(wait).await;
            }
        })
        .detach();
    }
    /// Ends a drag or typing, so what they changed is part of the document.
    pub(crate) fn settle(&mut self, cx: &mut Context<Self>) {
        self.space_down = false;
        self.finish(cx);
        self.stop_typing();
    }
    /// Ends typing. All of it becomes one undo step, and an empty box goes away.
    pub(crate) fn stop_typing(&mut self) {
        let Some(t) = self.typing.take() else { return };
        self.keys_to_canvas(false);
        self.dirty = true;
        let Some(i) = self.deck.layers.iter().position(|l| l.id == t.id) else {
            return;
        };
        if words(&self.deck.layers[i]).trim().is_empty() {
            self.select_one(None);
            if t.added {
                self.deck = t.before;
                self.revision += 1;
                return;
            }
            self.deck.layers.remove(i);
            self.deck.drop_lost_blends();
            return self.remember(t.before);
        }
        let old = t.before.layers.iter().find(|l| l.id == t.id);
        if old.is_none_or(|old| !old.same(&self.deck.layers[i])) {
            self.remember(t.before);
        }
    }
    fn typed_layer(&self) -> Option<usize> {
        let id = &self.typing.as_ref()?.id;
        self.deck.layers.iter().position(|l| l.id == *id)
    }
    fn measure_typing(&mut self) {
        let (Some(i), width) = (self.typed_layer(), self.deck.w as f32) else {
            return;
        };
        let found = layout(&self.deck.layers[i], width).unwrap_or_default();
        if let Some(t) = &mut self.typing {
            t.editor.layout = found;
            t.moved = Instant::now();
        }
    }
    /// Puts what was typed into the document.
    fn typed(&mut self) {
        let (Some(i), width) = (self.typed_layer(), self.deck.w as f32) else {
            return;
        };
        let Some(t) = &self.typing else { return };
        let l = &mut self.deck.layers[i];
        if words(l) != t.editor.text {
            let old = l.clone();
            set_words(l, &t.editor.text);
            let at = anchor(l);
            fit(l, &old, t.sizing, at, width);
            self.revision += 1;
        }
        self.measure_typing();
        self.dirty = true;
    }
    /// Catches up after a panel changed the text box being typed in.
    pub(crate) fn restyled(&mut self) {
        let Some(i) = self.typed_layer() else {
            return self.stop_typing();
        };
        let l = &self.deck.layers[i];
        let (text, sizing) = (words(l).to_owned(), sizing(l, self.deck.w as f32));
        if let Some(t) = &mut self.typing {
            t.sizing = sizing;
            if t.editor.text != text {
                t.editor = Editor::new(text);
                t.editor.anchor = t.editor.head;
            }
        }
        self.measure_typing();
    }
    /// Undo and redo while typing.
    pub(crate) fn step_typing(&mut self, back: bool) {
        if let Some(t) = &mut self.typing {
            t.editor.step(back);
        }
        self.typed();
    }
    /// A text layer that changes as the user types or drags, as it should look right now. It is
    /// drawn before the window is, so its letters keep up with the caret and the frame.
    pub(crate) fn live_text(&self) -> Option<(usize, Layer)> {
        let resized = self.drag.as_ref().filter(|d| d.resizing());
        let i = self
            .typed_layer()
            .or(resized.and_then(|_| self.selection()))?;
        let mut l = self.deck.layers[i].clone();
        if l.kind != Kind::Text {
            return None;
        }
        if words(&l).is_empty() {
            set_words(&mut l, HINT);
            l.opacity *= 0.45;
        }
        Some((i, l))
    }
    /// How the selected text box is sized.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub(crate) fn text_box(&self) -> Option<&'static str> {
        // With several layers selected, the panel shows the main one, or the first with text.
        let text = |i: &usize| self.deck.layers[*i].kind == Kind::Text;
        let main = self.selection().filter(text);
        let i = main.or_else(|| self.selected_indices().into_iter().find(text))?;
        Some(sizing(&self.deck.layers[i], self.deck.w as f32).label())
    }
    pub(crate) fn set_text_box(&mut self, to: &str) {
        let (before, width) = (self.deck.clone(), self.deck.w as f32);
        let mut changed = false;
        for i in self.selected_indices() {
            changed |= set_sizing(&mut self.deck.layers[i], to, width);
        }
        if changed {
            self.remember(before);
        }
    }

    /// Whether a canvas point is in the text box being typed in, or just outside it.
    pub(crate) fn over_typing(&self, [x, y]: [f32; 2]) -> bool {
        self.typed_layer()
            .is_some_and(|i| self.deck.layers[i].reaches(x, y, 8. / self.zoom))
    }
    /// A click in the text: the caret, then a word, then a paragraph.
    pub(crate) fn press_text(&mut self, at: [f32; 2], clicks: usize, extend: bool) {
        let Some(i) = self.typed_layer() else { return };
        let at = Typing::local(&self.deck.layers[i], at);
        let Some(t) = &mut self.typing else { return };
        let e = &mut t.editor;
        let to = e.index(at);
        let range = match clicks {
            1 => (if extend { e.anchor } else { to })..to,
            2 => e.word(to),
            _ => e.paragraph(to),
        };
        e.marked = None;
        e.select(range.start, range.end);
        t.moved = Instant::now();
    }
    fn type_with(&mut self, cx: &mut Context<Self>, f: impl FnOnce(&mut Editor)) {
        if let Some(t) = &mut self.typing {
            f(&mut t.editor);
            self.typed();
            cx.notify();
        }
    }
    pub(crate) fn move_caret(&mut self, motion: Motion, extend: bool, cx: &mut Context<Self>) {
        self.type_with(cx, |e| e.go(motion, extend));
    }
    pub(crate) fn erase(&mut self, motion: Motion, cx: &mut Context<Self>) {
        self.type_with(cx, |e| e.erase(motion));
    }
    pub(crate) fn new_line(&mut self, cx: &mut Context<Self>) {
        self.type_with(cx, |e| e.insert(None, "\n"));
    }
    pub(crate) fn select_text(&mut self, cx: &mut Context<Self>) {
        self.type_with(cx, |e| e.select(0, e.text.len()));
    }
    pub(crate) fn copy_text(&mut self, cut: bool, cx: &mut Context<Self>) {
        let Some(t) = &self.typing else { return };
        let range = t.editor.range();
        if range.is_empty() {
            return;
        }
        cx.write_to_clipboard(ClipboardItem::new_string(t.editor.text[range].to_owned()));
        if cut {
            self.type_with(cx, |e| e.insert(None, ""));
        }
    }
    pub(crate) fn paste_text(&mut self, cx: &mut Context<Self>) {
        if let Some(text) = cx.read_from_clipboard().and_then(|c| c.text()) {
            self.type_with(cx, |e| e.insert(None, &text));
        }
    }
}

impl Studio {
    /// Menus see keys first and some shortcuts are bare keys, so the window has to know that
    /// these are for the text.
    fn keys_to_canvas(&self, typing: bool) {
        #[cfg(target_os = "macos")]
        self.panels.typing(typing);
        let _ = typing;
    }
}

/// Typing, dictation, emoji and input methods reach the text through these.
impl EntityInputHandler for Studio {
    fn text_for_range(
        &mut self,
        range: Range<usize>,
        adjusted: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        let e = &self.typing.as_ref()?.editor;
        let range = e.bytes(&range);
        *adjusted = Some(e.to_utf16(range.start)..e.to_utf16(range.end));
        Some(e.text[range].to_owned())
    }
    fn selected_text_range(
        &mut self,
        _: bool,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<UTF16Selection> {
        let e = &self.typing.as_ref()?.editor;
        let range = e.range();
        Some(UTF16Selection {
            range: e.to_utf16(range.start)..e.to_utf16(range.end),
            reversed: e.head < e.anchor,
        })
    }
    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        let e = &self.typing.as_ref()?.editor;
        let m = e.marked.as_ref()?;
        Some(e.to_utf16(m.start)..e.to_utf16(m.end))
    }
    fn unmark_text(&mut self, _: &mut Window, cx: &mut Context<Self>) {
        self.type_with(cx, |e| e.marked = None);
    }
    fn replace_text_in_range(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.type_with(cx, |e| {
            let range = range.map(|r| e.bytes(&r));
            e.insert(range, text);
        });
    }
    fn replace_and_mark_text_in_range(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        select: Option<Range<usize>>,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.type_with(cx, |e| {
            let range = range.map(|r| e.bytes(&r));
            let select = select.map(|r| offset(text, r.start)..offset(text, r.end));
            e.compose(range, text, select);
        });
    }
    fn bounds_for_range(
        &mut self,
        range: Range<usize>,
        _: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        let l = &self.deck.layers[self.typed_layer()?];
        let e = &self.typing.as_ref()?.editor;
        let boxes = e.boxes(e.bytes(&range));
        let [a, b, c, d] = boxes.first().copied().unwrap_or_else(|| e.caret_box());
        let [ox, oy] = self.origin();
        let points = [[a, b], [c, b], [c, d], [a, d]].map(|[x, y]| {
            let [x, y] = turn(l, [l.x + x, l.y + y], false);
            [ox + x * self.zoom, oy + y * self.zoom]
        });
        let edge = |axis: usize, pick: fn(f32, f32) -> f32| {
            points.iter().map(|p| p[axis]).reduce(pick).unwrap_or(0.)
        };
        let corner = |pick| Point::new(px(edge(0, pick)), px(edge(1, pick)));
        Some(Bounds::from_corners(corner(f32::min), corner(f32::max)))
    }
    fn character_index_for_point(
        &mut self,
        at: Point<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<usize> {
        let at = self.to_canvas(at);
        let l = &self.deck.layers[self.typed_layer()?];
        let e = &self.typing.as_ref()?.editor;
        Some(e.to_utf16(e.index(Typing::local(l, at))))
    }
    fn set_selected_text_range(
        &mut self,
        range: Range<usize>,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.type_with(cx, |e| {
            let range = e.bytes(&range);
            e.select(range.start, range.end);
        });
    }
    fn text_length_utf16(&mut self, _: &mut Window, _: &mut Context<Self>) -> Option<usize> {
        let e = &self.typing.as_ref()?.editor;
        Some(e.to_utf16(e.text.len()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn deck(text: &str, values: Value) -> (Deck, Layer) {
        let deck = Deck::new();
        let mut all = values.as_object().cloned().unwrap_or_default();
        all.insert("text".into(), json!(text));
        let layer = edit::make_text(&deck, 0, Some(&all));
        (deck, layer)
    }
    fn editor(text: &str, l: &Layer, deck: &Deck) -> Editor {
        let mut e = Editor::new(text.into());
        e.select(text.len(), text.len());
        e.layout = layout(l, deck.w as f32).unwrap();
        e
    }

    #[test]
    fn swift_layouts_turn_into_byte_offsets() {
        let map = json!({"height": 20., "step": 10., "size": 8., "natural": 30., "lines": [
            {"start": 0, "top": 0., "carets": [0., 1., 2., 3., 4.]},
            {"start": 5, "top": 10., "carets": [0., 5.]},
        ]});
        let layout = Layout::parse(&map, "é😀a\nb").unwrap();
        let at: Vec<_> = layout.lines[0].carets.iter().map(|c| c.0).collect();
        // Half of a surrogate pair is no place for the caret.
        assert_eq!(at, [0, 2, 6, 7]);
        assert_eq!(layout.lines[1].carets, [(8, 0.), (9, 5.)]);
    }

    #[test]
    fn boxes_hug_their_text_until_it_fills_the_slide() {
        let (deck, l) = deck("Hello", json!({}));
        let w = deck.w as f32;
        assert_eq!(sizing(&l, w), Sizing::Auto);
        assert!(l.w > 200. && l.w < 300., "{}", l.w);

        for (align, pin) in [("left", 0.), ("center", 0.5), ("right", 1.)] {
            let mut old = l.clone();
            Arc::make_mut(&mut old.data)["align"] = json!(align);
            let mut new = old.clone();
            set_words(&mut new, "Hello there");
            refit(&mut new, &old, w);
            assert!(new.w > old.w);
            assert!((new.x + pin * new.w - old.x - pin * old.w).abs() < 0.01);
            assert_eq!(new.y, old.y);
        }
        let mut long = l.clone();
        set_words(&mut long, &"word ".repeat(30));
        refit(&mut long, &l, w);
        assert_eq!(long.w, (w * ROOM).floor());
        assert!(long.h > l.h * 2.);
        assert_eq!(sizing(&long, w), Sizing::Auto);
    }

    #[test]
    fn rotated_boxes_grow_from_the_same_corner() {
        let (deck, mut old) = deck("Hello", json!({"align": "left"}));
        old.angle = 30.;
        let mut new = old.clone();
        set_words(&mut new, "Hello\nthere, you");
        refit(&mut new, &old, deck.w as f32);
        let corner = |l: &Layer| turn(l, [l.x, l.y], false);
        let (a, b) = (corner(&old), corner(&new));
        assert!((a[0] - b[0]).abs() < 0.01 && (a[1] - b[1]).abs() < 0.01);
    }

    #[test]
    fn corners_scale_letters_and_sides_wrap_them() {
        let shadow = json!({"blur": 10., "offsetX": 0., "offsetY": 4., "color": "#000000"});
        let (deck, old) = deck("Hello there", json!({"shadow": shadow}));
        let w = deck.w as f32;
        let mut l = old.clone();
        resize(&mut l, &old, Sizing::Auto, (1, 1), old.w * 1.5, false, w);
        assert_eq!(l.data["fontSize"], json!(144.));
        assert_eq!(l.data["shadow"]["blur"], json!(15.));
        assert!((l.x - old.x).abs() < 0.01 && (l.y - old.y).abs() < 0.01);
        assert_eq!(sizing(&l, w), Sizing::Auto);

        let mut l = old.clone();
        resize(&mut l, &old, Sizing::Auto, (-1, 0), 300., false, w);
        assert_eq!((l.w, sizing(&l, w)), (300., Sizing::Fixed));
        assert!(l.h > old.h && (l.x + l.w - old.x - old.w).abs() < 0.01);
        assert_eq!(l.data, old.data);

        // Letters too big for the slide stay on the lines they were on.
        let mut big = old.clone();
        resize(&mut big, &old, Sizing::Auto, (1, 1), old.w * 3., false, w);
        assert_eq!(big.w, old.w * 3.);
        assert!((big.h - old.h * 3.).abs() < 1.);

        // Back at the width of its text, the box follows the text again.
        let (narrow, mut l) = (l.clone(), l);
        resize(&mut l, &narrow, Sizing::Fixed, (-1, 0), old.w, false, w);
        assert_eq!(sizing(&l, w), Sizing::Auto);
    }

    #[test]
    fn typing_undoes_a_word_at_a_time() {
        let mut e = Editor::new(String::new());
        for c in "one two".chars() {
            e.insert(None, &c.to_string());
        }
        assert!(e.step(true));
        assert_eq!(e.text, "one");
        assert!(e.step(true) && e.text.is_empty() && !e.step(true));
        assert!(e.step(false) && e.step(false));
        assert_eq!((e.text.as_str(), e.range()), ("one two", 7..7));
        e.erase(Motion::WordLeft);
        assert_eq!(e.text, "one ");
        e.select(0, 4);
        e.insert(None, "x\r\ny\u{7}");
        assert_eq!(e.text, "x\ny");
    }

    #[test]
    fn composed_text_is_replaced_and_is_one_step() {
        let mut e = Editor::new("a".into());
        e.select(1, 1);
        e.compose(None, "´", None);
        assert_eq!((e.text.as_str(), e.marked.clone()), ("a´", Some(1..3)));
        e.insert(None, "é");
        assert_eq!((e.text.as_str(), e.marked.clone()), ("aé", None));
        e.step(true);
        assert_eq!(e.text, "a");
        e.compose(None, "n", None);
        e.compose(None, "", None);
        assert_eq!((e.text.as_str(), e.marked.clone()), ("a", None));
    }

    #[test]
    fn the_caret_moves_by_letters_words_and_lines() {
        let text = "Hé👩‍👩‍👧 big\nline";
        let (deck, l) = deck(text, json!({"align": "left"}));
        let mut e = editor(text, &l, &deck);
        e.go(Motion::Up, false);
        assert_eq!(e.caret().0, 0);
        e.go(Motion::Down, false);
        assert_eq!(e.head, text.len());
        e.go(Motion::LineStart, false);
        assert_eq!(&text[e.head..], "line");
        e.go(Motion::Left, false);
        e.go(Motion::WordLeft, true);
        assert_eq!(&text[e.range()], "big");
        e.go(Motion::Left, false);
        e.go(Motion::Left, false);
        e.go(Motion::Left, true);
        assert_eq!(&text[e.range()], "👩‍👩‍👧");
        e.go(Motion::Start, false);
        e.go(Motion::Up, false);
        assert_eq!(e.head, 0);
        assert_eq!(&text[e.word(text.len())], "line");
        assert_eq!(&text[e.paragraph(text.len())], "line");
    }

    #[test]
    fn wrapped_lines_keep_the_caret_on_the_line_it_is_on() {
        let text = "some words that wrap";
        let (deck, l) = deck(text, json!({"width": 500., "align": "left"}));
        let mut e = editor(text, &l, &deck);
        assert!(e.layout.lines.len() > 1);
        e.go(Motion::Start, false);
        e.go(Motion::LineEnd, false);
        assert_eq!(e.caret().0, 0);
        assert!(text[e.head..].starts_with(' '));
        assert_eq!(e.index([9999., 1.]), e.head);
        assert_eq!(e.boxes(0..text.len()).len(), e.layout.lines.len());
    }

    #[test]
    fn empty_boxes_show_where_text_will_start() {
        let (deck, l) = deck("", json!({}));
        let found = layout(&l, deck.w as f32).unwrap();
        assert_eq!(found.lines.len(), 1);
        assert_eq!(found.lines[0].carets.len(), 1);
        assert!(l.w > 300. && sizing(&l, deck.w as f32) == Sizing::Auto);
    }
}
