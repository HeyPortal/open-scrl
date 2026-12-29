//! Document editing commands: style, text, shapes, arrangement, visibility, locking and
//! backgrounds. Pure deck operations sit above the `Studio` wrappers so they can be tested
//! without a window.
use crate::{
    Studio,
    scene::{Deck, Kind, Layer, Media, VideoTrim, uid},
    text::{self, Sizing},
};
use serde_json::{Map, Value, json};
use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
    time::{Duration, Instant},
};

/// Flat keys that `style` must ignore; geometry, opacity, crop, blend and media have their own
/// commands.
const STYLE_IGNORED: &[&str] = &[
    "id",
    "kind",
    "x",
    "y",
    "width",
    "height",
    "rotation",
    "opacity",
    "seamBlend",
    "assetId",
    "cropScale",
    "cropOffsetX",
    "cropOffsetY",
    "trim",
];

/// Applies flat style keys (`null` removes a key). Returns sorted affected keys if anything
/// changed, or `None` if refused (locked) or unchanged.
pub fn apply_style(
    deck: &mut Deck,
    index: usize,
    values: &Map<String, Value>,
) -> Option<Vec<String>> {
    if deck.layers[index].locked {
        return None;
    }
    let mut layer = deck.layers[index].clone();
    if !layer.data.is_object() {
        layer.data = Arc::new(json!({}));
    }
    let mut keys = vec![];
    {
        let obj = Arc::make_mut(&mut layer.data).as_object_mut()?;
        for (k, v) in values {
            if STYLE_IGNORED.contains(&k.as_str()) {
                continue;
            }
            if v.is_null() {
                obj.remove(k);
            } else {
                obj.insert(k.clone(), v.clone());
            }
            keys.push(k.clone());
        }
    }
    if keys.is_empty() || *layer.data == *deck.layers[index].data {
        return None;
    }
    layer.refresh_plain();
    text::refit(&mut layer, &deck.layers[index], deck.w as f32);
    keys.sort();
    deck.layers[index] = layer;
    Some(keys)
}

/// Inserts a layer above every existing layer on its slide, keeping deck paint order.
pub fn insert_on_slide(deck: &mut Deck, layer: Layer) -> String {
    let id = layer.id.clone();
    let slide = layer.slide;
    let below = deck.layers.iter().rposition(|o| o.slide <= slide);
    deck.layers.insert(below.map_or(0, |i| i + 1), layer);
    id
}

/// Builds a new text layer in the Mac app's default style, in a box around its text.
pub fn make_text(deck: &Deck, slide: usize, values: Option<&Map<String, Value>>) -> Layer {
    let (fw, fh) = (deck.w as f32, deck.h as f32);
    let mut data = json!({
        "text": "",
        "fontFamily": "system-ui",
        "fontSize": 96.0,
        "fontWeight": 700,
        "italic": false,
        "fill": "#111111",
        "align": "center",
        "letterSpacing": 0.0,
        "lineHeight": 1.15,
        "stroke": "#000000",
        "strokeWidth": 0.0,
    });
    let mut name = "Text".to_owned();
    let (mut custom_x, mut custom_y, mut custom_w, mut custom_h) = (None, None, None, None);
    if let Some(values) = values {
        if let Some(n) = values
            .get("name")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            name = n.to_owned();
        }
        let num = |k: &str| {
            values
                .get(k)
                .and_then(Value::as_f64)
                .map(|v| v as f32)
                .filter(|v| v.is_finite())
        };
        custom_x = num("x");
        custom_y = num("y");
        custom_w = num("width").filter(|v| *v > 0.);
        custom_h = num("height").filter(|v| *v > 0.);
        let obj = data.as_object_mut().unwrap();
        for (k, v) in values {
            if matches!(k.as_str(), "id" | "kind" | "x" | "y" | "width" | "height") {
                continue;
            }
            if v.is_null() {
                obj.remove(k);
            } else {
                obj.insert(k.clone(), v.clone());
            }
        }
    }
    let w = custom_w.unwrap_or(fw * 0.8).clamp(8., 32768.);
    let mut layer = Layer::from_data(Kind::Text, name, slide, [0., 0., w, 96.], fw, data);
    let sizing = custom_w.map_or(Sizing::Auto, |_| Sizing::Fixed);
    let old = layer.clone();
    text::fit(&mut layer, &old, sizing, [0.; 2], fw);
    if let Some(h) = custom_h {
        layer.h = h.clamp(8., 32768.);
    }
    let local_x = custom_x.unwrap_or((fw - layer.w) / 2.);
    let y = custom_y.unwrap_or((fh - layer.h) / 2.);
    layer.x = slide as f32 * fw + local_x;
    layer.y = y;
    if let Some(obj) = Arc::make_mut(&mut layer.data).as_object_mut() {
        obj.insert("x".into(), json!(f64::from(local_x)));
        obj.insert("y".into(), json!(f64::from(y)));
        obj.insert("height".into(), json!(f64::from(layer.h)));
    }
    layer
}

/// Builds a new shape layer matching `Model/Presets.swift`.
pub fn make_shape(
    deck: &Deck,
    slide: usize,
    preset: &str,
    values: Option<&Map<String, Value>>,
) -> Option<Layer> {
    let (fw, fh) = (deck.w as f32, deck.h as f32);
    let (name, shape, x, y, w, h, fill, radius) = match preset.to_ascii_lowercase().as_str() {
        "rect" | "rectangle" => {
            let (w, h) = (fw * 0.4, fh * 0.3);
            (
                "Rectangle",
                "rect",
                (fw - w) / 2.,
                (fh - h) / 2.,
                w,
                h,
                "#7c5cff",
                24.,
            )
        }
        "ellipse" => {
            let (w, h) = (fw * 0.4, fh * 0.3);
            (
                "Ellipse",
                "ellipse",
                (fw - w) / 2.,
                (fh - h) / 2.,
                w,
                h,
                "#7c5cff",
                0.,
            )
        }
        "rounded" => {
            let s = fw * 0.5;
            (
                "Rounded",
                "rect",
                (fw - s) / 2.,
                (fh - s) / 2.,
                s,
                s,
                "#7c5cff",
                s / 5.,
            )
        }
        "circle" => {
            let s = fw * 0.5;
            (
                "Circle",
                "ellipse",
                (fw - s) / 2.,
                (fh - s) / 2.,
                s,
                s,
                "#7c5cff",
                0.,
            )
        }
        "banner" => (
            "Banner",
            "rect",
            0.,
            fh * 0.78,
            fw,
            fh * 0.16,
            "#111827",
            0.,
        ),
        "divider" => (
            "Divider",
            "rect",
            fw * 0.2,
            fh / 2. - 6.,
            fw * 0.6,
            12.,
            "#111827",
            6.,
        ),
        _ => return None,
    };
    let mut data = json!({
        "shape": shape,
        "fill": fill,
        "stroke": "transparent",
        "strokeWidth": 0.0,
        "cornerRadius": f64::from(radius),
    });
    let mut name = name.to_owned();
    if let Some(values) = values {
        if let Some(n) = values
            .get("name")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            name = n.to_owned();
        }
        let obj = data.as_object_mut().unwrap();
        for (k, v) in values {
            if matches!(k.as_str(), "id" | "kind" | "x" | "y" | "width" | "height") {
                continue;
            }
            if v.is_null() {
                obj.remove(k);
            } else {
                obj.insert(k.clone(), v.clone());
            }
        }
    }
    Some(Layer::from_data(
        Kind::Shape,
        name,
        slide,
        [x, y, w, h],
        fw,
        data,
    ))
}

/// Axis-aligned union of the layers' rotated world bounds, or `None` when empty.
pub fn union_bounds<'a>(layers: impl IntoIterator<Item = &'a Layer>) -> Option<[f32; 4]> {
    let mut bounds: Option<[f32; 4]> = None;
    for l in layers {
        let [x, y, w, h] = l.bounds();
        bounds = Some(match bounds {
            None => [x, y, w, h],
            Some([ax, ay, aw, ah]) => {
                let (min_x, min_y) = (ax.min(x), ay.min(y));
                let (max_x, max_y) = ((ax + aw).max(x + w), (ay + ah).max(y + h));
                [min_x, min_y, max_x - min_x, max_y - min_y]
            }
        });
    }
    bounds
}

/// Scales one layer proportionally with a multi-layer selection box, matching `Layer.scaled` in
/// `Model/Arrangement.swift`, and refits non-autoFit text height.
pub fn scale_layer(layer: &Layer, from: [f32; 4], to: [f32; 4], deck_w: f32) -> Layer {
    if from[2] == 0. || from[3] == 0. {
        return layer.clone();
    }
    let (sx, sy) = (to[2] / from[2], to[3] / from[3]);
    let k = (sx * sy).abs().sqrt();
    let mut result = layer.clone();
    result.x = to[0] + (layer.x - from[0]) * sx;
    result.y = to[1] + (layer.y - from[1]) * sy;
    result.w = (layer.w * sx).clamp(1., 32768.);
    result.h = (layer.h * sy).clamp(1., 32768.);

    let scale_num = |obj: &mut Map<String, Value>, key: &str, factor: f64| {
        if let Some(v) = obj.get(key).and_then(Value::as_f64) {
            obj.insert(key.into(), json!(v * factor));
        }
    };
    let k64 = f64::from(k);
    if !result.data.is_object() {
        result.data = Arc::new(json!({}));
    }
    if let Some(obj) = Arc::make_mut(&mut result.data).as_object_mut() {
        match result.kind {
            Kind::Text => {
                scale_num(obj, "fontSize", k64);
                scale_num(obj, "letterSpacing", k64);
                scale_num(obj, "strokeWidth", k64);
                if let Some(hl) = obj.get_mut("highlight").and_then(Value::as_object_mut) {
                    scale_num(hl, "padding", k64);
                    scale_num(hl, "radius", k64);
                }
            }
            Kind::Image | Kind::Video => {
                scale_num(obj, "cornerRadius", k64);
                scale_num(obj, "strokeWidth", k64);
            }
            Kind::Shape => {
                scale_num(obj, "cornerRadius", k64);
                scale_num(obj, "strokeWidth", k64);
            }
        }
        if let Some(shadow) = obj.get_mut("shadow").and_then(Value::as_object_mut) {
            scale_num(shadow, "blur", k64);
            scale_num(shadow, "offsetX", k64);
            scale_num(shadow, "offsetY", k64);
        }
    }
    if result.kind.media()
        && let Some(seam) = &mut result.seam
        && let Some(obj) = Arc::make_mut(seam).as_object_mut()
    {
        scale_num(obj, "width", k64);
        if let Some(ts) = obj.get("textureScale").and_then(Value::as_f64) {
            obj.insert("textureScale".into(), json!((ts * k64).clamp(0.25, 4.)));
        }
        scale_num(obj, "offsetX", f64::from(sx));
        scale_num(obj, "offsetY", f64::from(sy));
        obj.remove("analysis");
    }
    if result.kind == Kind::Text
        && result.data["autoFit"] != true
        && let Some(found) = crate::backend::text_layout(&result.flat_json(deck_w))
    {
        result.h = found.height.max(1.);
    }
    result
}

