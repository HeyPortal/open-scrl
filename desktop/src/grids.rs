//! Photo grids and photo-frame workflows (fill, swap, shuffle), ported from
//! `macos/OpenSCRL/Model/Grids.swift`, `Model/PhotoFrames.swift` and `EditorController+Photos.swift`.
use crate::{
    Studio, edit,
    scene::{Deck, Kind, Layer, Media, VideoTrim},
};
use serde_json::{Value, json};
use std::{
    collections::HashSet,
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

pub const MIN_CELL: f64 = 16.0;
pub const MAX_INSET: f64 = 120.0;

#[derive(Clone, Copy)]
pub struct GridTemplate {
    pub id: &'static str,
    pub name: &'static str,
    #[cfg_attr(not(test), allow(dead_code))]
    pub count: usize,
    cells_fn: fn(f64, f64, f64) -> Vec<[f64; 4]>,
}

fn uniform(cols: usize, rows: usize, w: f64, h: f64, g: f64) -> Vec<[f64; 4]> {
    let cw = (w - (cols - 1) as f64 * g) / cols as f64;
    let ch = (h - (rows - 1) as f64 * g) / rows as f64;
    let mut out = Vec::with_capacity(cols * rows);
    for r in 0..rows {
        for c in 0..cols {
            out.push([c as f64 * (cw + g), r as f64 * (ch + g), cw, ch]);
        }
    }
    out
}

pub const ALL_TEMPLATES: &[GridTemplate] = &[
    GridTemplate {
        id: "single",
        name: "Single",
        count: 1,
        cells_fn: |w, h, _| vec![[0., 0., w, h]],
    },
    GridTemplate {
        id: "two-h",
        name: "2 stacked",
        count: 2,
        cells_fn: |w, h, g| {
            let ch = (h - g) / 2.;
            vec![[0., 0., w, ch], [0., ch + g, w, ch]]
        },
    },
    GridTemplate {
        id: "two-v",
        name: "2 side",
        count: 2,
        cells_fn: |w, h, g| {
            let cw = (w - g) / 2.;
            vec![[0., 0., cw, h], [cw + g, 0., cw, h]]
        },
    },
    GridTemplate {
        id: "three-h",
        name: "3 row",
        count: 3,
        cells_fn: |w, h, g| {
            let cw = (w - 2. * g) / 3.;
            vec![
                [0., 0., cw, h],
                [cw + g, 0., cw, h],
                [2. * (cw + g), 0., cw, h],
            ]
        },
    },
    GridTemplate {
        id: "three-v",
        name: "3 stack",
        count: 3,
        cells_fn: |w, h, g| {
            let ch = (h - 2. * g) / 3.;
            vec![
                [0., 0., w, ch],
                [0., ch + g, w, ch],
                [0., 2. * (ch + g), w, ch],
            ]
        },
    },
    GridTemplate {
        id: "one-plus-two",
        name: "1 + 2",
        count: 3,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.62;
            let bot_h = h - g - top_h;
            let half_w = (w - g) / 2.;
            vec![
                [0., 0., w, top_h],
                [0., top_h + g, half_w, bot_h],
                [half_w + g, top_h + g, half_w, bot_h],
            ]
        },
    },
    GridTemplate {
        id: "two-plus-one",
        name: "2 + 1",
        count: 3,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.38;
            let bot_h = h - g - top_h;
            let half_w = (w - g) / 2.;
            vec![
                [0., 0., half_w, top_h],
                [half_w + g, 0., half_w, top_h],
                [0., top_h + g, w, bot_h],
            ]
        },
    },
    GridTemplate {
        id: "l-shape",
        name: "L shape",
        count: 3,
        cells_fn: |w, h, g| {
            let big_w = (w - g) * 0.62;
            let side_w = w - g - big_w;
            let half_h = (h - g) / 2.;
            vec![
                [0., 0., big_w, h],
                [big_w + g, 0., side_w, half_h],
                [big_w + g, half_h + g, side_w, half_h],
            ]
        },
    },
    GridTemplate {
        id: "four-grid",
        name: "2 × 2",
        count: 4,
        cells_fn: |w, h, g| {
            let cw = (w - g) / 2.;
            let ch = (h - g) / 2.;
            vec![
                [0., 0., cw, ch],
                [cw + g, 0., cw, ch],
                [0., ch + g, cw, ch],
                [cw + g, ch + g, cw, ch],
            ]
        },
    },
    GridTemplate {
        id: "one-plus-three",
        name: "1 + 3",
        count: 4,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.62;
            let bot_h = h - g - top_h;
            let cw = (w - 2. * g) / 3.;
            vec![
                [0., 0., w, top_h],
                [0., top_h + g, cw, bot_h],
                [cw + g, top_h + g, cw, bot_h],
                [2. * (cw + g), top_h + g, cw, bot_h],
            ]
        },
    },
    GridTemplate {
        id: "four-row",
        name: "4 row",
        count: 4,
        cells_fn: |w, h, g| uniform(4, 1, w, h, g),
    },
    GridTemplate {
        id: "four-stack",
        name: "4 stack",
        count: 4,
        cells_fn: |w, h, g| uniform(1, 4, w, h, g),
    },
    GridTemplate {
        id: "three-plus-one",
        name: "3 + 1",
        count: 4,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.38;
            let bot_h = h - g - top_h;
            let cw = (w - 2. * g) / 3.;
            vec![
                [0., 0., cw, top_h],
                [cw + g, 0., cw, top_h],
                [2. * (cw + g), 0., cw, top_h],
                [0., top_h + g, w, bot_h],
            ]
        },
    },
    GridTemplate {
        id: "two-plus-two",
        name: "2 + 2",
        count: 4,
        cells_fn: |w, h, g| {
            let half_h = (h - g) / 2.;
            let half_w = (w - g) / 2.;
            vec![
                [0., 0., half_w, half_h],
                [half_w + g, 0., half_w, half_h],
                [0., half_h + g, half_w, half_h],
                [half_w + g, half_h + g, half_w, half_h],
            ]
        },
    },
    GridTemplate {
        id: "two-plus-three",
        name: "2 + 3",
        count: 5,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.45;
            let bot_h = h - g - top_h;
            let top_w = (w - g) / 2.;
            let bot_w = (w - 2. * g) / 3.;
            vec![
                [0., 0., top_w, top_h],
                [top_w + g, 0., top_w, top_h],
                [0., top_h + g, bot_w, bot_h],
                [bot_w + g, top_h + g, bot_w, bot_h],
                [2. * (bot_w + g), top_h + g, bot_w, bot_h],
            ]
        },
    },
    GridTemplate {
        id: "three-plus-two",
        name: "3 + 2",
        count: 5,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.45;
            let bot_h = h - g - top_h;
            let top_w = (w - 2. * g) / 3.;
            let bot_w = (w - g) / 2.;
            vec![
                [0., 0., top_w, top_h],
                [top_w + g, 0., top_w, top_h],
                [2. * (top_w + g), 0., top_w, top_h],
                [0., top_h + g, bot_w, bot_h],
                [bot_w + g, top_h + g, bot_w, bot_h],
            ]
        },
    },
    GridTemplate {
        id: "side-feature-four",
        name: "1 + 4 side",
        count: 5,
        cells_fn: |w, h, g| {
            let big_w = (w - g) * 0.58;
            let side_w = w - g - big_w;
            let side_h = (h - 3. * g) / 4.;
            let mut out = vec![[0., 0., big_w, h]];
            for i in 0..4 {
                out.push([big_w + g, i as f64 * (side_h + g), side_w, side_h]);
            }
            out
        },
    },
    GridTemplate {
        id: "five-feature",
        name: "1 + 4",
        count: 5,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.6;
            let bot_h = h - g - top_h;
            let cw = (w - 3. * g) / 4.;
            let mut out = vec![[0., 0., w, top_h]];
            for i in 0..4 {
                out.push([i as f64 * (cw + g), top_h + g, cw, bot_h]);
            }
            out
        },
    },
    GridTemplate {
        id: "six-tall",
        name: "2 × 3",
        count: 6,
        cells_fn: |w, h, g| uniform(2, 3, w, h, g),
    },
    GridTemplate {
        id: "six-grid",
        name: "3 × 2",
        count: 6,
        cells_fn: |w, h, g| uniform(3, 2, w, h, g),
    },
    GridTemplate {
        id: "six-feature",
        name: "1 + 5",
        count: 6,
        cells_fn: |w, h, g| {
            let top_h = (h - g) * 0.55;
            let bot_h = h - g - top_h;
            let cw = (w - 4. * g) / 5.;
            let mut out = vec![[0., 0., w, top_h]];
            for i in 0..5 {
                out.push([i as f64 * (cw + g), top_h + g, cw, bot_h]);
            }
            out
        },
    },
    GridTemplate {
        id: "eight-grid",
        name: "4 × 2",
        count: 8,
        cells_fn: |w, h, g| uniform(4, 2, w, h, g),
    },
    GridTemplate {
        id: "nine-grid",
        name: "3 × 3",
        count: 9,
        cells_fn: |w, h, g| uniform(3, 3, w, h, g),
    },
    GridTemplate {
        id: "twelve-grid",
        name: "4 × 3",
        count: 12,
        cells_fn: |w, h, g| uniform(4, 3, w, h, g),
    },
    GridTemplate {
        id: "sixteen-grid",
        name: "4 × 4",
        count: 16,
        cells_fn: |w, h, g| uniform(4, 4, w, h, g),
    },
];

