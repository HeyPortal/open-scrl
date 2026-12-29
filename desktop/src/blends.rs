//! Blending photos into each other: which can join, how joins are made, shaped and matched.
//! Follows `EditorController+SeamBlend.swift` and `SeamBlend.swift` in the Mac app.

use crate::{
    Studio, backend, edit,
    scene::{Deck, Layer, Request, uid},
};
use gpui::{AppContext as _, Context, Window};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::Duration;

/// Blends older than this are drawn the original way until they're edited or moved.
const REFINED: i64 = 2;
/// What new and edited blends are drawn as. The first refined ones have another Brush and Glow,
/// and keep them until a setting changes.
const CURRENT: i64 = 3;
/// The style of photos that show through each other instead of meeting at a seam.
const EXPOSURE: &str = "doubleExposure";
/// Positions this close are the same place, after the rounding of moving and scaling.
const CLOSE: f64 = 0.02;
const NO_MATCH: &str =
    "There isn't enough overlap to match. Adjust the photos or use the alignment controls.";

/// The photo and placement a match was made for, as saved in `SeamSource`.
#[derive(Clone, PartialEq, Debug)]
struct Source {
    asset: String,
    /// x, y, width, height, rotation, corner radius, crop scale and crop offsets.
    place: [f64; 9],
    mask: String,
}

const PLACE: [&str; 9] = [
    "x",
    "y",
    "width",
    "height",
    "rotation",
    "cornerRadius",
    "cropScale",
    "cropOffsetX",
    "cropOffsetY",
];

impl Source {
    fn of(l: &Layer, width: f32) -> Self {
        let [x, y, w, h, angle, _, crop, cx, cy] = l.exact_geometry(width);
        let corner = l.data["cornerRadius"].as_f64().unwrap_or(0.);
        Self {
            asset: l.asset_id().unwrap_or_default().to_owned(),
            place: [x, y, w, h, angle, corner, crop, cx, cy],
            mask: l.data["mask"].as_str().unwrap_or("rect").to_owned(),
        }
    }
    fn read(v: &Value) -> Option<Self> {
        let mut place = [0.; 9];
        for (to, key) in place.iter_mut().zip(PLACE) {
            *to = v[key].as_f64()?;
        }
        Some(Self {
            asset: v["assetID"].as_str()?.to_owned(),
            place,
            mask: v["mask"].as_str()?.to_owned(),
        })
    }
    fn json(&self) -> Value {
        let mut out = json!({"assetID": self.asset, "mask": self.mask});
        for (key, v) in PLACE.into_iter().zip(self.place) {
            out[key] = json!(v);
        }
        out
    }
    /// The same photo in the same place, apart from rounding.
    fn near(&self, other: &Self) -> bool {
        self.asset == other.asset
            && self.mask == other.mask
            && (0..9).all(|i| {
                let close = if i < 6 { CLOSE } else { 1e-4 };
                (self.place[i] - other.place[i]).abs() < close
            })
    }
    /// Where this ends up after a move and scale.
    fn moved(&self, [sx, sy]: [f64; 2], [dx, dy]: [f64; 2]) -> Self {
        let mut to = self.clone();
        let [x, y, w, h, _, corner, ..] = &mut to.place;
        (*x, *y, *w, *h) = (*x * sx + dx, *y * sy + dy, *w * sx, *h * sy);
        *corner *= (sx * sy).abs().sqrt();
        to
    }
}

fn find<'a>(layers: &'a [Layer], id: &str) -> Option<&'a Layer> {
    layers.iter().find(|l| l.id == id)
}

fn photo(l: &Layer) -> bool {
    l.kind.media() && l.asset_id().is_some()
}

fn number(v: &Value, key: &str, missing: f64) -> f64 {
    v[key].as_f64().unwrap_or(missing)
}

/// Whether `seam`'s match still fits its photos.
fn is_matched(seam: &Value, from: &Source, to: &Source) -> bool {
    let a = &seam["analysis"];
    a["edge"].as_str() == Some(seam["edge"].as_str().unwrap_or("left"))
        && Source::read(&a["foreground"]).is_some_and(|s| s.near(from))
        && Source::read(&a["background"]).is_some_and(|s| s.near(to))
}

/// Moves and scales a match along with its photos, when both went the same way.
fn rebased(analysis: &Value, old: [&Source; 2], new: [&Source; 2]) -> Option<Value> {
    let ([ax, ay, aw, ah, ..], [bx, by, bw, bh, ..]) = (old[0].place, new[0].place);
    let scale = [bw / aw, bh / ah];
    let shift = [bx - ax * scale[0], by - ay * scale[1]];
    let turned = old.iter().any(|s| s.place[4] != 0.);
    if turned && (scale[0] - scale[1]).abs() > 1e-4 {
        return None;
    }
    let together = (0..2).all(|i| old[i].moved(scale, shift).near(new[i]));
    if !together || !scale.iter().all(|s| s.is_finite()) {
        return None;
    }
    let mut out = analysis.clone();
    out["foreground"] = new[0].json();
    out["background"] = new[1].json();
    for (key, k) in [("shiftX", scale[0]), ("shiftY", scale[1])] {
        out[key] = json!(number(analysis, key, 0.) * k);
    }
    let shifts = out["regionShift"].as_array_mut().into_iter().flatten();
    for (i, v) in shifts.enumerate() {
        *v = json!(v.as_f64().unwrap_or(0.) * scale[i % 2]);
    }
    // The Mac app throws away matches with larger shifts than this.
    let far = |v: &Value| v.as_f64().is_some_and(|v| v.abs() > 1024.);
    let shifts = out["regionShift"].as_array().into_iter().flatten();
    let too_far = far(&out["shiftX"]) || far(&out["shiftY"]) || { shifts }.any(far);
    (!too_far).then_some(out)
}

/// The photos in joins, which `keep_matches` compares with later.
pub fn joined(deck: &Deck) -> Vec<Layer> {
    let targets: HashSet<&str> = deck.layers.iter().filter_map(Layer::target).collect();
    let mut found = deck.layers.clone();
    found.retain(|l| l.seam.is_some() || targets.contains(l.id.as_str()));
    found
}

/// After an edit, moves the matches of blend groups that moved as a whole, and draws old blends
/// the current way once they're edited. `before` has the layers as they were. Every step of a
/// `drag` compares with its start, so earlier steps have already changed the matches.
pub fn keep_matches(before: &[Layer], deck: &mut Deck, drag: bool) {
    let width = deck.w as f32;
    for i in 0..deck.layers.len() {
        let l = &deck.layers[i];
        let Some(seam) = &l.seam else { continue };
        let Some(old) = find(before, &l.id) else {
            continue;
        };
        let Some(old_seam) = &old.seam else { continue };
        let target = l.target().and_then(|t| find(&deck.layers, t));
        let old_target = old.target().and_then(|t| find(before, t));
        let [now, was] = [l, old].map(|l| Source::of(l, width));
        let [now_under, was_under] = [target, old_target].map(|l| l.map(|l| Source::of(l, width)));
        let same_seam = Arc::ptr_eq(seam, old_seam) || seam == old_seam;
        if now == was && now_under == was_under && (same_seam || drag) {
            if !same_seam {
                deck.layers[i].seam.clone_from(&old.seam);
            }
            continue;
        }
        let stayed = now.near(&was)
            && match (&now_under, &was_under) {
                (Some(a), Some(b)) => a.near(b) && l.target() == old.target(),
                (a, b) => a.is_none() && b.is_none(),
            };
        let refine = old_seam["version"].as_i64().unwrap_or(1) < REFINED && !(same_seam && stayed);
        let grouped =
            l.group_kind() == Some("blend") && target.is_some_and(|t| t.group_id() == l.group_id());
        let a = &seam["analysis"];
        let analysis = match (&now_under, &was_under) {
            (Some(under), Some(old_under))
                if (grouped || stayed)
                    && old.target() == l.target()
                    && old_seam["edge"] == seam["edge"]
                    && (drag || a.is_null() || *a == old_seam["analysis"])
                    && is_matched(old_seam, &was, old_under) =>
            {
                let (old, new) = ([&was, old_under], [&now, under]);
                rebased(&old_seam["analysis"], old, new)
            }
            _ => None,
        };
        // A step that breaks the match leaves the one from the start, as a single edit does.
        let analysis = analysis.or_else(|| {
            let changed = drag && !a.is_null() && *a != old_seam["analysis"];
            changed.then(|| old_seam["analysis"].clone())
        });
        if !refine && analysis.is_none() {
            continue;
        }
        let Some(seam) = &mut deck.layers[i].seam else {
            continue;
        };
        let seam = Arc::make_mut(seam);
        if refine {
            seam["version"] = json!(CURRENT);
        }
        if let Some(analysis) = analysis {
            seam["analysis"] = analysis;
        }
    }
}