/// First slide owning any existing layer in `ids`.
pub fn action_slide(deck: &Deck, ids: &[String]) -> Option<usize> {
    ids.iter()
        .find_map(|id| deck.layers.iter().find(|l| l.id == *id).map(|l| l.slide))
}

/// IDs on `slide` expanded so any selected member brings its whole group, in slide paint order.
pub fn expanded_to_groups(deck: &Deck, slide: usize, ids: &[String]) -> Vec<String> {
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let groups: HashSet<&str> = deck
        .layers
        .iter()
        .filter(|l| l.slide == slide && selected.contains(l.id.as_str()))
        .filter_map(Layer::group_id)
        .collect();
    deck.layers
        .iter()
        .filter(|l| {
            l.slide == slide
                && (selected.contains(l.id.as_str())
                    || l.group_id().is_some_and(|g| groups.contains(g)))
        })
        .map(|l| l.id.clone())
        .collect()
}

pub fn group_member_ids(deck: &Deck, slide: usize, id: &str) -> Vec<String> {
    let Some(layer) = deck.layers.iter().find(|l| l.slide == slide && l.id == id) else {
        return vec![];
    };
    let Some(group) = layer.group_id() else {
        return vec![id.to_owned()];
    };
    deck.layers
        .iter()
        .filter(|l| l.slide == slide && l.group_id() == Some(group))
        .map(|l| l.id.clone())
        .collect()
}

pub struct SelectionUnit {
    pub ids: Vec<String>,
    pub bounds: [f32; 4],
    pub locked: bool,
}

/// Groups count as one unit for alignment, distribution and duplication.
pub fn selection_units(deck: &Deck, slide: usize, ids: &[String]) -> Vec<SelectionUnit> {
    let expanded = expanded_to_groups(deck, slide, ids);
    let selected: HashSet<&str> = expanded.iter().map(String::as_str).collect();
    let mut seen: HashSet<String> = HashSet::new();
    let mut units = vec![];
    for layer in deck.layers.iter().filter(|l| l.slide == slide) {
        if !selected.contains(layer.id.as_str()) || seen.contains(&layer.id) {
            continue;
        }
        let members = group_member_ids(deck, slide, &layer.id);
        for m in &members {
            seen.insert(m.clone());
        }
        let member_set: HashSet<&str> = members.iter().map(String::as_str).collect();
        let picked: Vec<&Layer> = deck
            .layers
            .iter()
            .filter(|l| l.slide == slide && member_set.contains(l.id.as_str()))
            .collect();
        if let Some(bounds) = union_bounds(picked.iter().copied()) {
            let locked = picked.iter().any(|l| l.locked);
            units.push(SelectionUnit {
                ids: members,
                bounds,
                locked,
            });
        }
    }
    units
}

/// Dissolves any 1-member group and strips invalid `groupKind: "blend"` flags on `slide`.
pub fn normalize_singleton_groups(deck: &mut Deck, slide: usize) {
    let mut counts: HashMap<String, usize> = HashMap::new();
    let mut invalid_blend: HashSet<String> = HashSet::new();
    for l in deck.layers.iter().filter(|l| l.slide == slide) {
        if let Some(g) = l.group_id() {
            *counts.entry(g.to_owned()).or_insert(0) += 1;
            if !l.kind.media() || l.group_kind() != Some("blend") {
                invalid_blend.insert(g.to_owned());
            }
        }
    }
    for l in deck.layers.iter_mut().filter(|l| l.slide == slide) {
        let Some(g) = l.group_id().map(str::to_owned) else {
            if l.group_kind().is_some() {
                l.set_group(None, None);
            }
            continue;
        };
        if counts.get(&g).copied().unwrap_or(0) <= 1 {
            l.set_group(None, None);
        } else if invalid_blend.contains(&g) && l.group_kind().is_some() {
            l.set_group(Some(&g), None);
        }
    }
}

/// Groups `ids` (expanded to existing groups) into one contiguous normal group placed at the
/// topmost selected layer's position, matching `Slide.groupLayers` in `Model/Arrangement.swift`.
pub fn group_layers(deck: &mut Deck, ids: &[String]) -> Vec<String> {
    let Some(slide) = action_slide(deck, ids) else {
        return vec![];
    };
    let members = expanded_to_groups(deck, slide, ids);
    if members.len() < 2 {
        return vec![];
    }
    let selected: HashSet<&str> = members.iter().map(String::as_str).collect();
    let slots: Vec<usize> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(_, l)| l.slide == slide)
        .map(|(i, _)| i)
        .collect();
    let Some(top) = slots
        .iter()
        .rposition(|&i| selected.contains(deck.layers[i].id.as_str()))
    else {
        return vec![];
    };
    let insertion = slots[..top]
        .iter()
        .filter(|&&i| !selected.contains(deck.layers[i].id.as_str()))
        .count();
    let group_id = uid();
    let mut block = Vec::with_capacity(members.len());
    let mut remaining = Vec::with_capacity(slots.len() - members.len());
    for &i in &slots {
        let mut l = deck.layers[i].clone();
        if selected.contains(l.id.as_str()) {
            l.set_group(Some(&group_id), None);
            block.push(l);
        } else {
            remaining.push(l);
        }
    }
    remaining.splice(insertion..insertion, block);
    for (slot, layer) in slots.into_iter().zip(remaining) {
        deck.layers[slot] = layer;
    }
    members
}

/// The photos joined to `id` by blends, directly or through each other, in slide order.
pub fn blend_component(deck: &Deck, id: &str) -> Vec<usize> {
    let Some(start) = deck.layers.iter().position(|l| l.id == id) else {
        return vec![];
    };
    let photo = |l: &Layer| l.kind.media() && l.asset_id().is_some();
    if !photo(&deck.layers[start]) {
        return vec![];
    }
    let slide = deck.layers[start].slide;
    let photos: Vec<usize> = (0..deck.layers.len())
        .filter(|&i| deck.layers[i].slide == slide && photo(&deck.layers[i]))
        .collect();
    let joins: Vec<(usize, usize)> = photos
        .iter()
        .filter_map(|&i| {
            let target = deck.layers[i].target()?;
            let under = photos.iter().find(|&&j| deck.layers[j].id == target)?;
            Some((i, *under))
        })
        .collect();
    let mut connected = HashSet::from([start]);
    loop {
        let found = connected.len();
        for &(a, b) in &joins {
            if connected.contains(&a) || connected.contains(&b) {
                connected.extend([a, b]);
            }
        }
        if connected.len() == found {
            break;
        }
    }
    photos
        .into_iter()
        .filter(|i| connected.contains(i))
        .collect()
}

/// Turns the blend `id` belongs to into a blend group without moving anything, matching
/// `EditorController.groupExistingBlend`. Returns its members, or `None` if there is nothing
/// to group or other artwork sits between the photos.
pub fn group_existing_blend(deck: &mut Deck, id: &str) -> Option<Vec<String>> {
    let members = blend_component(deck, id);
    if members.len() < 2 || members.iter().any(|&i| deck.layers[i].group_id().is_some()) {
        return None;
    }
    let slide = deck.layers[members[0]].slide;
    let (first, last) = (members[0], members[members.len() - 1]);
    let between = deck.layers[first..=last]
        .iter()
        .filter(|l| l.slide == slide);
    if between.count() != members.len() {
        return None;
    }
    let group = uid();
    for &i in &members {
        deck.layers[i].set_group(Some(&group), Some("blend"));
    }
    Some(members.iter().map(|&i| deck.layers[i].id.clone()).collect())
}

/// Removes the blending and the group from blended photos, matching `separateBlendGroup`.
pub fn separate_blend(deck: &mut Deck, ids: &[String]) -> bool {
    let mut changed = false;
    for l in deck.layers.iter_mut() {
        if ids.contains(&l.id) && !l.locked && l.group_kind() == Some("blend") {
            l.seam = None;
            l.set_group(None, None);
            changed = true;
        }
    }
    changed
}

/// Ungroups every group touched by `ids`, matching `Slide.ungroupLayers`.
pub fn ungroup_layers(deck: &mut Deck, ids: &[String]) -> bool {
    let Some(slide) = action_slide(deck, ids) else {
        return false;
    };
    let expanded = expanded_to_groups(deck, slide, ids);
    let selected: HashSet<&str> = expanded.iter().map(String::as_str).collect();
    let mut changed = false;
    for l in deck.layers.iter_mut().filter(|l| l.slide == slide) {
        if selected.contains(l.id.as_str()) && l.group_id().is_some() {
            l.set_group(None, None);
            changed = true;
        }
    }
    changed
}

/// Removes one layer from its group and dissolves any singleton group left behind.
pub fn ungroup_member(deck: &mut Deck, id: &str) -> bool {
    let Some(i) = deck.layers.iter().position(|l| l.id == id) else {
        return false;
    };
    if deck.layers[i].group_id().is_none() {
        return false;
    }
    let slide = deck.layers[i].slide;
    deck.layers[i].set_group(None, None);
    normalize_singleton_groups(deck, slide);
    true
}

/// The group ID the user has stepped into (a strict subset of one group is selected).
pub fn entered_group_id(deck: &Deck, ids: &[String]) -> Option<String> {
    if ids.is_empty() {
        return None;
    }
    let slide = action_slide(deck, ids)?;
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let picked: Vec<&Layer> = deck
        .layers
        .iter()
        .filter(|l| l.slide == slide && selected.contains(l.id.as_str()))
        .collect();
    let first_group = picked.first()?.group_id()?;
    if !picked.iter().all(|l| l.group_id() == Some(first_group)) {
        return None;
    }
    let full = group_member_ids(deck, slide, &picked[0].id);
    (full.len() > picked.len()).then(|| first_group.to_owned())
}

/// Whether grouping is offered: 2+ layers not already forming one whole group.
pub fn can_group_now(deck: &Deck, ids: &[String]) -> bool {
    let Some(slide) = action_slide(deck, ids) else {
        return false;
    };
    if expanded_to_groups(deck, slide, ids).len() < 2 {
        return false;
    }
    let units = selection_units(deck, slide, ids);
    let is_one_group = units.len() == 1
        && ids
            .first()
            .and_then(|id| deck.layers.iter().find(|l| l.id == *id))
            .is_some_and(|l| l.group_id().is_some());
    !is_one_group || entered_group_id(deck, ids).is_some()
}