pub fn template_by_id(id: &str) -> Option<&'static GridTemplate> {
    ALL_TEMPLATES.iter().find(|t| t.id == id)
}

pub fn max_margin(width: f64, height: f64) -> f64 {
    MAX_INSET.min((width.min(height) / 4.).floor())
}

impl GridTemplate {
    fn smallest_side(cells: &[[f64; 4]]) -> f64 {
        cells
            .iter()
            .map(|c| c[2].min(c[3]))
            .fold(f64::INFINITY, f64::min)
    }

    fn effective_gap(&self, width: f64, height: f64, gap: f64) -> f64 {
        let want = gap.clamp(0., MAX_INSET);
        if Self::smallest_side(&(self.cells_fn)(width, height, want)) >= MIN_CELL {
            return want;
        }
        let (mut lo, mut hi) = (0., want);
        for _ in 0..24 {
            let mid = (lo + hi) / 2.;
            if Self::smallest_side(&(self.cells_fn)(width, height, mid)) >= MIN_CELL {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        lo
    }

    pub fn layout(&self, width: f64, height: f64, gap: f64, margin: f64) -> Vec<[f64; 4]> {
        let m = margin.clamp(0., max_margin(width, height));
        let (w, h) = (width - 2. * m, height - 2. * m);
        let g = self.effective_gap(w, h, gap);
        (self.cells_fn)(w, h, g)
            .into_iter()
            .map(|[x, y, cw, ch]| [x + m, y + m, cw, ch])
            .collect()
    }

    pub fn max_gap(&self, width: f64, height: f64, margin: f64) -> f64 {
        let m = margin.clamp(0., max_margin(width, height));
        self.effective_gap(width - 2. * m, height - 2. * m, MAX_INSET)
            .floor()
    }

    pub fn linked_max(&self, width: f64, height: f64) -> f64 {
        let (mut lo, mut hi) = (0., MAX_INSET.min(max_margin(width, height)));
        while lo < hi {
            let mid = ((lo + hi) / 2.).ceil();
            if self.max_gap(width, height, mid) >= mid {
                lo = mid;
            } else {
                hi = mid - 1.;
            }
        }
        lo
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct SlideGrid {
    pub template_id: String,
    pub gap: f64,
    pub margin: f64,
    pub slot_ids: Vec<String>,
    pub detached_slot_ids: Vec<String>,
}

impl SlideGrid {
    fn from_value(v: &Value) -> Option<Self> {
        let obj = v.as_object()?;
        let template_id = obj.get("templateId")?.as_str()?.to_owned();
        let gap = obj.get("gap")?.as_f64()?;
        let margin = obj.get("margin")?.as_f64()?;
        let slot_ids: Vec<String> = obj
            .get("slotIds")?
            .as_array()?
            .iter()
            .filter_map(|s| s.as_str().map(str::to_owned))
            .collect();
        let detached_slot_ids: Vec<String> = obj
            .get("detachedSlotIds")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|s| s.as_str().map(str::to_owned))
            .collect();
        Some(Self {
            template_id,
            gap,
            margin,
            slot_ids,
            detached_slot_ids,
        })
    }

    fn to_value(&self) -> Value {
        let mut obj = json!({
            "templateId": self.template_id,
            "gap": self.gap,
            "margin": self.margin,
            "slotIds": self.slot_ids,
        });
        if !self.detached_slot_ids.is_empty() {
            obj["detachedSlotIds"] = json!(self.detached_slot_ids);
        }
        obj
    }
}

pub struct LiveGrid {
    pub grid: SlideGrid,
    pub template: &'static GridTemplate,
    pub moved_slots: usize,
}

impl LiveGrid {
    pub fn has_linked_spacing(&self, width: f64, height: f64) -> bool {
        (self.grid.gap - self.grid.margin).abs() < 1e-6
            && self.grid.gap <= self.template.linked_max(width, height)
    }
}

fn layer_matches_cell(l: &Layer, cell: [f64; 4], slide_left: f64) -> bool {
    let lx = f64::from(l.x) - slide_left;
    (lx - cell[0]).abs() <= 0.5
        && (f64::from(l.y) - cell[1]).abs() <= 0.5
        && (f64::from(l.w) - cell[2]).abs() <= 0.5
        && (f64::from(l.h) - cell[3]).abs() <= 0.5
}

pub fn slide_grid(deck: &Deck, slide: usize) -> Option<SlideGrid> {
    let record = deck.slides.get(slide)?.saved_record.as_deref()?;
    SlideGrid::from_value(record.get("grid")?)
}

fn set_slide_grid_record(deck: &mut Deck, slide: usize, grid: Option<&SlideGrid>) {
    let Some(s) = deck.slides.get_mut(slide) else {
        return;
    };
    let mut obj = s
        .saved_record
        .as_deref()
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    match grid {
        Some(g) => {
            obj.insert("grid".into(), g.to_value());
        }
        None => {
            obj.remove("grid");
        }
    }
    s.saved_record = (!obj.is_empty()).then(|| Arc::new(Value::Object(obj)));
}

pub fn live_grid(deck: &Deck, slide: usize) -> Option<LiveGrid> {
    let grid = slide_grid(deck, slide)?;
    let template = template_by_id(&grid.template_id)?;
    let (w, h) = (f64::from(deck.w), f64::from(deck.h));
    let cells = template.layout(w, h, grid.gap, grid.margin);
    let slide_left = slide as f64 * w;
    let detached: HashSet<&str> = grid.detached_slot_ids.iter().map(String::as_str).collect();
    let (mut live, mut moved) = (0usize, 0usize);
    for (i, id) in grid.slot_ids.iter().enumerate() {
        if i >= cells.len() {
            break;
        }
        let Some(layer) = deck.layers.iter().find(|l| l.slide == slide && l.id == *id) else {
            continue;
        };
        live += 1;
        if detached.contains(id.as_str()) || !layer_matches_cell(layer, cells[i], slide_left) {
            moved += 1;
        }
    }
    (live > 0).then_some(LiveGrid {
        grid,
        template,
        moved_slots: moved,
    })
}

/// Replaces `slide`'s layers with locked empty photo slots from `template_id`, matching
/// `EditorController.applyGrid`.
pub fn apply_grid(
    deck: &mut Deck,
    slide: usize,
    template_id: &str,
    gap: f64,
    margin: f64,
    linked: bool,
) -> Option<&'static str> {
    if slide >= deck.slides.len() {
        return None;
    }
    let template = template_by_id(template_id)?;
    let (w, h) = (f64::from(deck.w), f64::from(deck.h));
    let (mut gap, mut margin) = (gap.max(0.), margin.max(0.));
    if linked {
        gap = gap.min(template.linked_max(w, h));
        margin = gap;
    }
    let cells = template.layout(w, h, gap, margin);
    let deck_w = deck.w as f32;
    deck.layers.retain(|l| l.slide != slide);

    let mut slot_ids = Vec::with_capacity(cells.len());
    for (i, cell) in cells.iter().enumerate() {
        let data = json!({
            "assetId": Value::Null,
            "cornerRadius": 0.0,
            "cropOffsetX": 0.0,
            "cropOffsetY": 0.0,
            "cropScale": 1.0,
            "mask": "rect",
            "stroke": "#ffffff",
            "strokeWidth": 0.0,
            "locked": true,
        });
        let mut layer = Layer::from_data(
            Kind::Image,
            format!("Photo {}", i + 1),
            slide,
            [
                cell[0] as f32,
                cell[1] as f32,
                cell[2] as f32,
                cell[3] as f32,
            ],
            deck_w,
            data,
        );
        layer.locked = true;
        layer.refresh_plain();
        slot_ids.push(edit::insert_on_slide(deck, layer));
    }
    deck.drop_lost_blends();
    let grid = SlideGrid {
        template_id: template.id.to_owned(),
        gap,
        margin,
        slot_ids,
        detached_slot_ids: vec![],
    };
    set_slide_grid_record(deck, slide, Some(&grid));
    Some(template.name)
}

/// Relayouts one slide's grid, leaving hand-moved slots untouched and recording them in
/// `detachedSlotIds`. Matches `Project.relayoutGrid` in `Model/Grids.swift`.
pub fn relayout_grid(deck: &mut Deck, slide: usize, gap: f64, margin: f64) -> bool {
    let Some(live) = live_grid(deck, slide) else {
        return false;
    };
    if (live.grid.gap - gap).abs() < 1e-6 && (live.grid.margin - margin).abs() < 1e-6 {
        return false;
    }
    let (w, h) = (f64::from(deck.w), f64::from(deck.h));
    let slide_left = slide as f64 * w;
    let old_cells = live.template.layout(w, h, live.grid.gap, live.grid.margin);
    let new_cells = live.template.layout(w, h, gap, margin);
    let mut detached: HashSet<String> = live.grid.detached_slot_ids.iter().cloned().collect();
    for (i, id) in live.grid.slot_ids.iter().enumerate() {
        if i >= old_cells.len() || i >= new_cells.len() || detached.contains(id) {
            continue;
        }
        let Some(li) = deck
            .layers
            .iter()
            .position(|l| l.slide == slide && l.id == *id)
        else {
            continue;
        };
        if !layer_matches_cell(&deck.layers[li], old_cells[i], slide_left) {
            detached.insert(id.clone());
            continue;
        }
        let l = &mut deck.layers[li];
        l.x = (slide_left + new_cells[i][0]) as f32;
        l.y = new_cells[i][1] as f32;
        l.w = new_cells[i][2] as f32;
        l.h = new_cells[i][3] as f32;
    }
    let mut grid = live.grid;
    grid.detached_slot_ids = grid
        .slot_ids
        .iter()
        .filter(|id| detached.contains(*id))
        .cloned()
        .collect();
    grid.gap = gap;
    grid.margin = margin;
    set_slide_grid_record(deck, slide, Some(&grid));
    true
}

/// Snaps moved or detached slots on `slide` back onto their computed grid cells.
pub fn reattach_grid_slots(deck: &mut Deck, slide: usize) -> bool {
    let Some(live) = live_grid(deck, slide) else {
        return false;
    };
    if live.moved_slots == 0 {
        return false;
    }
    let (w, h) = (f64::from(deck.w), f64::from(deck.h));
    let slide_left = slide as f64 * w;
    let cells = live.template.layout(w, h, live.grid.gap, live.grid.margin);
    for (i, id) in live.grid.slot_ids.iter().enumerate() {
        if i >= cells.len() {
            break;
        }
        if let Some(li) = deck
            .layers
            .iter()
            .position(|l| l.slide == slide && l.id == *id)
        {
            let l = &mut deck.layers[li];
            l.x = (slide_left + cells[i][0]) as f32;
            l.y = cells[i][1] as f32;
            l.w = cells[i][2] as f32;
            l.h = cells[i][3] as f32;
        }
    }
    let mut grid = live.grid;
    grid.detached_slot_ids.clear();
    set_slide_grid_record(deck, slide, Some(&grid));
    true
}

/// Links gap and margin on every slide with a live grid, capped at each template's `linked_max`.
pub fn link_grid_spacing(deck: &mut Deck) -> bool {
    let (w, h) = (f64::from(deck.w), f64::from(deck.h));
    let mut changed = false;
    for i in 0..deck.slides.len() {
        let Some(live) = live_grid(deck, i) else {
            continue;
        };
        let v = live.grid.gap.min(live.template.linked_max(w, h));
        if relayout_grid(deck, i, v, v) {
            changed = true;
        }
    }
    changed
}

/// Copies `source_slide`'s gap and margin to every other slide with a live grid.
pub fn apply_grid_spacing_to_all(deck: &mut Deck, source_slide: usize, linked: bool) -> usize {
    let Some(source) = live_grid(deck, source_slide) else {
        return 0;
    };
    let (w, h) = (f64::from(deck.w), f64::from(deck.h));
    let keep_linked = linked && source.has_linked_spacing(w, h);
    let mut grid_count = 0usize;
    let mut changed = false;
    for i in 0..deck.slides.len() {
        let Some(live) = live_grid(deck, i) else {
            continue;
        };
        grid_count += 1;
        if i == source_slide {
            continue;
        }
        let gap = if keep_linked {
            source.grid.gap.min(live.template.linked_max(w, h))
        } else {
            source.grid.gap
        };
        let margin = if keep_linked { gap } else { source.grid.margin };
        if relayout_grid(deck, i, gap, margin) {
            changed = true;
        }
    }
    if changed { grid_count } else { 0 }
}

// MARK: - PhotoFrames rules (swap, move, shuffle)

pub fn is_empty_slot(layer: &Layer) -> bool {
    layer.kind.media() && layer.path.as_os_str().is_empty() && layer.asset_id().is_none()
}

pub fn can_rearrange(layer: &Layer) -> bool {
    layer.visible && layer.kind.media() && layer.group_kind() != Some("blend")
}

/// Sets or clears a photo layer's media while preserving geometry, locking and frame effects.
/// A video's trim belongs to the contents, so it is set with them. Matches `PhotoFrames.setPhoto`.
pub fn set_photo(layer: &mut Layer, media: Option<&Media>, trim: Option<VideoTrim>) {
    if !layer.kind.media() {
        return;
    }
    let blend_group = layer.group_kind() == Some("blend");
    layer.crop = 1.;
    layer.offset = [0.; 2];
    if !layer.data.is_object() {
        layer.data = Arc::new(json!({}));
    }
    match media {
        Some(m) => {
            layer.path = m.path.clone();
            layer.kind = if m.video { Kind::Video } else { Kind::Image };
            if let Some(obj) = Arc::make_mut(&mut layer.data).as_object_mut() {
                obj.insert("assetId".into(), json!(m.id));
                obj.insert("cropScale".into(), json!(1.0));
                obj.insert("cropOffsetX".into(), json!(0.0));
                obj.insert("cropOffsetY".into(), json!(0.0));
                match trim.filter(|_| m.is_video_clip()) {
                    Some(t) => {
                        obj.insert("trim".into(), t.to_json());
                    }
                    None => {
                        obj.remove("trim");
                    }
                }
                if !blend_group {
                    obj.remove("seamBlend");
                }
            }
            if blend_group {
                clear_seam_analysis(&mut layer.seam, &mut layer.data);
            } else {
                layer.seam = None;
            }
        }
        None => {
            layer.path = PathBuf::new();
            layer.kind = Kind::Image;
            if let Some(obj) = Arc::make_mut(&mut layer.data).as_object_mut() {
                obj.insert("assetId".into(), Value::Null);
                obj.insert("cropScale".into(), json!(1.0));
                obj.insert("cropOffsetX".into(), json!(0.0));
                obj.insert("cropOffsetY".into(), json!(0.0));
                obj.remove("trim");
                obj.remove("seamBlend");
            }
            layer.seam = None;
        }
    }
    layer.refresh_plain();
}

fn clear_seam_analysis(seam: &mut Option<Arc<Value>>, data: &mut Arc<Value>) {
    if let Some(s) = seam
        && let Some(obj) = Arc::make_mut(s).as_object_mut()
    {
        obj.remove("analysis");
    }
    if let Some(obj) = Arc::make_mut(data)
        .get_mut("seamBlend")
        .and_then(Value::as_object_mut)
    {
        obj.remove("analysis");
    }
}

/// Clears joins into changed ordinary frames and invalidates blend-group matches.
/// Matches `PhotoFrames.updateBlends`.
pub fn update_blends(deck: &mut Deck, changed_ids: &HashSet<String>) {
    for l in &mut deck.layers {
        let touches =
            changed_ids.contains(&l.id) || l.target().is_some_and(|t| changed_ids.contains(t));
        if !touches || l.seam.is_none() {
            continue;
        }
        if l.group_kind() == Some("blend") {
            clear_seam_analysis(&mut l.seam, &mut l.data);
        } else {
            l.seam = None;
            if let Some(obj) = Arc::make_mut(&mut l.data).as_object_mut() {
                obj.remove("seamBlend");
            }
        }
    }
}

pub fn can_swap_photos(deck: &Deck, source_id: &str, target_id: &str) -> bool {
    if source_id == target_id {
        return false;
    }
    let (Some(a), Some(b)) = (
        deck.layers.iter().find(|l| l.id == source_id),
        deck.layers.iter().find(|l| l.id == target_id),
    ) else {
        return false;
    };
    can_rearrange(a) && can_rearrange(b) && a.asset_id() != b.asset_id()
}

/// Swaps the photos in two frames, or moves a photo into an empty frame.
pub fn swap_photos(deck: &mut Deck, source_id: &str, target_id: &str) -> bool {
    if !can_swap_photos(deck, source_id, target_id) {
        return false;
    }
    let (Some(si), Some(ti)) = (
        deck.layers.iter().position(|l| l.id == source_id),
        deck.layers.iter().position(|l| l.id == target_id),
    ) else {
        return false;
    };
    let find_media = |l: &Layer| -> Option<Media> {
        let aid = l.asset_id()?;
        deck.media
            .iter()
            .find(|m| m.id == aid)
            .cloned()
            .or_else(|| {
                (!l.path.as_os_str().is_empty()).then(|| Media {
                    id: aid.to_owned(),
                    name: l.name.clone(),
                    path: l.path.clone(),
                    video: l.kind == Kind::Video,
                    size: [l.w, l.h],
                    duration: 0.,
                    ..Media::default()
                })
            })
    };
    let source_media = find_media(&deck.layers[si]);
    let target_media = find_media(&deck.layers[ti]);
    let source_trim = deck.layers[si].trim();
    let target_trim = deck.layers[ti].trim();
    set_photo(&mut deck.layers[si], target_media.as_ref(), target_trim);
    set_photo(&mut deck.layers[ti], source_media.as_ref(), source_trim);
    let changed: HashSet<String> = [source_id.to_owned(), target_id.to_owned()]
        .into_iter()
        .collect();
    update_blends(deck, &changed);
    true
}

/// Shuffles `ids` so the result is guaranteed to differ from the input when 2+ distinct IDs exist.
/// Matches `PhotoFrames.shuffledIDs`.
pub fn shuffled_ids(
    ids: &[String],
    mut next_rand: impl FnMut(usize) -> usize,
) -> Option<Vec<String>> {
    let distinct: HashSet<&str> = ids.iter().map(String::as_str).collect();
    if distinct.len() <= 1 {
        return None;
    }
    for _ in 0..8 {
        let mut result = ids.to_vec();
        for i in (1..result.len()).rev() {
            let j = next_rand(i + 1) % (i + 1);
            result.swap(i, j);
        }
        if result != ids {
            return Some(result);
        }
    }
    let mut result = ids.to_vec();
    let diff = result.iter().position(|id| id != &result[0])?;
    result.swap(0, diff);
    Some(result)
}

fn rand_index(bound: usize) -> usize {
    static STATE: AtomicU64 = AtomicU64::new(0x9e37_79b9_7f4a_7c15);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos() as u64);
    let mut x = STATE.fetch_add(1, Ordering::Relaxed) ^ now;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    (x.wrapping_mul(0x2545_f491_4f6c_dd1d) as usize) % bound.max(1)
}

/// Shuffles filled rearrangeable photo frames on `slide`, keeping frame geometry and styling.
pub fn shuffle_photos(deck: &mut Deck, slide: usize) -> bool {
    let frame_indices: Vec<usize> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(_, l)| l.slide == slide && can_rearrange(l) && l.asset_id().is_some())
        .map(|(i, _)| i)
        .collect();
    let original_ids: Vec<String> = frame_indices
        .iter()
        .filter_map(|&i| deck.layers[i].asset_id().map(str::to_owned))
        .collect();
    let Some(shuffled) = shuffled_ids(&original_ids, rand_index) else {
        return false;
    };
    let media_map: std::collections::HashMap<String, Media> = frame_indices
        .iter()
        .filter_map(|&i| {
            let l = &deck.layers[i];
            let aid = l.asset_id()?;
            let m = deck
                .media
                .iter()
                .find(|m| m.id == aid)
                .cloned()
                .unwrap_or_else(|| Media {
                    id: aid.to_owned(),
                    name: l.name.clone(),
                    path: l.path.clone(),
                    video: l.kind == Kind::Video,
                    size: [l.w, l.h],
                    duration: 0.,
                    ..Media::default()
                });
            Some((aid.to_owned(), m))
        })
        .collect();
    let mut unplaced: Vec<(String, Option<VideoTrim>)> = frame_indices
        .iter()
        .filter_map(|&i| {
            let l = &deck.layers[i];
            Some((l.asset_id()?.to_owned(), l.trim()))
        })
        .collect();
    let trims: Vec<Option<VideoTrim>> = shuffled
        .iter()
        .map(|aid| {
            let at = unplaced.iter().position(|(id, _)| id == aid)?;
            unplaced.remove(at).1
        })
        .collect();
    let mut changed = HashSet::new();
    for ((&li, aid), trim) in frame_indices.iter().zip(shuffled.iter()).zip(trims) {
        set_photo(&mut deck.layers[li], media_map.get(aid), trim);
        changed.insert(deck.layers[li].id.clone());
    }
    update_blends(deck, &changed);
    true
}