/// The photos `id` can blend into, nearest first.
pub fn candidates(deck: &Deck, id: &str) -> Vec<String> {
    let Some(at) = deck.layers.iter().position(|l| l.id == id) else {
        return vec![];
    };
    let top = &deck.layers[at];
    if !photo(top) {
        return vec![];
    }
    let loops = |from: &Layer| {
        let mut seen = HashSet::new();
        let mut current = Some(from.id.as_str());
        while let Some(c) = current.filter(|c| seen.insert(*c)) {
            if c == id {
                return true;
            }
            current = find(&deck.layers, c).and_then(Layer::target);
        }
        false
    };
    let center = |l: &Layer| [l.x + l.w / 2., l.y + l.h / 2.];
    let [x, y] = center(top);
    let mut found: Vec<(f32, &Layer)> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(i, l)| {
            let above =
                top.group_kind() == Some("blend") && top.group_id() == l.group_id() && *i >= at;
            l.slide == top.slide && l.id != id && l.visible && l.opacity > 0. && photo(l) && !above
        })
        .filter(|(_, l)| !loops(l))
        .map(|(_, l)| {
            let [a, b] = center(l);
            ((a - x).hypot(b - y), l)
        })
        .collect();
    found.sort_by(|a, b| a.0.total_cmp(&b.0));
    found.into_iter().map(|(_, l)| l.id.clone()).collect()
}

/// Every photo that blending the selection takes in.
pub fn inputs(deck: &Deck, selection: &[String]) -> Vec<String> {
    let mut ids = selection.to_vec();
    if let [only] = selection {
        match candidates(deck, only).into_iter().next() {
            Some(nearest) => ids.push(nearest),
            None => return vec![],
        }
    }
    let Some(slide) = find(&deck.layers, ids.first().map_or("", |s| s)).map(|l| l.slide) else {
        return vec![];
    };
    for id in ids.clone() {
        let linked = edit::blend_component(deck, &id);
        ids.extend(linked.into_iter().map(|i| deck.layers[i].id.clone()));
    }
    edit::expanded_to_groups(deck, slide, &ids)
}

fn can_join(l: &Layer) -> bool {
    !l.locked && l.visible && l.opacity > 0. && photo(l)
}

/// The shared part of two layers, ignoring rotation, or `None` when they're apart.
fn shared(a: &Layer, b: &Layer) -> Option<[f32; 2]> {
    let w = (a.x + a.w).min(b.x + b.w) - a.x.max(b.x);
    let h = (a.y + a.h).min(b.y + b.h) - a.y.max(b.y);
    (w >= 0. && h >= 0.).then_some([w, h])
}

/// Whether a join is a double exposure.
fn is_exposure(l: &Layer) -> bool {
    l.seam.as_ref().is_some_and(|s| s["style"] == EXPOSURE)
}

/// A new join's settings.
fn new_seam(under: &Layer, edge: &str, across: f32) -> Value {
    let width = (f64::from(across) * 0.65).clamp(1., 80.);
    let mut seam = json!({
        "targetLayerID": under.id, "edge": edge, "width": width,
        "position": 0.5, "colorMatch": 1.0, "alignment": 1.0, "offsetX": 0.0, "offsetY": 0.0,
        "followsDetail": true, "style": "automatic", "edgeStyle": "clean",
        "colorReach": "nearSeam", "version": CURRENT, "tilt": 0.0, "curve": 0.0, "wave": 0.0,
        "waveCount": 2.0, "taper": 0.0, "roughness": 1.0, "textureScale": 1.0, "seed": 0.0,
        "luminosity": 0.0, "protectSubjects": true, "adaptiveWidth": true, "toneMatch": 0.6,
    });
    add_exposure(&mut seam);
    seam
}

/// Fills in the double exposure settings a join doesn't have yet.
fn add_exposure(seam: &mut Value) {
    for (key, v) in [
        ("exposureMode", json!("film")),
        ("exposureMix", json!(0.5)),
        ("exposureContrast", json!(0.2)),
        ("exposureColor", json!(1.0)),
        ("exposureFade", json!(0.0)),
        ("exposureArea", json!("everywhere")),
    ] {
        if seam[key].is_null() {
            seam[key] = v;
        }
    }
}

/// The side of `l` that faces the photo under it.
fn facing(l: &Layer, under: &Layer) -> &'static str {
    let dx = (l.x + l.w / 2. - under.x - under.w / 2.) / l.w.min(under.w).max(1.);
    let dy = (l.y + l.h / 2. - under.y - under.h / 2.) / l.h.min(under.h).max(1.);
    match (dx.abs() >= dy.abs(), dx >= 0., dy >= 0.) {
        (true, true, _) => "left",
        (true, false, _) => "right",
        (false, _, true) => "top",
        _ => "bottom",
    }
}

/// Gives `l` the frame of the photo under it, filled the way a new photo fills one.
fn line_up(l: &mut Layer, under: &Layer) {
    (l.x, l.y, l.w, l.h, l.angle) = (under.x, under.y, under.w, under.h, under.angle);
    (l.crop, l.offset) = (1., [0.; 2]);
    if !l.data.is_object() {
        l.data = Arc::new(json!({}));
    }
    let mask = |l: &Layer| l.data["mask"].as_str().unwrap_or("rect").to_owned();
    if mask(l) != mask(under) {
        Arc::make_mut(&mut l.data)["mask"] = json!(mask(under));
    }
    if l.corner_radius() != under.corner_radius() {
        Arc::make_mut(&mut l.data)["cornerRadius"] = under.data["cornerRadius"].clone();
        if l.data["cornerRadius"].is_null() {
            Arc::make_mut(&mut l.data)["cornerRadius"] = json!(0.);
        }
    }
    l.refresh_plain();
}

/// Exposes `l` over the photo under it. Photos that don't already share most of their area are
/// lined up first, because only the part they share is exposed twice.
fn exposed(l: &Layer, under: &Layer) -> Layer {
    let mut l = l.clone();
    let [w, h] = shared(&l, under).unwrap_or_default();
    if w * h < 0.5 * (l.w * l.h).min(under.w * under.h) {
        line_up(&mut l, under);
    }
    if l.target() == Some(under.id.as_str()) {
        if let Some(seam) = &mut l.seam {
            let seam = Arc::make_mut(seam);
            if seam["style"] != EXPOSURE {
                seam["style"] = json!(EXPOSURE);
                add_exposure(seam);
            }
            seam["version"] = json!(CURRENT);
        }
        return l;
    }
    let [w, h] = shared(&l, under).unwrap_or_default();
    let edge = facing(&l, under);
    let mut seam = new_seam(under, edge, if is_sideways(edge) { w } else { h });
    seam["style"] = json!(EXPOSURE);
    l.seam = Some(Arc::new(seam));
    l
}

/// Joins `l` to the photo under it, bringing it close enough to overlap first.
fn placed(l: &Layer, under: &Layer) -> Layer {
    let edge = facing(l, under);
    let sideways = is_sideways(edge);
    let mut l = l.clone();
    if shared(&l, under).is_none_or(|[w, h]| w < 3. || h < 3.) {
        let size = if sideways {
            l.w.min(under.w)
        } else {
            l.h.min(under.h)
        };
        let overlap = (size * 0.18).clamp(16f32.min(size * 0.5), 192f32.min(size * 0.5));
        match edge {
            "left" => l.x = under.x + under.w - overlap,
            "right" => l.x = under.x - l.w + overlap,
            "top" => l.y = under.y + under.h - overlap,
            _ => l.y = under.y - l.h + overlap,
        }
        if sideways && (l.y + l.h <= under.y || l.y >= under.y + under.h) {
            l.y = under.y + under.h / 2. - l.h / 2.;
        } else if !sideways && (l.x + l.w <= under.x || l.x >= under.x + under.w) {
            l.x = under.x + under.w / 2. - l.w / 2.;
        }
    }
    let kept = l.target() == Some(under.id.as_str())
        && !is_exposure(&l)
        && l.seam
            .as_ref()
            .is_some_and(|s| s["edge"].as_str().unwrap_or("left") == edge);
    if kept {
        if let Some(seam) = &mut l.seam {
            Arc::make_mut(seam)["version"] = json!(CURRENT);
        }
        return l;
    }
    let [w, h] = shared(&l, under).unwrap_or_default();
    l.seam = Some(Arc::new(new_seam(
        under,
        edge,
        if sideways { w } else { h },
    )));
    l
}