/// Deletes every layer in `ids`, drops orphaned seam blends and dissolves singleton groups.
pub fn delete_layers(deck: &mut Deck, ids: &[String]) -> bool {
    let removed: HashSet<&str> = ids.iter().map(String::as_str).collect();
    if removed.is_empty() {
        return false;
    }
    let mut slides: Vec<usize> = deck
        .layers
        .iter()
        .filter(|l| removed.contains(l.id.as_str()))
        .map(|l| l.slide)
        .collect();
    if slides.is_empty() {
        return false;
    }
    slides.sort_unstable();
    slides.dedup();
    deck.layers.retain(|l| !removed.contains(l.id.as_str()));
    deck.drop_lost_blends();
    for slide in slides {
        normalize_singleton_groups(deck, slide);
    }
    true
}

/// Duplicates one or more layers (expanded to groups) shifted by `offset`, inserting each unit's
/// copies directly above its topmost source layer. Returns `(source_id, copy_id)` pairs in
/// source slide order. Internal seam blends and groups are remapped; external blends are dropped.
pub fn duplicate_layers(
    deck: &mut Deck,
    ids: &[String],
    offset: [f32; 2],
) -> Vec<(String, String)> {
    let Some(slide) = action_slide(deck, ids) else {
        return vec![];
    };
    let units = selection_units(deck, slide, ids);
    if units.is_empty() {
        return vec![];
    }
    let width = deck.w as f32;
    let mut blocks: HashMap<String, Vec<Layer>> = HashMap::new();
    let mut copies: HashMap<String, String> = HashMap::new();
    let mut ordered: Vec<(String, String)> = vec![];
    for unit in units {
        let members: HashSet<&str> = unit.ids.iter().map(String::as_str).collect();
        let sources: Vec<Layer> = deck
            .layers
            .iter()
            .filter(|l| l.slide == slide && members.contains(l.id.as_str()))
            .cloned()
            .collect();
        if sources.is_empty() {
            continue;
        }
        let keep_group = sources.len() >= 2 && sources[0].group_id().is_some();
        let new_group = keep_group.then(uid);
        let mut block = Vec::with_capacity(sources.len());
        for source in &sources {
            let mut copy = source.clone();
            let id = uid();
            copy.id = id.clone();
            if !copy.name.ends_with(" copy") {
                copy.name.push_str(" copy");
            }
            copy.x += offset[0];
            copy.y += offset[1];
            copy.clear_saved();
            let mut flat = copy.flat_json(width);
            if let Some(obj) = flat.as_object_mut() {
                match &new_group {
                    Some(g) => {
                        obj.insert("groupId".into(), json!(g));
                        if let Some(k) = source.group_kind() {
                            obj.insert("groupKind".into(), json!(k));
                        } else {
                            obj.remove("groupKind");
                        }
                    }
                    None => {
                        obj.remove("groupId");
                        obj.remove("groupKind");
                    }
                }
            }
            copy.data = Arc::new(flat);
            copies.insert(source.id.clone(), id.clone());
            ordered.push((source.id.clone(), id));
            block.push(copy);
        }
        if let Some(top) = sources.last() {
            blocks.insert(top.id.clone(), block);
        }
    }
    let copied_ids: HashSet<&str> = copies.values().map(String::as_str).collect();
    let mut next_layers = Vec::with_capacity(deck.layers.len() + ordered.len());
    for layer in std::mem::take(&mut deck.layers) {
        let block = blocks.remove(&layer.id);
        next_layers.push(layer);
        if let Some(block) = block {
            next_layers.extend(block);
        }
    }
    for l in &mut next_layers {
        if !copied_ids.contains(l.id.as_str()) {
            continue;
        }
        if let Some(target) = l.target().map(str::to_owned) {
            if let Some(new_target) = copies.get(&target) {
                if let Some(seam) = &mut l.seam
                    && let Some(obj) = Arc::make_mut(seam).as_object_mut()
                {
                    obj.insert("targetLayerID".into(), json!(new_target));
                    obj.remove("analysis");
                }
                if let Some(obj) = Arc::make_mut(&mut l.data)
                    .get_mut("seamBlend")
                    .and_then(Value::as_object_mut)
                {
                    obj.insert("targetLayerID".into(), json!(new_target));
                    obj.remove("analysis");
                }
            } else {
                l.seam = None;
                if let Some(obj) = Arc::make_mut(&mut l.data).as_object_mut() {
                    obj.remove("seamBlend");
                }
            }
        }
        l.refresh_plain();
    }
    deck.layers = next_layers;
    ordered
}

/// Duplicates one layer 24 px down and right, directly above the source. A lone copy drops any
/// seam blend (whose partner isn't copied with it) and group membership.
pub fn duplicate_layer(deck: &mut Deck, index: usize) -> Option<String> {
    let mut copy = deck.layers.get(index)?.clone();
    let id = uid();
    copy.id = id.clone();
    if !copy.name.ends_with(" copy") {
        copy.name.push_str(" copy");
    }
    copy.x += 24.;
    copy.y += 24.;
    copy.seam = None;
    copy.clear_saved();
    let mut flat = copy.flat_json(deck.w as f32);
    if let Some(obj) = flat.as_object_mut() {
        obj.remove("seamBlend");
        obj.remove("groupId");
        obj.remove("groupKind");
    }
    copy.data = Arc::new(flat);
    copy.refresh_plain();
    deck.layers.insert(index + 1, copy);
    Some(id)
}

#[cfg(test)]
pub fn toggle_lock(deck: &mut Deck, index: usize) {
    deck.layers[index].locked = !deck.layers[index].locked;
}

#[cfg(test)]
pub fn toggle_hide(deck: &mut Deck, index: usize) {
    deck.layers[index].visible = !deck.layers[index].visible;
}

/// Locks or unlocks all layers in `ids` in one step; mixed selections lock all.
pub fn toggle_lock_layers(deck: &mut Deck, ids: &[String]) -> bool {
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let mut any = false;
    let mut all_locked = true;
    for l in &deck.layers {
        if selected.contains(l.id.as_str()) {
            any = true;
            all_locked &= l.locked;
        }
    }
    if !any {
        return false;
    }
    let next = !all_locked;
    for l in &mut deck.layers {
        if selected.contains(l.id.as_str()) {
            l.locked = next;
        }
    }
    true
}

/// Hides or shows all layers in `ids` in one step; mixed selections show all (matching Mac app).
pub fn toggle_hide_layers(deck: &mut Deck, ids: &[String]) -> bool {
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let mut any = false;
    let mut all_visible = true;
    for l in &deck.layers {
        if selected.contains(l.id.as_str()) {
            any = true;
            all_visible &= l.visible;
        }
    }
    if !any {
        return false;
    }
    let next = !all_visible;
    for l in &mut deck.layers {
        if selected.contains(l.id.as_str()) {
            l.visible = next;
        }
    }
    true
}

pub fn move_layers(deck: &mut Deck, ids: &[String], dx: f32, dy: f32) -> bool {
    if dx.abs() < 1e-6 && dy.abs() < 1e-6 {
        return false;
    }
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let mut changed = false;
    for l in &mut deck.layers {
        if selected.contains(l.id.as_str()) && !l.locked {
            l.x += dx;
            l.y += dy;
            changed = true;
        }
    }
    changed
}

pub fn resize_layers(deck: &mut Deck, ids: &[String], from: [f32; 4], to: [f32; 4]) -> bool {
    if from[2] <= 0. || from[3] <= 0. || to[2] <= 0. || to[3] <= 0. {
        return false;
    }
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let width = deck.w as f32;
    let mut changed = false;
    for l in &mut deck.layers {
        if selected.contains(l.id.as_str()) && !l.locked {
            let scaled = scale_layer(l, from, to, width);
            if !scaled.same(l) {
                *l = scaled;
                changed = true;
            }
        }
    }
    changed
}

pub fn rotate_layers(deck: &mut Deck, ids: &[String], center: [f32; 2], delta_deg: f32) -> bool {
    if delta_deg.abs() < 1e-6 {
        return false;
    }
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let (s, c) = delta_deg.to_radians().sin_cos();
    let mut changed = false;
    for l in &mut deck.layers {
        if selected.contains(l.id.as_str()) && !l.locked {
            let (lx, ly) = (l.x + l.w / 2. - center[0], l.y + l.h / 2. - center[1]);
            let (nx, ny) = (center[0] + lx * c - ly * s, center[1] + lx * s + ly * c);
            l.x = nx - l.w / 2.;
            l.y = ny - l.h / 2.;
            l.angle = (l.angle + delta_deg).rem_euclid(360.);
            changed = true;
        }
    }
    changed
}

pub fn set_opacity_layers(deck: &mut Deck, ids: &[String], opacity: f32) -> bool {
    let opacity = opacity.clamp(0., 1.);
    let selected: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let mut changed = false;
    for l in &mut deck.layers {
        if selected.contains(l.id.as_str()) && (l.opacity - opacity).abs() > 1e-5 {
            l.opacity = opacity;
            changed = true;
        }
    }
    changed
}

/// Computes the arranged slide layer order for `ids` on `slide`, matching `Slide.arrangedLayers`.
fn arranged_slide_indices(
    deck: &Deck,
    slide: usize,
    ids: &[String],
    direction: &str,
) -> Option<Vec<usize>> {
    let expanded = expanded_to_groups(deck, slide, ids);
    if expanded.is_empty() {
        return None;
    }
    let selected: HashSet<&str> = expanded.iter().map(String::as_str).collect();
    let indices: Vec<usize> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(_, l)| l.slide == slide)
        .map(|(i, _)| i)
        .collect();
    let top = indices
        .iter()
        .rposition(|&i| selected.contains(deck.layers[i].id.as_str()))?;
    let block: Vec<usize> = indices
        .iter()
        .copied()
        .filter(|&i| selected.contains(deck.layers[i].id.as_str()))
        .collect();
    let mut remaining: Vec<usize> = indices
        .iter()
        .copied()
        .filter(|&i| !selected.contains(deck.layers[i].id.as_str()))
        .collect();
    let anchor = indices[..top]
        .iter()
        .filter(|&&i| !selected.contains(deck.layers[i].id.as_str()))
        .count();
    let insertion = match direction {
        "front" => remaining.len(),
        "back" => 0,
        "forward" => {
            if anchor >= remaining.len() {
                return None;
            }
            let neighbor_ids = group_member_ids(deck, slide, &deck.layers[remaining[anchor]].id);
            let neighbor: HashSet<&str> = neighbor_ids.iter().map(String::as_str).collect();
            remaining
                .iter()
                .rposition(|&i| neighbor.contains(deck.layers[i].id.as_str()))
                .unwrap_or(anchor)
                + 1
        }
        "backward" => {
            let bottom = indices
                .iter()
                .position(|&i| selected.contains(deck.layers[i].id.as_str()))
                .unwrap_or(top);
            let lower_anchor = indices[..bottom]
                .iter()
                .filter(|&&i| !selected.contains(deck.layers[i].id.as_str()))
                .count();
            if lower_anchor == 0 {
                return None;
            }
            let neighbor_ids =
                group_member_ids(deck, slide, &deck.layers[remaining[lower_anchor - 1]].id);
            let neighbor: HashSet<&str> = neighbor_ids.iter().map(String::as_str).collect();
            remaining
                .iter()
                .position(|&i| neighbor.contains(deck.layers[i].id.as_str()))
                .unwrap_or(lower_anchor - 1)
        }
        _ => return None,
    };
    remaining.splice(insertion..insertion, block);
    (remaining != indices).then_some(remaining)
}