impl Studio {
    pub(crate) fn apply_grid_cmd(&mut self, c: &Value) {
        let Some(template_id) = c["template"].as_str() else {
            return;
        };
        let gap = c["gap"].as_f64().unwrap_or(0.);
        let margin = c["margin"].as_f64().unwrap_or(0.);
        let linked = c["linked"].as_bool().unwrap_or(false);
        let before = self.deck.clone();
        if let Some(name) = apply_grid(
            &mut self.deck,
            self.active,
            template_id,
            gap,
            margin,
            linked,
        ) {
            self.remember(before);
            self.select_one(None);
            self.say(format!(
                "Applied the {name} grid. Click a slot, then a photo in Media to fill it."
            ));
        }
    }

    pub(crate) fn set_grid_cmd(&mut self, c: &Value) {
        let Some(live) = live_grid(&self.deck, self.active) else {
            return;
        };
        let gap = c["gap"].as_f64().unwrap_or(live.grid.gap);
        let margin = c["margin"].as_f64().unwrap_or(live.grid.margin);
        if !gap.is_finite() || !margin.is_finite() {
            return;
        }
        let before = self.deck.clone();
        if relayout_grid(&mut self.deck, self.active, gap, margin) {
            let key = format!("grid:{}", self.deck.slides[self.active].id);
            let merge = self
                .last_set
                .as_ref()
                .is_some_and(|(k, t)| *k == key && t.elapsed() < Duration::from_millis(750));
            if merge {
                self.revision += 1;
                self.save.mark_merged_edit();
            } else {
                self.remember(before);
            }
            self.last_set = Some((key, Instant::now()));
        }
    }