/// How `create` joins photos.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Join {
    /// Double exposures stay as they are, and a photo added to a stack of them is one too.
    Seam,
    Exposure,
}

/// Blends photos on one slide into a group, each over the one before, and returns them in that
/// order. Of two, `front` goes on top. `added` is a photo that isn't on the slide yet.
pub fn create(
    deck: &mut Deck,
    ids: &[String],
    front: Option<&str>,
    added: Option<Layer>,
    kind: Join,
) -> Option<Vec<String>> {
    let mut members: Vec<Layer> = { deck.layers.iter() }
        .filter(|l| ids.contains(&l.id))
        .cloned()
        .collect();
    let slide = members.first()?.slide;
    members.extend(added);
    if members.len() < 2 || !members.iter().all(|l| can_join(l) && l.slide == slide) {
        return None;
    }
    let front = members.iter().position(|l| Some(l.id.as_str()) == front);
    let joins = || members.iter().filter(|l| l.seam.is_some());
    // Photos exposed over each other share a place, so their order is the one they're stacked in.
    let stacked = kind == Join::Exposure || joins().any(is_exposure);
    let expose = kind == Join::Exposure || (stacked && joins().all(is_exposure));
    if let (true, Some(front)) = (stacked || members.len() == 2, front) {
        let front = members.remove(front);
        members.push(front);
    } else if !stacked {
        let middle = |l: &Layer| [l.x + l.w / 2., l.y + l.h / 2.];
        let spread = |axis: usize| {
            let at = members.iter().map(|l| middle(l)[axis]);
            at.clone().fold(f32::MIN, f32::max) - at.fold(f32::MAX, f32::min)
        };
        let axis = usize::from(spread(0) < spread(1));
        members.sort_by(|a, b| middle(a)[axis].total_cmp(&middle(b)[axis]));
    }
    let first_group = members[0].group_id().map(str::to_owned);
    let same_group = first_group.filter(|g| {
        members
            .iter()
            .all(|l| l.group_kind() == Some("blend") && l.group_id() == Some(g))
    });
    let group = same_group.unwrap_or_else(uid);
    members[0].seam = None;
    for i in 0..members.len() {
        if i > 0 {
            let (l, under) = (&members[i], &members[i - 1]);
            let kept = is_exposure(l) && l.target() == Some(under.id.as_str());
            members[i] = if expose || kept {
                exposed(l, under)
            } else {
                placed(l, under)
            };
        }
        members[i].set_group(Some(&group), Some("blend"));
    }
    let order: Vec<String> = members.iter().map(|l| l.id.clone()).collect();
    let joins = |l: &Layer| order.contains(&l.id);
    let top = deck.layers.iter().rposition(&joins)?;
    let at = { deck.layers[..top].iter() }.filter(|l| !joins(l)).count();
    deck.layers.retain(|l| !joins(l));
    deck.layers.splice(at..at, members);
    edit::normalize_singleton_groups(deck, slide);
    Some(order)
}

/// Limits a changed setting to what the Mac app takes. `None` if it isn't a blend setting.
fn setting(key: &str, v: &Value) -> Option<Value> {
    let (low, high) = match key {
        "width" => (1., 4096.),
        "position" | "colorMatch" | "alignment" | "wave" | "toneMatch" | "exposureMix"
        | "exposureContrast" | "exposureColor" | "exposureFade" => (0., 1.),
        "offsetX" | "offsetY" => (-1024., 1024.),
        "tilt" | "curve" | "luminosity" => (-1., 1.),
        "waveCount" => (0.5, 8.),
        "taper" => (-0.9, 0.9),
        "roughness" => (0., 2.),
        "textureScale" => (0.25, 4.),
        "seed" => (0., 9999.),
        "protectSubjects" | "adaptiveWidth" | "followsDetail" => {
            return v.as_bool().map(Value::from);
        }
        "edge" | "style" | "edgeStyle" | "colorReach" | "exposureMode" | "exposureArea" => {
            let known: &[&str] = match key {
                "edge" => &["left", "right", "top", "bottom"],
                "style" => &["automatic", "seamless", "soft"],
                "edgeStyle" => &["clean", "organic", "brush", "grain", "glow", "leak"],
                "exposureMode" => &["film", "screen", "lighten", "multiply", "overlay"],
                "exposureArea" => &["everywhere", "subject", "background"],
                _ => &["nearSeam", "wholePhoto"],
            };
            return v.as_str().filter(|v| known.contains(v)).map(Value::from);
        }
        _ => return None,
    };
    let v = v.as_f64().filter(|v| v.is_finite())?;
    Some(json!(v.clamp(low, high)))
}

/// Changes settings of the joins of `ids`.
pub fn apply(deck: &mut Deck, ids: &[String], values: &Map<String, Value>) -> bool {
    let values: Vec<_> = values
        .iter()
        .filter_map(|(k, v)| Some((k, setting(k, v)?)))
        .collect();
    let mut changed = false;
    for l in &mut deck.layers {
        if l.locked || !ids.contains(&l.id) {
            continue;
        }
        let Some(seam) = &mut l.seam else { continue };
        let mut next = (**seam).clone();
        for (key, v) in &values {
            // `set_kind` turns a double exposure back into a seam.
            if *key == "style" && next["style"] == EXPOSURE {
                continue;
            }
            if *key == "edge" && next["edge"].as_str().unwrap_or("left") != v {
                next["analysis"] = Value::Null;
            }
            next[key.as_str()] = v.clone();
        }
        if next != **seam {
            next["version"] = json!(CURRENT);
            *seam = Arc::new(next);
            changed = true;
        }
    }
    changed
}

/// The settings behind a shape button.
fn shape(name: &str) -> Option<Map<String, Value>> {
    let mut v = json!({"tilt": 0., "curve": 0., "wave": 0., "taper": 0.});
    match name {
        "straight" => {}
        "diagonal" => v["tilt"] = json!(0.8),
        "arc" => v["curve"] = json!(0.6),
        "wave" => (v["wave"], v["waveCount"]) = (json!(0.7), json!(2.)),
        "sweep" => {
            v = json!({"tilt": 0.45, "curve": 0.45, "wave": 0.12, "waveCount": 1.5, "taper": 0.5});
        }
        _ => return None,
    }
    v.as_object().cloned()
}

/// A join's photo, the one under it, and which edge they meet at.
fn join<'a>(deck: &'a Deck, id: &str) -> Option<(&'a Layer, &'a Layer, &'a str)> {
    let l = find(&deck.layers, id)?;
    let under = find(&deck.layers, l.target()?)?;
    let edge = l.seam.as_ref()?["edge"].as_str().unwrap_or("left");
    Some((l, under, edge))
}

fn is_sideways(edge: &str) -> bool {
    matches!(edge, "left" | "right")
}

/// How much a join overlaps, as a fraction of the smaller photo across it.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn overlap(deck: &Deck, id: &str) -> f32 {
    let Some((l, under, edge)) = join(deck, id) else {
        return 0.;
    };
    let [w, h] = shared(l, under).unwrap_or_default();
    if is_sideways(edge) {
        w / l.w.min(under.w)
    } else {
        h / l.h.min(under.h)
    }
}

/// The photo and every photo blended over it, directly or through other joins.
fn chain(deck: &Deck, id: &str) -> Vec<String> {
    let Some(slide) = find(&deck.layers, id).map(|l| l.slide) else {
        return vec![];
    };
    let mut chain = vec![id.to_owned()];
    let mut i = 0;
    while i < chain.len() {
        for l in deck.layers.iter().filter(|l| l.slide == slide) {
            if l.target() == Some(&chain[i]) && !chain.contains(&l.id) {
                chain.push(l.id.clone());
            }
        }
        i += 1;
    }
    chain
}

/// The overlap moves photos, so they have to be upright and unlocked.
pub fn can_overlap(deck: &Deck, id: &str) -> bool {
    join(deck, id).is_some_and(|(l, under, _)| {
        let upright = l.angle == 0. && under.angle == 0.;
        let free = |id: &String| find(&deck.layers, id).is_some_and(|l| !l.locked);
        upright && !under.locked && chain(deck, id).iter().all(free)
    })
}