/// Moves one or more layers (expanded to groups) within their slide's paint stack.
pub fn reorder_layers_step(deck: &mut Deck, ids: &[String], direction: &str) -> bool {
    let Some(slide) = action_slide(deck, ids) else {
        return false;
    };
    let Some(next) = arranged_slide_indices(deck, slide, ids, direction) else {
        return false;
    };
    let slots: Vec<usize> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(_, l)| l.slide == slide)
        .map(|(i, _)| i)
        .collect();
    let ordered: Vec<Layer> = next.into_iter().map(|i| deck.layers[i].clone()).collect();
    for (slot, layer) in slots.into_iter().zip(ordered) {
        deck.layers[slot] = layer;
    }
    true
}

/// Moves a layer within its own slide's paint stack. Returns `false` if already at the limit.
#[cfg(test)]
pub fn reorder_layer(deck: &mut Deck, index: usize, direction: &str) -> bool {
    let Some(id) = deck.layers.get(index).map(|l| l.id.clone()) else {
        return false;
    };
    reorder_layers_step(deck, &[id], direction)
}

pub fn rename_layer(deck: &mut Deck, index: usize, name: &str) -> bool {
    let trimmed = name.trim();
    if trimmed.is_empty() || deck.layers[index].name == trimmed {
        return false;
    }
    deck.layers[index].name = trimmed.to_owned();
    true
}

/// Aligns selected units to each other (when 2+ units and `relative_to_slide != Some(true)`)
/// or to their slide rect. Skips locked units. Matches `Slide.alignLayers`.
pub fn align_layers(
    deck: &mut Deck,
    ids: &[String],
    edge: &str,
    relative_to_slide: Option<bool>,
) -> bool {
    let Some(slide) = action_slide(deck, ids) else {
        return false;
    };
    let units = selection_units(deck, slide, ids);
    if units.is_empty() {
        return false;
    }
    let mut union = units[0].bounds;
    for u in &units[1..] {
        let [ax, ay, aw, ah] = union;
        let [bx, by, bw, bh] = u.bounds;
        let (min_x, min_y) = (ax.min(bx), ay.min(by));
        let (max_x, max_y) = ((ax + aw).max(bx + bw), (ay + ah).max(by + bh));
        union = [min_x, min_y, max_x - min_x, max_y - min_y];
    }
    let (sw, sh) = (deck.w as f32, deck.h as f32);
    let slide_rect = [slide as f32 * sw, 0., sw, sh];
    let to_slide = relative_to_slide.unwrap_or(units.len() < 2);
    let target = if to_slide { slide_rect } else { union };
    let mut changed = false;
    for unit in units {
        if unit.locked {
            continue;
        }
        let [bx, by, bw, bh] = unit.bounds;
        let (dx, dy) = match edge {
            "left" => (target[0] - bx, 0.),
            "center" | "centerX" => ((target[0] + target[2] / 2.) - (bx + bw / 2.), 0.),
            "right" => ((target[0] + target[2]) - (bx + bw), 0.),
            "top" => (0., target[1] - by),
            "middle" | "centerY" => (0., (target[1] + target[3] / 2.) - (by + bh / 2.)),
            "bottom" => (0., (target[1] + target[3]) - (by + bh)),
            _ => return false,
        };
        if dx.abs() >= 1e-4 || dy.abs() >= 1e-4 {
            move_layers(deck, &unit.ids, dx, dy);
            changed = true;
        }
    }
    changed
}

/// Aligns a layer's rotated bounds to its own slide. Refused on locked layers.
#[cfg(test)]
pub fn align_layer(deck: &mut Deck, index: usize, edge: &str) -> bool {
    let Some(id) = deck.layers.get(index).map(|l| l.id.clone()) else {
        return false;
    };
    align_layers(deck, &[id], edge, Some(true))
}