    pub(crate) fn link_grid_cmd(&mut self) {
        let before = self.deck.clone();
        if link_grid_spacing(&mut self.deck) {
            self.remember(before);
        }
    }

    pub(crate) fn reattach_grid_cmd(&mut self) {
        let before = self.deck.clone();
        if reattach_grid_slots(&mut self.deck, self.active) {
            self.remember(before);
        }
    }

    pub(crate) fn grid_spacing_all_cmd(&mut self, c: &Value) {
        let linked = c["linked"].as_bool().unwrap_or(false);
        let before = self.deck.clone();
        let count = apply_grid_spacing_to_all(&mut self.deck, self.active, linked);
        if count > 0 {
            self.remember(before);
            self.say(format!("Grid spacing applied to all {count} grid slides."));
        }
    }

    pub(crate) fn swap_photos_cmd(&mut self, c: &Value) {
        let (Some(source), Some(target)) = (c["source"].as_str(), c["target"].as_str()) else {
            return;
        };
        let before = self.deck.clone();
        if swap_photos(&mut self.deck, source, target) {
            self.remember(before);
        }
    }

    pub(crate) fn shuffle_photos_cmd(&mut self) {
        let before = self.deck.clone();
        if shuffle_photos(&mut self.deck, self.active) {
            self.remember(before);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn media(id: &str) -> Media {
        Media {
            id: id.into(),
            name: format!("{id}.jpg"),
            path: PathBuf::from(format!("/tmp/{id}.jpg")),
            video: false,
            size: [1000., 800.],
            duration: 0.,
            ..Media::default()
        }
    }

    #[test]
    fn all_templates_produce_exact_counts_and_respect_min_cell_and_margin() {
        for t in ALL_TEMPLATES {
            let cells = t.layout(1080., 1350., 16., 24.);
            assert_eq!(cells.len(), t.count, "template {}", t.id);
            for [x, y, w, h] in cells {
                assert!(
                    w >= MIN_CELL && h >= MIN_CELL,
                    "template {} too small",
                    t.id
                );
                assert!(x >= 23.9 && y >= 23.9, "template {} outside margin", t.id);
                assert!(x + w <= 1080. - 23.9 && y + h <= 1350. - 23.9);
            }
            let linked = t.linked_max(1080., 1350.);
            assert!(t.max_gap(1080., 1350., linked) >= linked);
        }
    }

    #[test]
    fn apply_relayout_detach_reattach_and_apply_all_grids() {
        let mut deck = Deck::new();
        assert_eq!(
            apply_grid(&mut deck, 0, "four-grid", 12., 20., false),
            Some("2 × 2")
        );
        assert_eq!(deck.layers.len(), 4);
        assert!(
            deck.layers
                .iter()
                .all(|l| l.locked && is_empty_slot(l) && !l.plain)
        );

        let live = live_grid(&deck, 0).unwrap();
        assert_eq!(live.moved_slots, 0);

        // Move slot 0 by hand, then change gap/margin: slot 0 stays detached, others move.
        deck.layers[0].x += 50.;
        let moved_x = deck.layers[0].x;
        assert!(relayout_grid(&mut deck, 0, 24., 40.));
        assert!((deck.layers[0].x - moved_x).abs() < 0.01);
        assert!((deck.layers[1].y - 40.).abs() < 0.01);
        let live2 = live_grid(&deck, 0).unwrap();
        assert_eq!(live2.moved_slots, 1);
        assert_eq!(
            live2.grid.detached_slot_ids,
            vec![deck.layers[0].id.clone()]
        );

        // Re-attach snaps slot 0 back onto cell 0.
        assert!(reattach_grid_slots(&mut deck, 0));
        assert!((deck.layers[0].x - 40.).abs() < 0.01);
        assert_eq!(live_grid(&deck, 0).unwrap().moved_slots, 0);

        // Apply another grid to slide 1 and copy spacing from slide 0 to all grid slides.
        assert!(apply_grid(&mut deck, 1, "two-v", 0., 0., false).is_some());
        assert_eq!(apply_grid_spacing_to_all(&mut deck, 0, false), 2);
        let s1_grid = slide_grid(&deck, 1).unwrap();
        assert_eq!((s1_grid.gap, s1_grid.margin), (24., 40.));
    }

    #[test]
    fn fill_swap_move_and_shuffle_follow_photo_frame_rules() {
        let mut deck = Deck::new();
        let (m1, m2, m3) = (media("m1"), media("m2"), media("m3"));
        deck.media = Arc::new(vec![m1.clone(), m2.clone(), m3.clone()]);

        apply_grid(&mut deck, 0, "three-h", 10., 10., false).unwrap();
        let (id0, id1, id2) = (
            deck.layers[0].id.clone(),
            deck.layers[1].id.clone(),
            deck.layers[2].id.clone(),
        );
        // Fill first two slots; leave slot 2 empty.
        set_photo(&mut deck.layers[0], Some(&m1), None);
        set_photo(&mut deck.layers[1], Some(&m2), None);
        deck.layers[0].crop = 2.0;
        deck.layers[0].offset = [0.2, -0.1];
        let geom0 = (
            deck.layers[0].x,
            deck.layers[0].y,
            deck.layers[0].w,
            deck.layers[0].h,
        );

        // Swap filled slots: photos swap, frame geometry & lock stay, crop resets.
        assert!(swap_photos(&mut deck, &id0, &id1));
        assert_eq!(deck.layers[0].asset_id(), Some("m2"));
        assert_eq!(deck.layers[1].asset_id(), Some("m1"));
        assert_eq!(
            (
                deck.layers[0].x,
                deck.layers[0].y,
                deck.layers[0].w,
                deck.layers[0].h
            ),
            geom0
        );
        assert!(deck.layers[0].locked);
        assert_eq!((deck.layers[0].crop, deck.layers[0].offset), (1., [0., 0.]));

        // Move photo from slot 0 into empty slot 2 -> slot 0 becomes empty.
        assert!(swap_photos(&mut deck, &id0, &id2));
        assert!(is_empty_slot(&deck.layers[0]));
        assert_eq!(deck.layers[2].asset_id(), Some("m2"));

        // Refill slot 0 and shuffle all 3 -> guaranteed different permutation.
        set_photo(&mut deck.layers[0], Some(&m3), None);
        let before: Vec<Option<String>> = deck
            .layers
            .iter()
            .map(|l| l.asset_id().map(str::to_owned))
            .collect();
        assert!(shuffle_photos(&mut deck, 0));
        let after: Vec<Option<String>> = deck
            .layers
            .iter()
            .map(|l| l.asset_id().map(str::to_owned))
            .collect();
        assert_ne!(before, after);
        let mut s_before = before;
        let mut s_after = after;
        s_before.sort();
        s_after.sort();
        assert_eq!(s_before, s_after);
    }
}