/// Moves a photo, and those blended over it, until its join overlaps by `fraction`.
pub fn set_overlap(deck: &mut Deck, id: &str, fraction: f32) -> bool {
    let Some((l, under, edge)) = join(deck, id).filter(|_| can_overlap(deck, id)) else {
        return false;
    };
    let sideways = is_sideways(edge);
    let size = if sideways {
        l.w.min(under.w)
    } else {
        l.h.min(under.h)
    };
    let overlap = fraction.clamp(0.05, 0.8) * size;
    let by = match edge {
        "left" => under.x + under.w - overlap - l.x,
        "right" => under.x + overlap - l.x - l.w,
        "top" => under.y + under.h - overlap - l.y,
        _ => under.y + overlap - l.y - l.h,
    };
    if !by.is_finite() || by.abs() <= 0.001 {
        return false;
    }
    let chain = chain(deck, id);
    for l in deck.layers.iter_mut().filter(|l| chain.contains(&l.id)) {
        *(if sideways { &mut l.x } else { &mut l.y }) += by;
    }
    true
}

/// Turns joins into double exposures or back into seams, and returns the ones that changed.
/// Photos blended over one that lines up with its partner move along with it.
pub fn set_kind(deck: &mut Deck, ids: &[String], kind: Join) -> Vec<String> {
    let mut changed = vec![];
    let order: Vec<String> = deck.layers.iter().map(|l| l.id.clone()).collect();
    for id in order.iter().filter(|id| ids.contains(id)) {
        let Some((l, under, _)) = join(deck, id) else {
            continue;
        };
        if l.locked || is_exposure(l) == (kind == Join::Exposure) {
            continue;
        }
        let next = if kind == Join::Exposure {
            exposed(l, under)
        } else {
            let mut next = l.clone();
            let [w, h] = shared(l, under).unwrap_or_default();
            let edge = facing(l, under);
            if let Some(seam) = &mut next.seam {
                let seam = Arc::make_mut(seam);
                let fresh = new_seam(under, edge, if is_sideways(edge) { w } else { h });
                if seam["edge"] != fresh["edge"] {
                    seam["analysis"] = Value::Null;
                }
                for key in ["edge", "width", "style", "version"] {
                    seam[key] = fresh[key].clone();
                }
            }
            next
        };
        let middle = |l: &Layer| [l.x + l.w / 2., l.y + l.h / 2.];
        let ([x, y], [to_x, to_y]) = (middle(l), middle(&next));
        for over in chain(deck, id) {
            for l in deck.layers.iter_mut().filter(|l| l.id == over) {
                if l.id == next.id {
                    *l = next.clone();
                } else if !l.locked {
                    (l.x, l.y) = (l.x + to_x - x, l.y + to_y - y);
                }
            }
        }
        changed.push(id.clone());
    }
    changed
}

/// Gives a double exposure's photo the frame of the one under it.
pub fn line_up_exposure(deck: &mut Deck, id: &str) -> bool {
    let Some((l, under, _)) = join(deck, id).filter(|(l, ..)| !l.locked && is_exposure(l)) else {
        return false;
    };
    let mut next = l.clone();
    line_up(&mut next, under);
    if next.same(l) {
        return false;
    }
    if let Some(l) = deck.layers.iter_mut().find(|l| l.id == id) {
        *l = next;
    }
    true
}

/// Trades the places of a double exposure's photos, so the one beneath goes on top. Returns the
/// joins to match again.
pub fn swap_exposure(deck: &mut Deck, id: &str) -> Vec<String> {
    let found = join(deck, id)
        .filter(|(l, under, _)| !l.locked && !under.locked && is_exposure(l))
        .map(|(_, under, _)| under.id.clone());
    let Some(under) = found else { return vec![] };
    let place = |id: &str| deck.layers.iter().position(|l| l.id == id);
    let (Some(top), Some(bottom)) = (place(id), place(&under)) else {
        return vec![];
    };
    // Each photo takes over the other's joins, so photos above and beneath stay in the chain.
    let (upper, lower) = (
        deck.layers[top].seam.take(),
        deck.layers[bottom].seam.take(),
    );
    (deck.layers[top].seam, deck.layers[bottom].seam) = (lower, upper);
    deck.layers.swap(top, bottom);
    let mut stale = vec![];
    for l in &mut deck.layers {
        // The one between the two names the photo that's now on top, until it's turned around.
        let next = match l.target() {
            Some(t) if t == id => under.clone(),
            Some(t) if t == under => id.to_owned(),
            _ if l.id == id && l.seam.is_some() => l.target().unwrap_or_default().to_owned(),
            _ => continue,
        };
        if let Some(seam) = &mut l.seam {
            let seam = Arc::make_mut(seam);
            seam["targetLayerID"] = json!(next);
            seam["analysis"] = Value::Null;
            stale.push(l.id.clone());
        }
    }
    stale
}

/// The joins among `ids` with both photos there to match.
fn matchable(deck: &Deck, ids: &[String]) -> Vec<String> {
    let ready = |id: &&String| join(deck, id).is_some_and(|(l, under, _)| photo(l) && photo(under));
    ids.iter().filter(ready).cloned().collect()
}

/// Puts finished matches on the joins they still fit.
fn apply_matches(deck: &mut Deck, found: HashMap<String, (String, Value)>) -> bool {
    let width = deck.w as f32;
    let mut changed = false;
    for (id, (target, mut analysis)) in found {
        let Some((l, under, edge)) = join(deck, &id) else {
            continue;
        };
        let [from, to] = [l, under].map(|l| Source::of(l, width));
        let seam = json!({"edge": edge, "analysis": analysis});
        if under.id != target || !is_matched(&seam, &from, &to) {
            continue;
        }
        analysis["foreground"] = from.json();
        analysis["background"] = to.json();
        let l = deck.layers.iter_mut().find(|l| l.id == id);
        if let Some(seam) = l.and_then(|l| l.seam.as_mut()) {
            let seam = Arc::make_mut(seam);
            seam["analysis"] = analysis;
            seam["version"] = json!(CURRENT);
            changed = true;
        }
    }
    changed
}

/// Matches joins on one slide, and says which photo each was matched to. Blocks for a while.
#[cfg(target_os = "macos")]
fn match_now(deck: &Deck, ids: &[String]) -> HashMap<String, (String, Value)> {
    let Some((request, targets)) = match_request(deck, ids) else {
        return HashMap::new();
    };
    let found = backend::match_seams(&request.json, ids).unwrap_or_default();
    with_targets(found, &targets)
}

/// Matches every join again and compares that with what the Mac app saved.
#[cfg(target_os = "macos")]
pub fn verify(deck: &Deck) {
    let width = deck.w as f32;
    for l in &deck.layers {
        let Some((_, under, _)) = join(deck, &l.id) else {
            continue;
        };
        let seam = l.seam.as_deref().unwrap_or(&Value::Null);
        if seam["analysis"].is_null() {
            println!("{}: never matched", l.id);
            continue;
        }
        let current = is_matched(seam, &Source::of(l, width), &Source::of(under, width));
        let start = std::time::Instant::now();
        let Some((_, new)) = match_now(deck, std::slice::from_ref(&l.id)).remove(&l.id) else {
            println!("{}: can't match, saved match is current: {current}", l.id);
            continue;
        };
        let took = start.elapsed();
        let old = &seam["analysis"];
        let mut differs = vec![];
        for (key, a) in old.as_object().into_iter().flatten() {
            let b = &new[key];
            let off = |a: &Value, b: &Value| match (a.as_f64(), b.as_f64()) {
                (Some(a), Some(b)) => (a - b).abs(),
                _ if a == b => 0.,
                _ => f64::INFINITY,
            };
            let worst = match (a.as_array(), b.as_array()) {
                (Some(a), Some(b)) if a.len() == b.len() => {
                    a.iter().zip(b).map(|(a, b)| off(a, b)).fold(0., f64::max)
                }
                _ => off(a, b),
            };
            if worst > 1e-9 {
                differs.push(format!("{key} by {worst:.4}"));
            }
        }
        println!("{}: current {current}, {took:?}, differs {differs:?}", l.id);
    }
}