/// Spaces 3+ selection units evenly along `"horizontal"` or `"vertical"`, matching
/// `Slide.distributeLayers`.
pub fn distribute_layers(deck: &mut Deck, ids: &[String], axis: &str) -> bool {
    let horizontal = match axis {
        "horizontal" => true,
        "vertical" => false,
        _ => return false,
    };
    let Some(slide) = action_slide(deck, ids) else {
        return false;
    };
    let mut units = selection_units(deck, slide, ids);
    if units.len() < 3 {
        return false;
    }
    let min_of = |u: &SelectionUnit| if horizontal { u.bounds[0] } else { u.bounds[1] };
    let size_of = |u: &SelectionUnit| if horizontal { u.bounds[2] } else { u.bounds[3] };
    let center_of = |u: &SelectionUnit| min_of(u) + size_of(u) / 2.;
    units.sort_by(|a, b| {
        let (ma, mb) = (min_of(a), min_of(b));
        if (ma - mb).abs() < 1e-6 {
            center_of(a).total_cmp(&center_of(b))
        } else {
            ma.total_cmp(&mb)
        }
    });
    let first = &units[0];
    let last = &units[units.len() - 1];
    let span = min_of(last) + size_of(last) - min_of(first);
    let total_size: f32 = units.iter().map(size_of).sum();
    let gap = (span - total_size) / (units.len() - 1) as f32;
    let mut cursor = min_of(first) + size_of(first) + gap;
    let mut changed = false;
    for unit in &units[1..units.len() - 1] {
        if !unit.locked {
            let delta = cursor - min_of(unit);
            if delta.abs() >= 1e-4 {
                let (dx, dy) = if horizontal { (delta, 0.) } else { (0., delta) };
                move_layers(deck, &unit.ids, dx, dy);
                changed = true;
            }
        }
        cursor += size_of(unit) + gap;
    }
    changed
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

/// Replaces a photo layer's media following `PhotoFrames.setPhoto` and `PhotoFrames.updateBlends`:
/// geometry, locking and frame effects stay; crop resets; ordinary joins clear while blend-group
/// joins keep their settings and drop the stale analysis.
pub fn replace_photo(deck: &mut Deck, index: usize, media: &Media) -> bool {
    if !deck.layers[index].kind.media() {
        return false;
    }
    let replaced_id = deck.layers[index].id.clone();
    {
        let l = &mut deck.layers[index];
        l.path = media.path.clone();
        l.kind = if media.video {
            Kind::Video
        } else {
            Kind::Image
        };
        l.crop = 1.;
        l.offset = [0.; 2];
        let blend_group = l.data["groupKind"] == "blend";
        if !l.data.is_object() {
            l.data = Arc::new(json!({}));
        }
        if let Some(obj) = Arc::make_mut(&mut l.data).as_object_mut() {
            obj.insert("assetId".into(), json!(media.id));
            obj.insert("cropScale".into(), json!(1.0));
            obj.insert("cropOffsetX".into(), json!(0.0));
            obj.insert("cropOffsetY".into(), json!(0.0));
            obj.remove("trim");
            if !blend_group {
                obj.remove("seamBlend");
            }
        }
        if blend_group {
            clear_seam_analysis(&mut l.seam, &mut l.data);
        } else {
            l.seam = None;
        }
        l.refresh_plain();
    }
    for l in &mut deck.layers {
        if l.id != replaced_id && l.target() == Some(replaced_id.as_str()) {
            if l.data["groupKind"] == "blend" {
                clear_seam_analysis(&mut l.seam, &mut l.data);
            } else {
                l.seam = None;
            }
        }
    }
    true
}

/// Sets or clears a video layer's trim. Returns `false` if refused or unchanged.
/// Matches `EditorController.trimVideo`.
pub fn trim_video(deck: &mut Deck, id: &str, trim: Option<VideoTrim>) -> bool {
    let Some(i) = deck.layers.iter().position(|l| l.id == id) else {
        return false;
    };
    if !deck.can_trim(&deck.layers[i]) {
        return false;
    }
    let duration = deck.media_of(&deck.layers[i]).map_or(0., |m| m.duration);
    let next = VideoTrim::normalize(trim, duration);
    if deck.layers[i].trim() == next
        && (next.is_some() || deck.layers[i].data.get("trim").is_none())
    {
        return false;
    }
    let layer = &mut deck.layers[i];
    if !layer.data.is_object() {
        layer.data = Arc::new(json!({}));
    }
    if let Some(obj) = Arc::make_mut(&mut layer.data).as_object_mut() {
        match next {
            Some(t) => {
                obj.insert("trim".into(), t.to_json());
            }
            None => {
                obj.remove("trim");
            }
        }
    }
    true
}

/// Mirrors `EditorController.useAsset`: replaces the selected photo, duplicates it when it
/// already shows that media, otherwise adds a new photo on `active`.
pub fn place_media(
    deck: &mut Deck,
    active: usize,
    selected: Option<&str>,
    media_id: &str,
) -> Option<String> {
    let media = deck.media.iter().find(|m| m.id == media_id)?.clone();
    if let Some(id) = selected
        && let Some(i) = deck.layers.iter().position(|l| l.id == id)
        && deck.layers[i].kind.media()
    {
        let same = deck.layers[i].asset_id() == Some(media.id.as_str())
            || (deck.layers[i].asset_id().is_none()
                && !media.path.as_os_str().is_empty()
                && deck.layers[i].path == media.path);
        if same {
            return duplicate_layer(deck, i);
        }
        replace_photo(deck, i, &media);
        return Some(deck.layers[i].id.clone());
    }
    let layer = Layer::from_media(&media, active, deck.w as f32, deck.h as f32);
    Some(insert_on_slide(deck, layer))
}

pub fn set_background(deck: &mut Deck, slide: usize, bg: &Value) -> bool {
    let valid = bg.is_object()
        && matches!(
            bg["kind"].as_str(),
            Some("solid" | "gradient" | "image" | "transparent")
        );
    if !valid || slide >= deck.slides.len() || *deck.slides[slide].background == *bg {
        return false;
    }
    deck.slides[slide].set_background(bg.clone());
    true
}

pub fn apply_background_all(deck: &mut Deck, from: usize) -> bool {
    let Some(bg) = deck.slides.get(from).map(|s| (*s.background).clone()) else {
        return false;
    };
    if deck.slides.iter().all(|s| *s.background == bg) {
        return false;
    }
    for s in &mut deck.slides {
        s.set_background(bg.clone());
    }
    true
}

/// Edits of every kind on the first slide without video and the one after it, so a check can compare them with the Mac app.
pub fn sample(deck: &mut Deck) {
    let count = deck.slides.len();
    let at = (0..count).find(|i| !deck.request(*i).animated).unwrap_or(0);
    let values = json!({
        "text": "Open-SCRL\ncheck", "strokeWidth": 4., "shadow": {"color": "#000000", "opacity": 0.4, "blur": 24., "offsetX": 0., "offsetY": 12.},
        "highlight": {"style": "lines", "color": "#ffffff", "padding": 20., "radius": 12.},
    });
    let text = make_text(deck, at, values.as_object());
    insert_on_slide(deck, text);
    let gradient = json!({"kind": "gradient", "from": "#fde68a", "to": "#fb7185", "angle": 135., "type": "linear",
        "stops": [{"offset": 0., "color": "#fde68a"}, {"offset": 1., "color": "#fb7185"}]});
    set_background(deck, at, &gradient);
    let shape = make_shape(deck, (at + 1).min(count - 1), "ellipse", None).expect("a known shape");
    insert_on_slide(deck, shape);
    if let Some(i) = deck
        .layers
        .iter()
        .position(|l| l.slide == at && l.kind == Kind::Image)
    {
        duplicate_layer(deck, i);
        let style =
            json!({"mask": "rect", "cornerRadius": 40., "strokeWidth": 12., "stroke": "#ffffff"});
        apply_style(deck, i + 1, style.as_object().expect("an object"));
    }
    // Also trim one video clip so edited-copy checks and exports cover trimmed video.
    if let Some((id, dur)) = deck
        .layers
        .iter()
        .find(|l| l.visible && deck.can_trim(l))
        .and_then(|l| {
            let d = deck.media_of(l)?.duration;
            (d >= 2.0).then(|| (l.id.clone(), d))
        })
    {
        let start = (dur * 0.35).clamp(0.5, (dur - 1.0).max(0.5));
        let end = (start + 3.2).min(dur - 0.1).max(start + 0.5);
        let trim = VideoTrim {
            start: (start * 10.).round() / 10.,
            end: (end * 10.).round() / 10.,
        };
        trim_video(deck, &id, Some(trim));
    }
    // A copied slide keeps its blends and groups apart from the first.
    let order: Vec<_> = (0..deck.slides.len()).map(Some).chain([Some(at)]).collect();
    deck.arrange(&order);
}

impl Studio {
    fn target_layer(&self, c: &Value) -> Option<usize> {
        let id = c["layer"].as_str().or(self.selected.as_deref())?;
        self.deck.layers.iter().position(|l| l.id == id)
    }

    fn target_ids(&self, c: &Value) -> Vec<String> {
        if let Some(arr) = c["layers"].as_array() {
            let ids: Vec<String> = arr
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect();
            if !ids.is_empty() {
                return ids;
            }
        }
        if let Some(id) = c["layer"].as_str() {
            return vec![id.to_owned()];
        }
        self.selection.clone()
    }

    pub(crate) fn commit_merged(&mut self, before: Deck, key: String) {
        if self.typing.is_some() {
            // It is part of the step that typing makes when it ends.
            return self.remember(before);
        }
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

    pub(crate) fn style(&mut self, c: &Value) {
        let (Some(i), Some(values)) = (self.target_layer(c), c["values"].as_object()) else {
            return;
        };
        let before = self.deck.clone();
        let Some(keys) = apply_style(&mut self.deck, i, values) else {
            return;
        };
        let key = format!("style:{}:{}", self.deck.layers[i].id, keys.join(","));
        self.commit_merged(before, key);
    }

    pub(crate) fn add_shape(&mut self, c: &Value) {
        let preset = c["value"].as_str().unwrap_or("rect");
        let Some(layer) = make_shape(&self.deck, self.active, preset, c["values"].as_object())
        else {
            return;
        };
        self.remember(self.deck.clone());
        let id = insert_on_slide(&mut self.deck, layer);
        self.select_one(Some(id));
    }

    pub(crate) fn duplicate(&mut self, c: &Value) {
        let ids = self.target_ids(c);
        if ids.is_empty() {
            return;
        }
        let primary = self.selected.clone();
        let before = self.deck.clone();
        let pairs = duplicate_layers(&mut self.deck, &ids, [24., 24.]);
        if !pairs.is_empty() {
            self.remember(before);
            let mapped_primary = primary
                .as_deref()
                .and_then(|p| pairs.iter().find(|(s, _)| s == p).map(|(_, d)| d.as_str()));
            let copies: Vec<String> = pairs.iter().map(|(_, d)| d.clone()).collect();
            self.select_layers(copies, mapped_primary);
        }
    }

    pub(crate) fn toggle_lock(&mut self, c: &Value) {
        let ids = self.target_ids(c);
        if ids.is_empty() {
            return;
        }
        let before = self.deck.clone();
        if toggle_lock_layers(&mut self.deck, &ids) {
            self.remember(before);
        }
    }

    pub(crate) fn toggle_hide(&mut self, c: &Value) {
        let ids = self.target_ids(c);
        if ids.is_empty() {
            return;
        }
        let before = self.deck.clone();
        if toggle_hide_layers(&mut self.deck, &ids) {
            self.remember(before);
        }
    }

    pub(crate) fn order(&mut self, c: &Value) {
        let ids = self.target_ids(c);
        let Some(dir) = c["value"].as_str() else {
            return;
        };
        if ids.is_empty() {
            return;
        }
        let before = self.deck.clone();
        if reorder_layers_step(&mut self.deck, &ids, dir) {
            self.remember(before);
        }
    }

    pub(crate) fn rename(&mut self, c: &Value) {
        let (Some(i), Some(name)) = (self.target_layer(c), c["value"].as_str()) else {
            return;
        };
        let before = self.deck.clone();
        if rename_layer(&mut self.deck, i, name) {
            self.remember(before);
        }
    }

    pub(crate) fn align(&mut self, c: &Value) {
        let ids = self.target_ids(c);
        let Some(edge) = c["value"].as_str() else {
            return;
        };
        if ids.is_empty() {
            return;
        }
        let to_slide = c["toSlide"].as_bool();
        let before = self.deck.clone();
        if align_layers(&mut self.deck, &ids, edge, to_slide) {
            self.remember(before);
        }
    }

    pub(crate) fn distribute(&mut self, c: &Value) {
        let ids = self.target_ids(c);
        let Some(axis) = c["value"].as_str() else {
            return;
        };
        if ids.is_empty() {
            return;
        }
        let before = self.deck.clone();
        if distribute_layers(&mut self.deck, &ids, axis) {
            self.remember(before);
        }
    }

    pub(crate) fn move_selection(&mut self, dx: f32, dy: f32, merge_key: &str) {
        if self.selection.is_empty() || !dx.is_finite() || !dy.is_finite() {
            return;
        }
        let before = self.deck.clone();
        if move_layers(&mut self.deck, &self.selection, dx, dy) {
            self.commit_merged(before, merge_key.to_owned());
        }
    }

    pub(crate) fn resize_selection(&mut self, c: &Value) {
        let Some(slide) = action_slide(&self.deck, &self.selection) else {
            return;
        };
        let rect_of = |v: &Value| -> Option<[f32; 4]> {
            let a = v.as_array()?;
            if a.len() != 4 {
                return None;
            }
            let r = [
                a[0].as_f64()? as f32,
                a[1].as_f64()? as f32,
                a[2].as_f64()? as f32,
                a[3].as_f64()? as f32,
            ];
            r.iter().all(|v| v.is_finite()).then_some(r)
        };
        let (Some(mut from), Some(mut to)) = (rect_of(&c["from"]), rect_of(&c["to"])) else {
            return;
        };
        let offset = slide as f32 * self.deck.w as f32;
        from[0] += offset;
        to[0] += offset;
        let before = self.deck.clone();
        if resize_layers(&mut self.deck, &self.selection, from, to) {
            self.commit_merged(before, "selection-size".to_owned());
        }
    }

    pub(crate) fn opacity_selection(&mut self, value: f32) {
        if self.selection.is_empty() || !value.is_finite() {
            return;
        }
        let before = self.deck.clone();
        if set_opacity_layers(&mut self.deck, &self.selection, value) {
            self.commit_merged(before, "selection-opacity".to_owned());
        }
    }

    pub(crate) fn rotate_selection(&mut self, delta: f32) {
        if self.selection.is_empty() {
            return;
        }
        if self.selection.len() == 1 {
            return self.edit(|l| l.angle = (l.angle + delta).rem_euclid(360.));
        }
        let selected: HashSet<&str> = self.selection.iter().map(String::as_str).collect();
        let Some(bounds) = union_bounds(
            self.deck
                .layers
                .iter()
                .filter(|l| selected.contains(l.id.as_str())),
        ) else {
            return;
        };
        let center = [bounds[0] + bounds[2] / 2., bounds[1] + bounds[3] / 2.];
        let before = self.deck.clone();
        if rotate_layers(&mut self.deck, &self.selection, center, delta) {
            self.remember(before);
        }
    }

    pub(crate) fn group_selection(&mut self) {
        if !can_group_now(&self.deck, &self.selection) {
            return;
        }
        let primary = self.selected.clone();
        let before = self.deck.clone();
        let members = group_layers(&mut self.deck, &self.selection);
        if members.len() >= 2 {
            self.remember(before);
            self.select_layers(members, primary.as_deref());
        }
    }

    pub(crate) fn ungroup_selection(&mut self) {
        if self.selection.is_empty() {
            return;
        }
        let before = self.deck.clone();
        if ungroup_layers(&mut self.deck, &self.selection) {
            self.remember(before);
        }
    }

    pub(crate) fn ungroup_member_cmd(&mut self, c: &Value) {
        let Some(id) = c["layer"]
            .as_str()
            .or(self.selected.as_deref())
            .map(str::to_owned)
        else {
            return;
        };
        let before = self.deck.clone();
        if ungroup_member(&mut self.deck, &id) {
            self.remember(before);
            self.select_one(Some(id));
        }
    }

    pub(crate) fn place_asset(&mut self, id: &str) {
        let before = self.deck.clone();
        let single = (self.selection.len() == 1)
            .then_some(self.selected.as_deref())
            .flatten();
        if let Some(selected) = place_media(&mut self.deck, self.active, single, id) {
            self.remember(before);
            self.select_one(Some(selected));
        }
    }

    pub(crate) fn background(&mut self, c: &Value) {
        // A drag in the panel goes on with its slide, even when another one becomes active.
        let slide = match c["slide"].as_str() {
            Some(id) => self.deck.slides.iter().position(|s| s.id == id),
            None => Some(self.active),
        };
        let Some(slide) = slide else { return };
        let before = self.deck.clone();
        if set_background(&mut self.deck, slide, &c["value"]) {
            // Dragging a slider or a color is one step, and picking another kind is its own.
            let kind = c["value"]["kind"].as_str().unwrap_or_default();
            let key = format!("background:{}:{kind}", self.deck.slides[slide].id);
            self.commit_merged(before, key);
        }
    }

    pub(crate) fn background_all(&mut self) {
        let before = self.deck.clone();
        if apply_background_all(&mut self.deck, self.active) {
            self.remember(before);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn sample_deck() -> Deck {
        let mut deck = Deck::new();
        deck.media = Arc::new(vec![
            Media {
                id: "m1".into(),
                name: "one.png".into(),
                path: PathBuf::from("/tmp/one.png"),
                video: false,
                size: [800., 600.],
                duration: 0.,
                ..Media::default()
            },
            Media {
                id: "m2".into(),
                name: "two.mov".into(),
                path: PathBuf::from("/tmp/two.mov"),
                video: true,
                size: [1080., 1920.],
                duration: 4.,
                ..Media::default()
            },
        ]);
        deck
    }

    #[test]
    fn a_new_format_keeps_layers_where_they_are_on_their_slide() {
        let mut deck = sample_deck();
        for slide in [0, 1] {
            let mut l = make_shape(&deck, slide, "rect", None).unwrap();
            l.x = slide as f32 * 1080. + 100.;
            insert_on_slide(&mut deck, l);
        }
        let to = |name: &str, w, h| crate::scene::Format {
            name: name.into(),
            w,
            h,
        };
        assert!(deck.set_format(to("IG Landscape", 1080, 566)));
        assert!(deck.set_format(to("Wide", 1920, 1080)));
        assert_eq!((deck.w, deck.h), (1920, 1080));
        assert_eq!(deck.layers[0].x, 100.);
        assert_eq!(deck.layers[1].x, 1920. + 100.);
        assert!(!deck.set_format(to("Wide", 1920, 1080)));
        assert!(!deck.set_format(to("Broken", 0, 1080)));
    }

    #[test]
    fn style_updates_json_ignores_protected_keys_and_refuses_locked() {
        let mut deck = sample_deck();
        let photo = Layer::from_media(&deck.media[0], 0, deck.w as f32, deck.h as f32);
        insert_on_slide(&mut deck, photo);
        assert!(deck.layers[0].simple());

        // Protected keys must be ignored and produce no edit.
        let ignored = json!({
            "id": "hack", "kind": "text", "x": 999, "y": 999, "width": 5, "height": 5,
            "rotation": 45, "opacity": 0.2, "seamBlend": {"edge": "left"}, "assetId": "m2",
            "cropScale": 3, "cropOffsetX": 0.5, "cropOffsetY": -0.5,
        });
        assert!(apply_style(&mut deck, 0, ignored.as_object().unwrap()).is_none());
        assert_eq!(deck.layers[0].asset_id(), Some("m1"));

        // Setting mask / cornerRadius flips plain off; removing with null restores plain.
        let edit = json!({"mask": "ellipse", "shadow": {"color": "#000000", "opacity": 0.5, "blur": 12, "offsetX": 0, "offsetY": 6}});
        let keys = apply_style(&mut deck, 0, edit.as_object().unwrap()).unwrap();
        assert_eq!(keys, ["mask", "shadow"]);
        assert!(!deck.layers[0].plain && !deck.layers[0].simple());

        let clear = json!({"mask": "rect", "shadow": null});
        assert!(apply_style(&mut deck, 0, clear.as_object().unwrap()).is_some());
        assert!(deck.layers[0].plain && deck.layers[0].simple());

        // Locked layer refuses style edits.
        toggle_lock(&mut deck, 0);
        let blocked = json!({"cornerRadius": 20});
        assert!(apply_style(&mut deck, 0, blocked.as_object().unwrap()).is_none());
        assert_eq!(deck.layers[0].data["cornerRadius"], json!(0.0));
    }

    #[test]
    fn add_text_and_shape_presets_match_mac_defaults() {
        let deck = sample_deck();
        let text = make_text(&deck, 1, None);
        assert_eq!(text.kind, Kind::Text);
        assert_eq!(text.name, "Text");
        assert_eq!(text.slide, 1);
        assert_eq!(text.data["text"], json!(""));
        assert_eq!(text.data["fontFamily"], json!("system-ui"));
        assert_eq!(text.data["fontSize"], json!(96.0));
        assert_eq!(text.data["fontWeight"], json!(700));
        assert_eq!(text.data["align"], json!("center"));
        assert!(text.w < 1080. * 0.9);
        assert!(((text.x - 1080.) - (1080. - text.w) / 2.).abs() < 0.01);

        let custom =
            json!({"name": "Headline", "text": "BIG", "fontSize": 200.0, "fontWeight": 800});
        let headline = make_text(&deck, 0, custom.as_object());
        assert_eq!(headline.name, "Headline");
        assert_eq!(headline.data["text"], json!("BIG"));
        assert_eq!(headline.data["fontSize"], json!(200.0));

        let rect = make_shape(&deck, 0, "rect", None).unwrap();
        assert_eq!(rect.name, "Rectangle");
        assert_eq!(rect.data["shape"], json!("rect"));
        assert_eq!(rect.data["fill"], json!("#7c5cff"));
        assert_eq!(rect.data["cornerRadius"], json!(24.0));
        assert!((rect.w - 1080. * 0.4).abs() < 0.01 && (rect.h - 1350. * 0.3).abs() < 0.01);

        let ellipse = make_shape(&deck, 0, "ellipse", None).unwrap();
        assert_eq!(ellipse.name, "Ellipse");
        assert_eq!(ellipse.data["shape"], json!("ellipse"));
        assert_eq!(ellipse.data["cornerRadius"], json!(0.0));

        let banner = make_shape(&deck, 0, "Banner", None).unwrap();
        assert_eq!(banner.data["fill"], json!("#111827"));
        assert!((banner.w - 1080.).abs() < 0.01);
        assert!(make_shape(&deck, 0, "unknown", None).is_none());
    }

    #[test]
    fn existing_blends_become_a_group_and_separate() {
        let mut deck = sample_deck();
        let mut add = |target: Option<&str>| {
            let mut l = Layer::from_media(&deck.media[0], 0, deck.w as f32, deck.h as f32);
            l.seam = target.map(|t| Arc::new(json!({"targetLayerID": t, "edge": "left"})));
            insert_on_slide(&mut deck, l)
        };
        let a = add(None);
        let b = add(Some(&a));
        let c = add(Some(&b));
        let alone = add(None);
        assert!(group_existing_blend(&mut deck, &alone).is_none());

        let before = deck.clone();
        let members = group_existing_blend(&mut deck, &a).unwrap();
        assert_eq!(members, [a.clone(), b.clone(), c.clone()]);
        let order = |d: &Deck| d.layers.iter().map(|l| l.id.clone()).collect::<Vec<_>>();
        assert_eq!(order(&before), order(&deck));
        for l in &deck.layers[..3] {
            assert_eq!(l.group_id(), deck.layers[0].group_id());
            assert_eq!(l.group_kind(), Some("blend"));
        }
        assert_eq!(deck.layers[1].target(), Some(a.as_str()));
        // Already a group, so picking it again changes nothing.
        assert!(group_existing_blend(&mut deck, &b).is_none());

        assert!(separate_blend(&mut deck, &members));
        assert!(
            deck.layers
                .iter()
                .all(|l| l.seam.is_none() && l.group_id().is_none())
        );

        // Artwork between the photos keeps them apart, because grouping would restack them.
        let mut split = before;
        split.layers.swap(2, 3);
        assert!(group_existing_blend(&mut split, &a).is_none());
    }

    #[test]
    fn duplicate_offsets_appends_copy_and_drops_lone_blend() {
        let mut deck = sample_deck();
        let a = Layer::from_media(&deck.media[0], 0, deck.w as f32, deck.h as f32);
        let a_id = insert_on_slide(&mut deck, a);
        let mut b = Layer::from_media(&deck.media[0], 0, deck.w as f32, deck.h as f32);
        b.name = "Hero".into();
        b.seam = Some(Arc::new(
            json!({"version": 2, "targetLayerID": a_id, "edge": "left"}),
        ));
        if let Some(obj) = Arc::make_mut(&mut b.data).as_object_mut() {
            obj.insert("groupId".into(), json!("g1"));
            obj.insert("groupKind".into(), json!("blend"));
        }
        let (bx, by) = (b.x, b.y);
        insert_on_slide(&mut deck, b);

        let copy_id = duplicate_layer(&mut deck, 1).unwrap();
        assert_eq!(deck.layers.len(), 3);
        let copy = &deck.layers[2];
        assert_eq!(copy.id, copy_id);
        assert_eq!(copy.name, "Hero copy");
        assert_eq!((copy.x, copy.y), (bx + 24., by + 24.));
        assert!(copy.seam.is_none());
        assert!(copy.data.get("seamBlend").is_none());
        assert!(copy.data.get("groupId").is_none());
        assert!(copy.data.get("groupKind").is_none());

        // Duplicating a copy does not double " copy".
        let copy2_id = duplicate_layer(&mut deck, 2).unwrap();
        let copy2 = deck.layers.iter().find(|l| l.id == copy2_id).unwrap();
        assert_eq!(copy2.name, "Hero copy");
    }

    #[test]
    fn order_moves_layers_within_their_own_slide() {
        let mut deck = sample_deck();
        for (slide, id) in [(0, "a"), (0, "b"), (0, "c"), (1, "d")] {
            let mut l = make_shape(&deck, slide, "rect", None).unwrap();
            l.id = id.into();
            insert_on_slide(&mut deck, l);
        }
        fn ids(d: &Deck) -> Vec<&str> {
            d.layers.iter().map(|l| l.id.as_str()).collect()
        }
        assert_eq!(ids(&deck), ["a", "b", "c", "d"]);

        assert!(reorder_layer(&mut deck, 0, "forward"));
        assert_eq!(ids(&deck), ["b", "a", "c", "d"]);
        assert!(reorder_layer(&mut deck, 0, "front"));
        assert_eq!(ids(&deck), ["a", "c", "b", "d"]);
        assert!(!reorder_layer(&mut deck, 2, "forward"));
        assert!(!reorder_layer(&mut deck, 2, "front"));
        assert!(reorder_layer(&mut deck, 2, "back"));
        assert_eq!(ids(&deck), ["b", "a", "c", "d"]);
        assert!(reorder_layer(&mut deck, 1, "backward"));
        assert_eq!(ids(&deck), ["a", "b", "c", "d"]);
        assert!(!reorder_layer(&mut deck, 0, "backward"));
    }

    #[test]
    fn align_uses_rotated_bounds_and_refuses_locked() {
        let mut deck = sample_deck();
        let mut l = make_shape(&deck, 1, "rect", None).unwrap();
        (l.x, l.y, l.w, l.h, l.angle) = (1080. + 200., 300., 200., 100., 90.);
        insert_on_slide(&mut deck, l);

        // Rotated 90°: bounding width is 100, height is 200.
        assert!(align_layer(&mut deck, 0, "left"));
        assert!((deck.layers[0].bounds()[0] - 1080.).abs() < 0.01);
        assert!(align_layer(&mut deck, 0, "right"));
        let b = deck.layers[0].bounds();
        assert!((b[0] + b[2] - 2160.).abs() < 0.01);
        assert!(align_layer(&mut deck, 0, "center"));
        let b = deck.layers[0].bounds();
        assert!((b[0] + b[2] / 2. - (1080. + 540.)).abs() < 0.01);
        assert!(align_layer(&mut deck, 0, "top"));
        assert!(deck.layers[0].bounds()[1].abs() < 0.01);
        assert!(align_layer(&mut deck, 0, "middle"));
        let b = deck.layers[0].bounds();
        assert!((b[1] + b[3] / 2. - 675.).abs() < 0.01);
        assert!(align_layer(&mut deck, 0, "bottom"));
        let b = deck.layers[0].bounds();
        assert!((b[1] + b[3] - 1350.).abs() < 0.01);

        // Locked layer refuses alignment, allows hide/rename/lock.
        toggle_lock(&mut deck, 0);
        assert!(!align_layer(&mut deck, 0, "top"));
        toggle_hide(&mut deck, 0);
        assert!(!deck.layers[0].visible);
        assert!(rename_layer(&mut deck, 0, "  Framed  "));
        assert_eq!(deck.layers[0].name, "Framed");
        assert!(!rename_layer(&mut deck, 0, "   "));
    }

    #[test]
    fn place_replaces_duplicates_or_adds_and_follows_photo_frame_rules() {
        let mut deck = sample_deck();
        // No selection -> adds photo.
        let id1 = place_media(&mut deck, 0, None, "m1").unwrap();
        assert_eq!(deck.layers.len(), 1);
        assert_eq!(deck.layers[0].asset_id(), Some("m1"));

        // Selected photo already shows m1 -> duplicates it.
        let id2 = place_media(&mut deck, 0, Some(&id1), "m1").unwrap();
        assert_ne!(id2, id1);
        assert_eq!(deck.layers.len(), 2);

        // Add blend + crop + lock to layer 1, then replace with m2 (ordinary frame).
        {
            let l = &mut deck.layers[1];
            l.locked = true;
            l.crop = 2.5;
            l.offset = [0.2, -0.3];
            l.seam = Some(Arc::new(
                json!({"version": 2, "targetLayerID": id1, "edge": "left", "analysis": {"ok": true}}),
            ));
        }
        let geom = (
            deck.layers[1].x,
            deck.layers[1].y,
            deck.layers[1].w,
            deck.layers[1].h,
        );
        let res = place_media(&mut deck, 0, Some(&id2), "m2").unwrap();
        assert_eq!(res, id2);
        let l = &deck.layers[1];
        assert_eq!(l.asset_id(), Some("m2"));
        assert_eq!(l.kind, Kind::Video);
        assert!(l.locked);
        assert_eq!((l.x, l.y, l.w, l.h), geom);
        assert_eq!((l.crop, l.offset), (1., [0., 0.]));
        assert!(l.seam.is_none());

        // Blend group member keeps its join but drops stale analysis.
        {
            let l = &mut deck.layers[1];
            Arc::make_mut(&mut l.data)["groupKind"] = json!("blend");
            l.seam = Some(Arc::new(
                json!({"version": 2, "targetLayerID": id1, "edge": "left", "analysis": {"score": 1}}),
            ));
        }
        place_media(&mut deck, 0, Some(&id2), "m1").unwrap();
        let seam = deck.layers[1].seam.as_ref().unwrap();
        assert_eq!(seam["targetLayerID"], json!(id1));
        assert!(seam.get("analysis").is_none());

        // Non-media selection (text) -> adds a new photo rather than replacing text.
        let text = make_text(&deck, 0, None);
        let text_id = insert_on_slide(&mut deck, text);
        let id3 = place_media(&mut deck, 0, Some(&text_id), "m1").unwrap();
        assert_ne!(id3, text_id);
        assert_eq!(deck.layers.len(), 4);
    }

    #[test]
    fn background_and_background_all_update_slides() {
        let mut deck = sample_deck();
        let bg = json!({"kind": "solid", "color": "#112233"});
        assert!(set_background(&mut deck, 1, &bg));
        assert!(!set_background(&mut deck, 1, &bg));
        assert_eq!(deck.slides[1].color, 0x112233);
        assert!(apply_background_all(&mut deck, 1));
        assert!(!apply_background_all(&mut deck, 1));
        assert!(deck.slides.iter().all(|s| *s.background == bg));
        assert!(!set_background(&mut deck, 0, &json!({"kind": "bogus"})));
    }

    #[test]
    fn multi_layer_align_distribute_duplicate_delete_reorder_lock_hide_scale_rotate() {
        let mut deck = sample_deck();
        let mut a = make_shape(&deck, 0, "rect", None).unwrap();
        (a.id, a.x, a.y, a.w, a.h) = ("a".into(), 100., 100., 100., 100.);
        let mut b = make_shape(&deck, 0, "rect", None).unwrap();
        (b.id, b.x, b.y, b.w, b.h) = ("b".into(), 260., 150., 100., 100.);
        let mut c = make_shape(&deck, 0, "rect", None).unwrap();
        (c.id, c.x, c.y, c.w, c.h) = ("c".into(), 600., 220., 100., 100.);
        for l in [a, b, c] {
            insert_on_slide(&mut deck, l);
        }
        let ids: Vec<String> = ["a", "b", "c"].into_iter().map(str::to_owned).collect();

        // Distribute horizontally: first at 100..200, last at 600..700 -> span 600, total 300 -> gap 150 -> b at 350.
        assert!(distribute_layers(&mut deck, &ids, "horizontal"));
        assert!((deck.layers[1].x - 350.).abs() < 0.01);
        assert!((deck.layers[0].x - 100.).abs() < 0.01);
        assert!((deck.layers[2].x - 600.).abs() < 0.01);

        // Align to each other (default for 2+ units): top aligns all to min y (100).
        assert!(align_layers(&mut deck, &ids, "top", None));
        assert!(deck.layers.iter().all(|l| (l.y - 100.).abs() < 0.01));

        // Align to slide explicitly: top moves all to y = 0.
        assert!(align_layers(&mut deck, &ids, "top", Some(true)));
        assert!(deck.layers.iter().all(|l| l.y.abs() < 0.01));

        // Lock mixed -> locks all; second toggle -> unlocks all.
        deck.layers[0].locked = true;
        assert!(toggle_lock_layers(&mut deck, &ids));
        assert!(deck.layers.iter().all(|l| l.locked));
        assert!(toggle_lock_layers(&mut deck, &ids));
        assert!(deck.layers.iter().all(|l| !l.locked));

        // Hide all -> hides all; mixed -> shows all.
        assert!(toggle_hide_layers(&mut deck, &ids));
        assert!(deck.layers.iter().all(|l| !l.visible));
        deck.layers[0].visible = true;
        assert!(toggle_hide_layers(&mut deck, &ids));
        assert!(deck.layers.iter().all(|l| l.visible));

        // Reorder noncontiguous block ["a", "c"] to back -> ["a", "c", "b"].
        let ac = vec!["a".into(), "c".into()];
        assert!(reorder_layers_step(&mut deck, &ac, "back"));
        let order: Vec<&str> = deck.layers.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(order, ["a", "c", "b"]);
        assert!(reorder_layers_step(&mut deck, &ac, "forward"));
        let order: Vec<&str> = deck.layers.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(order, ["b", "a", "c"]);

        // Multi-scale doubles box -> doubles layer positions & sizes proportionally.
        let from = union_bounds(deck.layers.iter()).unwrap();
        let to = [from[0], from[1], from[2] * 2., from[3] * 2.];
        assert!(resize_layers(&mut deck, &ids, from, to));
        assert!((deck.layers[0].w - 200.).abs() < 0.01);

        // Multi-rotate around union center rotates all unlocked layers by 90°.
        let bounds = union_bounds(deck.layers.iter()).unwrap();
        let center = [bounds[0] + bounds[2] / 2., bounds[1] + bounds[3] / 2.];
        assert!(rotate_layers(&mut deck, &ids, center, 90.));
        assert!(deck.layers.iter().all(|l| (l.angle - 90.).abs() < 0.01));

        // Duplicate several layers, then delete copies.
        let pairs = duplicate_layers(&mut deck, &ac, [24., 24.]);
        assert_eq!(pairs.len(), 2);
        assert_eq!(deck.layers.len(), 5);
        let copies: Vec<String> = pairs.into_iter().map(|(_, d)| d).collect();
        assert!(delete_layers(&mut deck, &copies));
        assert_eq!(deck.layers.len(), 3);
    }

    #[test]
    fn groups_create_enter_ungroup_and_dissolve_singletons() {
        let mut deck = sample_deck();
        for (id, x) in [("a", 100.), ("b", 250.), ("c", 400.)] {
            let mut l = make_shape(&deck, 0, "rect", None).unwrap();
            (l.id, l.x, l.y) = (id.into(), x, 100.);
            insert_on_slide(&mut deck, l);
        }
        let ac = vec!["a".into(), "c".into()];
        assert!(can_group_now(&deck, &ac));

        // Grouping non-contiguous ["a", "c"] packs them contiguously at the topmost member's slot.
        let members = group_layers(&mut deck, &ac);
        assert_eq!(members, ["a", "c"]);
        let order: Vec<&str> = deck.layers.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(order, ["b", "a", "c"]);
        let gid = deck.layers[1].group_id().unwrap().to_owned();
        assert_eq!(deck.layers[2].group_id(), Some(gid.as_str()));
        assert!(deck.layers[1].group_kind().is_none());
        assert!(!can_group_now(&deck, &members));

        // Selecting a single member reports entered_group_id.
        assert_eq!(entered_group_id(&deck, &["a".into()]), Some(gid.clone()));
        assert_eq!(entered_group_id(&deck, &members), None);

        // Taking one member out of a 2-layer group dissolves the remaining singleton.
        assert!(ungroup_member(&mut deck, "a"));
        assert!(deck.layers.iter().all(|l| l.group_id().is_none()));

        // Re-group all three, then ungroup all at once.
        let all = vec!["b".into(), "a".into(), "c".into()];
        let grouped = group_layers(&mut deck, &all);
        assert_eq!(grouped.len(), 3);
        assert!(ungroup_layers(&mut deck, &["a".into()]));
        assert!(deck.layers.iter().all(|l| l.group_id().is_none()));
    }

    #[test]
    fn keybindings_all_parse() {
        for ks in [
            "t",
            "r",
            "o",
            "cmd-a",
            "cmd-d",
            "cmd-g",
            "cmd-shift-g",
            "cmd-shift-l",
            "cmd-shift-h",
            "cmd-]",
            "cmd-[",
            "alt-cmd-]",
            "alt-cmd-[",
            "cmd-9",
            "cmd-0",
            "alt-cmd-left",
            "alt-cmd-right",
            "cmd-shift-s",
        ] {
            gpui::Keystroke::parse(ks).unwrap_or_else(|e| panic!("bad shortcut {ks}: {e}"));
        }
    }

    #[test]
    fn video_trim_rules_and_lifecycle() {
        use crate::{blends, clipboard, grids, library, save};
        use std::path::PathBuf;

        // ClipRange / VideoTrim clamping and validation rules.
        let cut = VideoTrim {
            start: 5.,
            end: 15.,
        };
        assert_eq!(VideoTrim::resolve(None, 30.), (0., 30.));
        assert_eq!(VideoTrim::resolve(Some(cut), 30.), (5., 15.));
        assert_eq!(
            VideoTrim::resolve(
                Some(VideoTrim {
                    start: 5.,
                    end: 99.
                }),
                30.
            ),
            (5., 30.)
        );
        assert_eq!(
            VideoTrim::resolve(
                Some(VideoTrim {
                    start: 40.,
                    end: 50.
                }),
                30.
            ),
            (0., 30.)
        );
        assert_eq!(
            VideoTrim::resolve(
                Some(VideoTrim {
                    start: 5.,
                    end: 5.02
                }),
                30.
            ),
            (0., 30.)
        );
        assert_eq!(
            VideoTrim::normalize(
                Some(VideoTrim {
                    start: 0.,
                    end: 30.
                }),
                30.
            ),
            None
        );
        assert_eq!(VideoTrim::normalize(Some(cut), 30.), Some(cut));
        assert!(VideoTrim::from_json(&json!({"start": -1, "end": 5})).is_none());
        assert!(VideoTrim::from_json(&json!({"start": 5, "end": 5})).is_none());

        // Fixture with a video, a GIF, and a photo.
        let root = std::env::temp_dir().join(format!("scrl-trim-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let clip_path = root.join("clip.mp4");
        let photo_path = root.join("pic.png");
        let gif_path = root.join("anim.gif");
        std::fs::write(&clip_path, b"fake-mp4-bytes").unwrap();
        image::RgbaImage::from_pixel(16, 16, image::Rgba([20, 40, 60, 255]))
            .save(&photo_path)
            .unwrap();
        std::fs::write(&gif_path, b"GIF89a").unwrap();

        let mut deck = Deck::new();
        let vid = Media {
            id: "v1".into(),
            name: "clip.mp4".into(),
            path: clip_path.clone(),
            video: true,
            size: [1080., 608.],
            duration: 30.,
            mime: "video/mp4".into(),
            ..Media::default()
        };
        let gif = Media {
            id: "g1".into(),
            name: "anim.gif".into(),
            path: gif_path,
            video: true,
            size: [320., 320.],
            duration: 4.,
            mime: "image/gif".into(),
            ..Media::default()
        };
        let pic = Media {
            id: "p1".into(),
            name: "pic.png".into(),
            path: photo_path,
            video: false,
            size: [16., 16.],
            duration: 0.,
            mime: "image/png".into(),
            ..Media::default()
        };
        deck.media = Arc::new(vec![vid.clone(), gif.clone(), pic.clone()]);

        let id_v = insert_on_slide(&mut deck, Layer::from_media(&vid, 0, 1080., 1350.));
        let id_g = insert_on_slide(&mut deck, Layer::from_media(&gif, 0, 1080., 1350.));
        let id_p = insert_on_slide(&mut deck, Layer::from_media(&pic, 0, 1080., 1350.));
        let text = make_text(&deck, 0, None);
        let id_t = insert_on_slide(&mut deck, text);

        // Only real videos can be trimmed (not GIFs, photos, or text).
        assert!(deck.can_trim(&deck.layers[0]));
        assert!(!deck.can_trim(&deck.layers[1]));
        assert!(!deck.can_trim(&deck.layers[2]));
        assert!(!deck.can_trim(&deck.layers[3]));
        assert!(!trim_video(&mut deck, &id_g, Some(cut)));
        assert!(!trim_video(&mut deck, &id_p, Some(cut)));
        assert!(!trim_video(&mut deck, &id_t, Some(cut)));

        // Style command cannot bypass trim_video.
        assert!(
            apply_style(
                &mut deck,
                0,
                json!({"trim": {"start": 1, "end": 2}}).as_object().unwrap()
            )
            .is_none()
        );

        // Trim, no-op on same trim, remove trim.
        assert!(trim_video(&mut deck, &id_v, Some(cut)));
        assert_eq!(deck.layers[0].trim(), Some(cut));
        assert!(!trim_video(&mut deck, &id_v, Some(cut)));
        assert!(trim_video(&mut deck, &id_v, None));
        assert_eq!(deck.layers[0].trim(), None);
        assert!(!trim_video(&mut deck, &id_v, None));

        // Re-apply trim and verify duplicate preserves it, and two trims on same slide stay distinct.
        assert!(trim_video(&mut deck, &id_v, Some(cut)));
        let dup_id = duplicate_layer(&mut deck, 0).unwrap();
        let cut2 = VideoTrim {
            start: 18.,
            end: 24.,
        };
        assert_eq!(
            deck.layers.iter().find(|l| l.id == dup_id).unwrap().trim(),
            Some(cut)
        );
        assert!(trim_video(&mut deck, &dup_id, Some(cut2)));
        let req = deck.request(0);
        assert!(req.json.contains("\"start\":5.0") && req.json.contains("\"start\":18.0"));

        // Save copy & reopen preserves trims; untouched reopened layers keep trim & send base.
        let saved_dir = root.join("saved.openscrl");
        save::save_copy(&deck, &saved_dir).unwrap();
        let reopened = Deck::open_from_disk(&saved_dir).unwrap();
        assert_eq!(
            reopened
                .layers
                .iter()
                .find(|l| l.id == id_v)
                .unwrap()
                .trim(),
            Some(cut)
        );
        assert_eq!(
            reopened
                .layers
                .iter()
                .find(|l| l.id == dup_id)
                .unwrap()
                .trim(),
            Some(cut2)
        );
        assert!(reopened.request(0).json.contains("\"base\""));

        // Copy / paste into same project AND into another project preserves trim.
        let payload =
            clipboard::build_copy_payload(&deck, std::slice::from_ref(&id_v), Some(&id_v)).unwrap();
        let raw_layers = payload["layers"].as_array().unwrap();
        let mut other = Deck::new();
        let imported = vec![clipboard::PasteAsset {
            id: vid.id.clone(),
            name: vid.name.clone(),
            path: vid.path.clone(),
            video: vid.video,
            size: vid.size,
            duration: vid.duration,
            origin: vid.origin.clone(),
            bookmark: vid.bookmark.clone(),
            hash: None,
        }];
        let (pasted, _) =
            clipboard::paste_layers(&mut other, 0, raw_layers, Some(&id_v), imported, None);
        assert_eq!(pasted.len(), 1);
        assert_eq!(other.layers[0].trim(), Some(cut));

        // Creating and separating blends preserves trim.
        let pair = vec![id_v.clone(), id_p.clone()];
        assert!(blends::create(&mut deck, &pair, None, None, blends::Join::Seam).is_some());
        assert_eq!(
            deck.layers.iter().find(|l| l.id == id_v).unwrap().trim(),
            Some(cut)
        );
        assert!(separate_blend(&mut deck, &pair));
        assert_eq!(
            deck.layers.iter().find(|l| l.id == id_v).unwrap().trim(),
            Some(cut)
        );

        // Swapping moves trim with the video, including into another slot, and replacing clears it.
        assert!(grids::swap_photos(&mut deck, &id_v, &id_p));
        assert_eq!(
            deck.layers.iter().find(|l| l.id == id_p).unwrap().trim(),
            Some(cut)
        );
        assert_eq!(
            deck.layers.iter().find(|l| l.id == id_v).unwrap().trim(),
            None
        );
        // Shuffle carries each video's own trim (including two different trims of the same file).
        assert!(grids::shuffle_photos(&mut deck, 0));
        let mut trims_after: Vec<Option<VideoTrim>> = deck
            .layers
            .iter()
            .filter(|l| l.asset_id() == Some("v1"))
            .map(Layer::trim)
            .collect();
        trims_after.sort_by(|a, b| {
            a.map_or(-1., |t| t.start)
                .total_cmp(&b.map_or(-1., |t| t.start))
        });
        assert_eq!(trims_after, vec![Some(cut), Some(cut2)]);

        // Replacing media clears trim.
        let v_idx = deck
            .layers
            .iter()
            .position(|l| l.trim() == Some(cut))
            .unwrap();
        assert!(replace_photo(&mut deck, v_idx, &pic));
        assert_eq!(deck.layers[v_idx].trim(), None);

        // Removing media from project empties its frames so they can no longer be trimmed;
        // refilling has no leftover trim.
        let remaining_v = deck
            .layers
            .iter()
            .position(|l| l.asset_id() == Some("v1"))
            .unwrap();
        assert!(deck.can_trim(&deck.layers[remaining_v]));
        assert!(library::remove(&mut deck, "v1"));
        assert!(!deck.can_trim(&deck.layers[remaining_v]));
        assert_eq!(deck.layers[remaining_v].path, PathBuf::new());
        assert!(replace_photo(&mut deck, remaining_v, &pic));
        assert_eq!(deck.layers[remaining_v].trim(), None);

        let _ = std::fs::remove_dir_all(&root);
    }
}