/// Edits every blend a different way and matches it, for comparing with the Mac app's drawing.
#[cfg(target_os = "macos")]
pub fn sample(deck: &mut Deck) {
    let joins: Vec<String> = { deck.layers.iter() }
        .filter(|l| l.seam.is_some())
        .map(|l| l.id.clone())
        .collect();
    let shapes = ["wave", "sweep", "diagonal", "arc", "straight"];
    let edges = ["organic", "brush", "grain", "glow", "leak", "clean"];
    for (i, id) in joins.iter().enumerate() {
        let id = std::slice::from_ref(id);
        let mut values = shape(shapes[i % 5]).unwrap_or_default();
        values.insert("edgeStyle".into(), json!(edges[i % 6]));
        values.insert("seed".into(), json!(i * 77));
        values.insert("protectSubjects".into(), json!(i % 2 == 0));
        values.insert("adaptiveWidth".into(), json!(i % 3 == 0));
        values.insert("luminosity".into(), json!((i % 4) as f64 * 0.3 - 0.3));
        for l in deck.layers.iter_mut().filter(|l| l.id == id[0]) {
            l.locked = false;
        }
        apply(deck, id, &values);
        if i % 2 == 0 {
            set_overlap(deck, &id[0], 0.35);
        }
        let found = match_now(deck, id);
        println!("{}: matched {}", id[0], apply_matches(deck, found));
        // Move the group by an odd amount, which its matches have to follow.
        let before = joined(deck);
        let group = { deck.layers.iter().find(|l| l.id == id[0]) }
            .and_then(|l| Some(l.group_id()?.to_owned()));
        for l in &mut deck.layers {
            if group.is_some() && l.group_id() == group.as_deref() {
                (l.x, l.y) = (l.x + 3.3, l.y - 2.7);
            }
        }
        keep_matches(&before, deck, false);
    }
}

/// What matching joins on one slide takes: the photos, and which one is under each join's.
fn match_request(deck: &Deck, ids: &[String]) -> Option<(Request, HashMap<String, String>)> {
    let targets: HashMap<String, String> = ids
        .iter()
        .filter_map(|id| Some((id.clone(), join(deck, id)?.1.id.clone())))
        .collect();
    let pairs: Vec<&Layer> = { deck.layers.iter() }
        .filter(|l| ids.contains(&l.id) || targets.values().any(|t| *t == l.id))
        .collect();
    let slide = pairs.first()?.slide;
    Some((deck.describe(slide, &pairs, true), targets))
}

fn with_targets(
    found: HashMap<String, Value>,
    targets: &HashMap<String, String>,
) -> HashMap<String, (String, Value)> {
    { found.into_iter() }
        .filter_map(|(id, a)| Some((id.clone(), (targets.get(&id)?.clone(), a))))
        .collect()
}

/// Whether the layers are all from one blend group.
fn one_blend(picked: &[&Layer]) -> bool {
    let blend =
        |l: &&Layer| l.group_kind() == Some("blend") && l.group_id() == picked[0].group_id();
    picked.len() > 1 && picked.iter().all(blend)
}

fn ids(c: &Value) -> Vec<String> {
    let list = c["layers"].as_array().into_iter().flatten();
    { list.chain([&c["layer"]]) }
        .filter_map(Value::as_str)
        .map(str::to_owned)
        .collect()
}

impl Studio {
    /// Keeps matches with their photos after any edit, as the Mac app's `perform` does.
    pub(crate) fn keep_matches(&mut self) {
        if let Some(d) = self.drag.as_ref().filter(|d| d.edits()) {
            return keep_matches(&d.before.layers, &mut self.deck, true);
        }
        if self.joined.0 != self.revision {
            keep_matches(&self.joined.1, &mut self.deck, false);
            self.joined = (self.revision, joined(&self.deck));
        }
    }

    /// Runs one of the blend commands. False if it isn't one.
    pub(crate) fn blend_command(
        &mut self,
        name: &str,
        c: &Value,
        window: &Window,
        cx: &mut Context<Self>,
    ) -> bool {
        let ids = ids(c);
        let first = ids.first().cloned().unwrap_or_default();
        let before = self.deck.clone();
        match name {
            "blend" => self.blend(window, cx),
            "separateBlend" => {
                self.stop_matching();
                if edit::separate_blend(&mut self.deck, &self.selection) {
                    self.remember(before);
                }
            }
            "blendWith" => match c["target"].as_str().filter(|t| !t.is_empty()) {
                Some(target) => self.blend_with(&first, target, window, cx),
                None => self.remove_blend(&first),
            },
            "blendAdd" => self.blend_add(c, window, cx),
            "blendSet" => {
                let Some(values) = c["values"].as_object() else {
                    return true;
                };
                if apply(&mut self.deck, &ids, values) {
                    let keys: Vec<_> = values.keys().map(String::as_str).collect();
                    self.commit_merged(before, format!("blend:{first}:{}", keys.join(",")));
                }
            }
            "blendShape" => {
                let values = shape(c["value"].as_str().unwrap_or_default());
                if values.is_some_and(|v| apply(&mut self.deck, &ids, &v)) {
                    self.remember(before);
                }
            }
            "blendFlip" => {
                let Some(seam) = find(&self.deck.layers, &first).and_then(|l| l.seam.as_ref())
                else {
                    return true;
                };
                let flipped = ["tilt", "curve", "taper"]
                    .map(|key| (key.to_owned(), json!(0. - number(seam, key, 0.))));
                if apply(&mut self.deck, &ids, &Map::from_iter(flipped)) {
                    self.remember(before);
                }
            }
            "blendVary" => {
                let since = std::time::SystemTime::UNIX_EPOCH
                    .elapsed()
                    .unwrap_or_default();
                let seed = json!(1 + since.subsec_micros() % 9999);
                let values = Map::from_iter([("seed".to_owned(), seed)]);
                if apply(&mut self.deck, &ids, &values) {
                    self.remember(before);
                }
            }
            "blendOverlap" => {
                let to = c["value"].as_f64().unwrap_or_default() as f32;
                if set_overlap(&mut self.deck, &first, to) {
                    self.commit_merged(before, format!("blendOverlap:{first}"));
                }
            }
            "blendOverlapEnd" => {
                // The match joins the overlap's undo step, so there has to be one.
                let key = format!("blendOverlap:{first}");
                if self.last_set.as_ref().is_none_or(|(k, _)| *k != key) {
                    return true;
                }
                self.keep_matches();
                let width = self.deck.w as f32;
                let mut stale = chain(&self.deck, &first);
                stale.retain(|id| {
                    join(&self.deck, id).is_some_and(|(l, under, _)| {
                        let seam = l.seam.as_deref().unwrap_or(&Value::Null);
                        !is_matched(seam, &Source::of(l, width), &Source::of(under, width))
                    })
                });
                self.match_blends(stale, true, window, cx);
            }
            "doubleExpose" => self.double_expose(window, cx),
            "blendKind" => {
                let kind = if c["value"] == EXPOSURE {
                    Join::Exposure
                } else {
                    Join::Seam
                };
                let changed = set_kind(&mut self.deck, &ids, kind);
                if !changed.is_empty() {
                    self.remember(before);
                    self.match_blends(changed, true, window, cx);
                }
            }
            "exposureLineUp" => {
                if line_up_exposure(&mut self.deck, &first) {
                    self.remember(before);
                    self.match_blends(vec![first], true, window, cx);
                }
            }
            "exposureSwap" => {
                let stale = swap_exposure(&mut self.deck, &first);
                if !stale.is_empty() {
                    self.remember(before);
                    self.match_blends(stale, true, window, cx);
                }
            }
            "blendMatch" => self.match_blends(ids, false, window, cx),
            _ => return false,
        }
        true
    }

    /// ⌘B: blends the selected photos, or takes a blend apart.
    fn blend(&mut self, window: &Window, cx: &mut Context<Self>) {
        if !cfg!(target_os = "macos") {
            return self.say("Blending requires macOS");
        }
        let picked: Vec<&Layer> = { self.deck.layers.iter() }
            .filter(|l| self.selection.contains(&l.id))
            .collect();
        if one_blend(&picked) {
            return self.separate();
        }
        if let [only] = picked[..]
            && only.seam.is_some()
        {
            let id = only.id.clone();
            return self.remove_blend(&id);
        }
        if picked.is_empty() || !picked.iter().all(|l| photo(l)) {
            return self.say("Select the photos to blend first");
        }
        let ids = inputs(&self.deck, &self.selection);
        if ids.len() < 2 {
            return self.say("Add a second photo or video to this slide to blend with");
        }
        let front = self.selected.clone();
        self.create_blend(&ids, front.as_deref(), None, Join::Seam, window, cx);
    }

    fn separate(&mut self) {
        self.stop_matching();
        let before = self.deck.clone();
        if edit::separate_blend(&mut self.deck, &self.selection) {
            self.remember(before);
        }
    }

    /// ⌥⌘B: exposes the selected photos over each other. Blended photos become double
    /// exposures, and a double exposure comes apart.
    fn double_expose(&mut self, window: &Window, cx: &mut Context<Self>) {
        if !cfg!(target_os = "macos") {
            return self.say("Double exposure requires macOS");
        }
        let picked: Vec<&Layer> = { self.deck.layers.iter() }
            .filter(|l| self.selection.contains(&l.id))
            .collect();
        let joins: Vec<&Layer> = { picked.iter().copied() }
            .filter(|l| l.seam.is_some())
            .collect();
        let whole = one_blend(&picked);
        if !joins.is_empty() && (whole || picked.len() == 1) {
            if joins.iter().all(|l| is_exposure(l)) {
                let id = joins[0].id.clone();
                return if whole {
                    self.separate()
                } else {
                    self.remove_blend(&id)
                };
            }
            let ids: Vec<String> = joins.iter().map(|l| l.id.clone()).collect();
            let before = self.deck.clone();
            let changed = set_kind(&mut self.deck, &ids, Join::Exposure);
            if changed.is_empty() {
                return self.say("Unlock the photos first");
            }
            self.remember(before);
            return self.match_blends(changed, true, window, cx);
        }
        if picked.is_empty() || !picked.iter().all(|l| photo(l)) {
            return self.say("Select the photos to expose first");
        }
        let ids = inputs(&self.deck, &self.selection);
        if ids.len() < 2 {
            return self.say("Add a second photo or video to this slide to expose with");
        }
        let front = self.selected.clone();
        self.create_blend(&ids, front.as_deref(), None, Join::Exposure, window, cx);
    }

    fn create_blend(
        &mut self,
        ids: &[String],
        front: Option<&str>,
        added: Option<Layer>,
        kind: Join,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        let before = self.deck.clone();
        let Some(order) = create(&mut self.deck, ids, front, added, kind) else {
            return self.say("Only visible, unlocked photos on one slide can blend");
        };
        self.remember(before);
        self.select_layers(order.clone(), front);
        self.match_blends(order[1..].to_vec(), true, window, cx);
    }

    fn blend_with(&mut self, id: &str, target: &str, window: &Window, cx: &mut Context<Self>) {
        let Some(l) = find(&self.deck.layers, id).filter(|l| !l.locked) else {
            return;
        };
        if !candidates(&self.deck, id).iter().any(|c| c == target) {
            return;
        }
        let Some(under) = find(&self.deck.layers, target) else {
            return;
        };
        // Changing one join of a blend leaves its others alone.
        if l.group_kind() == Some("blend") && l.group_id() == under.group_id() {
            let joined = if is_exposure(l) {
                exposed(l, under)
            } else {
                placed(l, under)
            };
            self.remember(self.deck.clone());
            if let Some(l) = self.deck.layers.iter_mut().find(|l| l.id == id) {
                *l = joined;
            }
            return self.match_blends(vec![id.to_owned()], true, window, cx);
        }
        let slide = l.slide;
        let ids: Vec<String> = [id, target]
            .into_iter()
            .flat_map(|id| edit::blend_component(&self.deck, id))
            .map(|i| self.deck.layers[i].id.clone())
            .collect();
        let ids = edit::expanded_to_groups(&self.deck, slide, &ids);
        self.create_blend(&ids, Some(id), None, Join::Seam, window, cx);
    }

    /// Adds a photo from the library or the slide to the selected blend.
    fn blend_add(&mut self, c: &Value, window: &Window, cx: &mut Context<Self>) {
        let members: Vec<&Layer> = { self.deck.layers.iter() }
            .filter(|l| self.selection.contains(&l.id) && l.group_kind() == Some("blend"))
            .collect();
        let (Some(first), Some(last)) = (members.first(), members.last()) else {
            return;
        };
        let mut ids: Vec<String> = members.iter().map(|l| l.id.clone()).collect();
        if let Some(id) = c["layer"].as_str() {
            ids.push(id.to_owned());
            let ids = edit::expanded_to_groups(&self.deck, first.slide, &ids);
            return self.create_blend(&ids, Some(id), None, Join::Seam, window, cx);
        }
        let asset = c["asset"].as_str();
        let Some(m) = { self.deck.media.iter() }.find(|m| Some(m.id.as_str()) == asset) else {
            return;
        };
        let middle = |l: &Layer| [l.x + l.w / 2., l.y + l.h / 2.];
        let ([ax, ay], [bx, by]) = (middle(first), middle(last));
        let (w, h) = (self.deck.w as f32, self.deck.h as f32);
        let mut added = Layer::from_media(m, last.slide, w, h);
        (added.w, added.h) = (last.h * m.size[0] / m.size[1].max(1.), last.h);
        (added.x, added.y) = if members.len() < 2 || (bx - ax).abs() >= (by - ay).abs() {
            (last.x + last.w, last.y)
        } else {
            (last.x, last.y + last.h)
        };
        let id = added.id.clone();
        self.create_blend(&ids, Some(&id), Some(added), Join::Seam, window, cx);
    }

    fn remove_blend(&mut self, id: &str) {
        let Some(i) = { self.deck.layers.iter() }.position(|l| l.id == id) else {
            return;
        };
        if self.deck.layers[i].locked || self.deck.layers[i].seam.is_none() {
            return;
        }
        if self.matching.iter().any(|m| m == id) {
            self.stop_matching();
        }
        self.remember(self.deck.clone());
        self.deck.layers[i].seam = None;
    }

    fn stop_matching(&mut self) {
        self.match_job += 1;
        self.matching.clear();
    }

    /// Finds shared detail, colors and subjects along joins. With `same_step`, undoing the edit
    /// before it also undoes the match.
    pub(crate) fn match_blends(
        &mut self,
        ids: Vec<String>,
        same_step: bool,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        self.keep_matches();
        let ids = matchable(&self.deck, &ids);
        if ids.is_empty() || !cfg!(target_os = "macos") {
            return;
        }
        self.stop_matching();
        // Photos still on their way are matched once they're here.
        let pairs = ids.iter().filter_map(|id| join(&self.deck, id));
        if pairs
            .flat_map(|(a, b, _)| [a, b])
            .any(|l| l.path.as_os_str().is_empty())
        {
            self.links.match_later(ids);
            return;
        }
        self.matching.clone_from(&ids);
        let (job, started) = (self.match_job, self.revision);
        let Some((request, targets)) = match_request(&self.deck, &ids) else {
            return;
        };
        let work = cx.background_spawn(async move { backend::match_seams(&request.json, &ids) });
        cx.spawn_in(window, async move |this, cx| {
            let found = with_targets(work.await.unwrap_or_default(), &targets);
            // A gesture in progress owns the document until the mouse comes up.
            while { this.update_in(cx, |s, _, _| s.match_job == job && s.drag.is_some()) }
                .unwrap_or(false)
            {
                cx.background_executor()
                    .timer(Duration::from_millis(50))
                    .await;
            }
            this.update_in(cx, |s, _, cx| {
                if s.match_job != job {
                    return;
                }
                s.matching.clear();
                s.finish_matching(&targets, found, same_step && s.revision == started);
                s.dirty = true;
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn finish_matching(
        &mut self,
        targets: &HashMap<String, String>,
        found: HashMap<String, (String, Value)>,
        same_step: bool,
    ) {
        self.keep_matches();
        let before = self.deck.clone();
        if !apply_matches(&mut self.deck, found) {
            // Undoing the blend before it finished isn't a failure.
            let mut left = targets.iter();
            if left.any(|(id, t)| join(&self.deck, id).is_some_and(|(_, l, _)| l.id == *t)) {
                self.say(NO_MATCH);
            }
            return;
        }
        if same_step {
            self.revision += 1;
            self.save.mark_merged_edit();
        } else {
            self.remember(before);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::scene::Media;

    fn deck(places: &[[f32; 4]]) -> (Deck, Vec<String>) {
        let mut deck = Deck::new();
        deck.media = Arc::new(vec![Media {
            id: "photo".into(),
            name: "photo.png".into(),
            path: "photo.png".into(),
            video: false,
            size: [400., 300.],
            duration: 0.,
            ..Media::default()
        }]);
        let mut ids = vec![];
        for &[x, y, w, h] in places {
            let mut l = Layer::from_media(&deck.media[0], 0, deck.w as f32, deck.h as f32);
            (l.x, l.y, l.w, l.h) = (x, y, w, h);
            ids.push(edit::insert_on_slide(&mut deck, l));
        }
        (deck, ids)
    }
    fn get<'a>(deck: &'a Deck, id: &str) -> &'a Layer {
        find(&deck.layers, id).unwrap()
    }
    /// What the Mac app would send back for a join.
    fn match_join(deck: &mut Deck, id: &str) {
        let width = deck.w as f32;
        let (l, under, edge) = join(deck, id).unwrap();
        let analysis = json!({
            "foreground": Source::of(l, width).json(), "background": Source::of(under, width).json(),
            "edge": edge, "gain": [1, 1, 1], "bias": [0, 0, 0], "shiftX": 10., "shiftY": 4.,
            "alignmentFound": true, "path": [0.5], "regionShift": [2., 3., 4., 5.],
        });
        let found = HashMap::from([(id.to_owned(), (under.id.clone(), analysis))]);
        assert!(apply_matches(deck, found));
    }
    fn matched(deck: &Deck, id: &str) -> bool {
        let (l, under, _) = join(deck, id).unwrap();
        let [a, b] = [l, under].map(|l| Source::of(l, deck.w as f32).json());
        let analysis = &l.seam.as_ref().unwrap()["analysis"];
        // The Mac app compares these exactly.
        analysis["foreground"] == a && analysis["background"] == b
    }

    #[test]
    fn photos_side_by_side_blend_in_order_and_move_to_overlap() {
        let places = [
            [700., 0., 300., 400.],
            [0., 0., 300., 400.],
            [350., 0., 300., 400.],
        ];
        let (mut deck, ids) = deck(&places);
        let order = create(&mut deck, &ids, Some(&ids[0]), None, Join::Seam).unwrap();
        assert_eq!(order, [ids[1].clone(), ids[2].clone(), ids[0].clone()]);
        let stack: Vec<_> = deck.layers.iter().map(|l| l.id.clone()).collect();
        assert_eq!(stack, order);
        assert!(get(&deck, &order[0]).seam.is_none());
        for pair in order.windows(2) {
            let l = get(&deck, &pair[1]);
            assert_eq!(l.target(), Some(pair[0].as_str()));
            assert_eq!(l.group_kind(), Some("blend"));
            assert_eq!(l.group_id(), get(&deck, &pair[0]).group_id());
            let seam = l.seam.as_ref().unwrap();
            assert_eq!(seam["edge"], "left");
            assert_eq!(seam["protectSubjects"], true);
            // 18% of the smaller photo, as wide as 65% of it.
            assert!((overlap(&deck, &pair[1]) - 0.18).abs() < 1e-4);
            assert!((seam["width"].as_f64().unwrap() - 54. * 0.65).abs() < 1e-3);
        }
        assert_eq!(candidates(&deck, &order[0]), Vec::<String>::new());
        assert_eq!(candidates(&deck, &order[1]), [order[0].clone()]);
    }

    #[test]
    fn of_two_photos_the_chosen_one_goes_on_top() {
        let (mut deck, ids) = deck(&[[0., 0., 300., 300.], [20., 250., 300., 300.]]);
        assert_eq!(inputs(&deck, &ids[..1]), ids);
        let order = create(&mut deck, &ids, Some(&ids[0]), None, Join::Seam).unwrap();
        assert_eq!(order, [ids[1].clone(), ids[0].clone()]);
        let l = get(&deck, &ids[0]);
        assert_eq!(l.seam.as_ref().unwrap()["edge"], "bottom");
        // They overlapped already, so neither moved.
        assert_eq!([l.x, l.y], [0., 0.]);
        // A locked photo can't join.
        deck.layers[0].locked = true;
        assert!(create(&mut deck, &ids, None, None, Join::Seam).is_none());
    }

    #[test]
    fn matches_follow_a_group_that_moves_or_scales() {
        let (mut deck, ids) = deck(&[[0., 0.3, 300., 400.], [250.7, 0., 300., 400.]]);
        create(&mut deck, &ids, Some(&ids[1]), None, Join::Seam).unwrap();
        match_join(&mut deck, &ids[1]);
        let before = joined(&deck);
        for l in &mut deck.layers {
            (l.x, l.y) = (l.x + 33.3, l.y - 7.1);
        }
        assert!(!matched(&deck, &ids[1]));
        keep_matches(&before, &mut deck, false);
        assert!(matched(&deck, &ids[1]));

        let before = joined(&deck);
        let all = [33.3, -7.1, 517.4, 400.3];
        assert!(edit::resize_layers(
            &mut deck,
            &ids,
            all,
            [10., 10., all[2] * 1.5, all[3] * 1.5]
        ));
        keep_matches(&before, &mut deck, false);
        assert!(matched(&deck, &ids[1]));
        let seam = get(&deck, &ids[1]).seam.clone().unwrap();
        let shift = seam["analysis"]["regionShift"][3].as_f64().unwrap();
        assert!((shift - 7.5).abs() < 1e-3, "{shift}");

        // Moving one photo alone leaves the match behind.
        let before = joined(&deck);
        deck.layers[1].x += 5.;
        keep_matches(&before, &mut deck, false);
        assert!(!matched(&deck, &ids[1]));
    }

    #[test]
    fn matches_follow_every_step_of_a_drag() {
        let (mut deck, ids) = deck(&[[0., 0.3, 300., 400.], [250.7, 0., 300., 400.]]);
        create(&mut deck, &ids, Some(&ids[1]), None, Join::Seam).unwrap();
        match_join(&mut deck, &ids[1]);
        let before = deck.clone();
        for _ in 0..3 {
            for l in &mut deck.layers {
                l.x += 11.7;
            }
            keep_matches(&before.layers, &mut deck, true);
            assert!(matched(&deck, &ids[1]));
        }
        // Back where it started, nothing changed.
        for (l, old) in deck.layers.iter_mut().zip(&before.layers) {
            l.x = old.x;
        }
        keep_matches(&before.layers, &mut deck, true);
        assert!(deck.layers[1].same(&before.layers[1]));
        // Past a step that pulls the photos apart, the match still fits where it was made.
        deck.layers[1].x += 5.;
        keep_matches(&before.layers, &mut deck, true);
        assert!(!matched(&deck, &ids[1]));
        deck.layers[0].x += 5.;
        keep_matches(&before.layers, &mut deck, true);
        assert!(matched(&deck, &ids[1]));
    }

    #[test]
    fn rounding_on_another_slide_keeps_the_match() {
        let (mut deck, ids) = deck(&[[0.1, 0.3, 300., 400.], [250.7, 0., 300., 400.]]);
        create(&mut deck, &ids, Some(&ids[1]), None, Join::Seam).unwrap();
        match_join(&mut deck, &ids[1]);
        deck.slides = (0..15).map(|_| crate::scene::Slide::blank()).collect();
        let before = joined(&deck);
        let mut order: Vec<_> = (1..15).map(Some).collect();
        order.push(Some(0));
        deck.arrange(&order);
        keep_matches(&before, &mut deck, false);
        assert_eq!(get(&deck, &ids[1]).slide, 14);
        assert!(matched(&deck, &ids[1]));
    }

    #[test]
    fn old_blends_keep_their_look_until_edited() {
        let (mut deck, ids) = deck(&[[0., 0., 300., 400.], [250., 0., 300., 400.]]);
        deck.layers[1].seam = Some(Arc::new(json!({"targetLayerID": ids[0], "edge": "left"})));
        let version = |d: &Deck| d.layers[1].seam.as_ref().unwrap()["version"].as_i64();
        let before = joined(&deck);
        deck.layers[1].opacity = 0.5;
        keep_matches(&before, &mut deck, false);
        assert_eq!(version(&deck), None);
        deck.layers[0].x -= 5.;
        keep_matches(&before, &mut deck, false);
        assert_eq!(version(&deck), Some(3));
    }

    #[test]
    fn settings_are_limited_and_the_side_clears_the_match() {
        let (mut deck, ids) = deck(&[[0., 0., 300., 400.], [250., 0., 300., 400.]]);
        create(&mut deck, &ids, Some(&ids[1]), None, Join::Seam).unwrap();
        match_join(&mut deck, &ids[1]);
        let set = |deck: &mut Deck, v: Value| apply(deck, &ids, v.as_object().unwrap());
        assert!(set(&mut deck, json!({"tilt": 3., "edgeStyle": "brush"})));
        assert!(!set(
            &mut deck,
            json!({"edgeStyle": "torn", "targetLayerID": "x"})
        ));
        let seam = get(&deck, &ids[1]).seam.clone().unwrap();
        assert_eq!(
            (&seam["tilt"], &seam["edgeStyle"]),
            (&json!(1.), &json!("brush"))
        );
        assert!(matched(&deck, &ids[1]));
        assert!(apply(&mut deck, &ids, &shape("wave").unwrap()));
        assert!(set(&mut deck, json!({"edge": "top"})));
        assert!(get(&deck, &ids[1]).seam.as_ref().unwrap()["analysis"].is_null());
    }

    fn stack(deck: &Deck) -> Vec<&str> {
        deck.layers.iter().map(|l| l.id.as_str()).collect()
    }
    fn style<'a>(deck: &'a Deck, id: &str) -> &'a str {
        get(deck, id).seam.as_ref().unwrap()["style"]
            .as_str()
            .unwrap()
    }

    #[test]
    fn photos_apart_line_up_for_a_double_exposure() {
        let (mut deck, ids) = deck(&[[0., 0., 300., 400.], [500., 50., 200., 200.]]);
        let l = &mut deck.layers[1];
        (l.crop, l.offset, l.angle) = (2., [0.3, 0.], 20.);
        Arc::make_mut(&mut deck.layers[0].data)["mask"] = json!("ellipse");
        deck.layers[0].refresh_plain();
        let order = create(&mut deck, &ids, Some(&ids[1]), None, Join::Exposure).unwrap();
        assert_eq!(order, ids);
        let [under, l] = [&deck.layers[0], &deck.layers[1]];
        assert_eq!([l.x, l.y, l.w, l.h, l.angle], [0., 0., 300., 400., 0.]);
        assert_eq!((l.crop, l.offset), (1., [0.; 2]));
        assert!(l.data["mask"] == "ellipse" && !l.plain);
        assert_eq!(l.group_id(), under.group_id());
        let seam = l.seam.as_ref().unwrap();
        assert_eq!(
            (&seam["style"], &seam["version"]),
            (&json!(EXPOSURE), &json!(3))
        );
        assert_eq!(seam["exposureMode"], "film");
        // Lining up photos that are already lined up isn't an edit.
        assert!(!line_up_exposure(&mut deck, &ids[1]));
        deck.layers[1].x += 40.;
        assert!(line_up_exposure(&mut deck, &ids[1]));
        assert_eq!(deck.layers[1].x, 0.);
    }

    #[test]
    fn photos_that_overlap_enough_are_exposed_where_they_are() {
        let (mut deck, ids) = deck(&[[0., 0., 300., 400.], [100., 0., 300., 400.]]);
        create(&mut deck, &ids, Some(&ids[0]), None, Join::Exposure).unwrap();
        assert_eq!(stack(&deck), [&ids[1], &ids[0]]);
        assert_eq!((deck.layers[0].x, deck.layers[1].x), (100., 0.));
    }

    #[test]
    fn a_photo_added_to_a_double_exposure_is_exposed_too() {
        let places = [
            [20., 0., 300., 400.],
            [0., 0., 300., 400.],
            [900., 0., 300., 400.],
        ];
        let (mut deck, ids) = deck(&places);
        create(&mut deck, &ids[..2], None, None, Join::Exposure).unwrap();
        let before = deck.layers[1].seam.clone();
        create(&mut deck, &ids, Some(&ids[2]), None, Join::Seam).unwrap();
        // The order stays, though the second photo is left of the first.
        assert_eq!(stack(&deck), ids);
        assert_eq!(deck.layers[1].seam, before);
        assert_eq!(style(&deck, &ids[2]), EXPOSURE);
        assert_eq!(get(&deck, &ids[2]).x, 0.);
    }

    #[test]
    fn seams_turn_into_double_exposures_and_back() {
        let places = [
            [0., 0., 300., 400.],
            [250., 0., 300., 400.],
            [500., 0., 300., 400.],
        ];
        let (mut deck, ids) = deck(&places);
        create(&mut deck, &ids, None, None, Join::Seam).unwrap();
        let wave = json!({"wave": 0.4, "style": "soft"});
        apply(&mut deck, &ids[1..2], wave.as_object().unwrap());
        match_join(&mut deck, &ids[1]);
        assert_eq!(set_kind(&mut deck, &ids[1..2], Join::Exposure), ids[1..2]);
        assert_eq!(get(&deck, &ids[1]).x, 0.);
        // The photo blended over it came along, and still meets it at a seam.
        assert_eq!(get(&deck, &ids[2]).x, 250.);
        assert_eq!(style(&deck, &ids[2]), "automatic");
        // A look for seams doesn't turn it back, but choosing a seam does.
        let soft = json!({"style": "soft"});
        apply(&mut deck, &ids, soft.as_object().unwrap());
        assert_eq!(style(&deck, &ids[1]), EXPOSURE);
        assert!(set_kind(&mut deck, &ids[1..2], Join::Exposure).is_empty());
        assert_eq!(set_kind(&mut deck, &ids, Join::Seam), ids[1..2]);
        let seam = get(&deck, &ids[1]).seam.clone().unwrap();
        assert_eq!(
            (&seam["style"], &seam["wave"]),
            (&json!("automatic"), &json!(0.4))
        );
        deck.layers[1].locked = true;
        assert!(set_kind(&mut deck, &ids[1..2], Join::Exposure).is_empty());
    }

    #[test]
    fn swapping_a_double_exposure_keeps_the_photos_around_it_joined() {
        let same = [0., 0., 300., 400.];
        let (mut deck, ids) = deck(&[same; 4]);
        create(&mut deck, &ids, None, None, Join::Exposure).unwrap();
        for id in &ids[1..] {
            match_join(&mut deck, id);
        }
        let mode = json!({"exposureMode": "multiply"});
        apply(&mut deck, &ids[2..3], mode.as_object().unwrap());
        let stale = swap_exposure(&mut deck, &ids[2]);
        let order = [&ids[0], &ids[2], &ids[1], &ids[3]];
        assert_eq!(stack(&deck), order);
        for pair in order.windows(2) {
            let l = get(&deck, pair[1]);
            assert_eq!(l.target(), Some(pair[0].as_str()));
            assert!(l.seam.as_ref().unwrap()["analysis"].is_null());
            assert!(stale.contains(pair[1]));
        }
        assert!(deck.layers[0].seam.is_none());
        // The mix belongs to the place, not the photo.
        assert_eq!(
            deck.layers[2].seam.as_ref().unwrap()["exposureMode"],
            "multiply"
        );
        deck.layers[0].locked = true;
        assert!(swap_exposure(&mut deck, &ids[2]).is_empty());
    }

    #[test]
    fn moving_a_blend_keeps_the_first_refined_look() {
        let (mut deck, ids) = deck(&[[0., 0., 300., 400.], [250., 0., 300., 400.]]);
        create(&mut deck, &ids, None, None, Join::Seam).unwrap();
        let version = |d: &Deck| d.layers[1].seam.as_ref().unwrap()["version"].as_i64();
        Arc::make_mut(deck.layers[1].seam.as_mut().unwrap())["version"] = json!(2);
        let before = joined(&deck);
        deck.layers[1].x += 5.;
        keep_matches(&before, &mut deck, false);
        assert_eq!(version(&deck), Some(2));
        let brush = json!({"edgeStyle": "brush"});
        assert!(apply(&mut deck, &ids, brush.as_object().unwrap()));
        assert_eq!(version(&deck), Some(3));
    }

    #[test]
    fn overlap_moves_the_rest_of_the_chain_along() {
        let places = [
            [0., 0., 300., 400.],
            [250., 0., 300., 400.],
            [500., 0., 300., 400.],
        ];
        let (mut deck, ids) = deck(&places);
        create(&mut deck, &ids, None, None, Join::Seam).unwrap();
        match_join(&mut deck, &ids[2]);
        let before = joined(&deck);
        assert!(set_overlap(&mut deck, &ids[1], 0.5));
        keep_matches(&before, &mut deck, false);
        assert!((overlap(&deck, &ids[1]) - 0.5).abs() < 1e-4);
        assert_eq!(get(&deck, &ids[2]).x, 400.);
        // The second join moved as a whole, so it keeps its match.
        assert!(matched(&deck, &ids[2]));
        deck.layers[2].locked = true;
        assert!(!set_overlap(&mut deck, &ids[1], 0.2));
    }
}
