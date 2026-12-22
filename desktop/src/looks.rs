//! What the sidebar's Text, Shapes and Background panels do to the document. The panels decide
//! what a style or a preset looks like, and send it here as plain layers, styles and
//! backgrounds, so every click is one undo step however much it changes.
use crate::{
    Studio, backend, edit,
    scene::{Deck, Kind, Layer, rgba_hex, uid},
    text::{self, Sizing},
};
use serde_json::{Value, json};
use std::{collections::HashSet, sync::Arc};

/// Where new layers go among the ones their slide already has.
#[derive(Clone, Debug, PartialEq)]
pub enum Spot {
    Front,
    Back,
    /// Just below the lowest of these, and below the groups they are in.
    Under(Vec<String>),
}
impl Spot {
    fn of(c: &Value) -> Self {
        match c["spot"].as_str() {
            Some("back") => Self::Back,
            Some("under") => Self::Under(strings(&c["under"])),
            _ => Self::Front,
        }
    }
}

fn strings(v: &Value) -> Vec<String> {
    let all = v.as_array().into_iter().flatten();
    all.filter_map(Value::as_str).map(str::to_owned).collect()
}

/// Builds a text or shape layer. `frame` is in canvas pixels from its slide's corner, and may
/// reach over a slide's edges. Text is as tall as it needs and sits in the middle of its frame.
fn build(deck: &Deck, slide: usize, item: &Value) -> Option<Layer> {
    let frame: Vec<f32> = item["frame"]
        .as_array()?
        .iter()
        .filter_map(|v| v.as_f64().map(|v| v as f32))
        .filter(|v| v.is_finite() && v.abs() < 1e5)
        .collect();
    let &[x, y, w, h] = &frame[..] else {
        return None;
    };
    if w <= 0. || h <= 0. {
        return None;
    }
    let name = item["name"].as_str().unwrap_or("Shape");
    let mut values = item["values"].as_object().cloned().unwrap_or_default();
    for key in ["id", "kind", "x", "y", "width", "height", "groupId"] {
        values.remove(key);
    }
    if item["kind"] == "text" {
        values.extend([
            ("name".to_owned(), json!(name)),
            ("x".to_owned(), json!(x)),
            ("width".to_owned(), json!(w)),
        ]);
        let mut l = edit::make_text(deck, slide, Some(&values));
        l.y = y + (h - l.h) / 2.;
        Arc::make_mut(&mut l.data)["y"] = json!(f64::from(l.y));
        return Some(l);
    }
    let mut data = json!({
        "shape": "rect", "fill": "#7c5cff", "stroke": "transparent", "strokeWidth": 0.,
        "cornerRadius": 0.,
    });
    data.as_object_mut()?.extend(values);
    Some(Layer::from_data(
        Kind::Shape,
        name.to_owned(),
        slide,
        [x, y, w.max(1.), h.max(1.)],
        deck.w as f32,
        data,
    ))
}

/// Adds layers described by the panels, and returns their ids. Several on one slide can make a
/// group. `active` is the slide of an item that names none.
pub fn add(
    deck: &mut Deck,
    active: usize,
    items: &[Value],
    group: bool,
    spot: &Spot,
) -> Vec<String> {
    let mut made: Vec<(Layer, bool)> = vec![];
    for item in items {
        let slide = item["slide"].as_u64().map_or(active, |s| s as usize);
        if slide < deck.slides.len()
            && let Some(l) = build(deck, slide, item)
        {
            made.push((l, item["contrast"] == true));
        }
    }
    let slides: HashSet<usize> = made.iter().filter(|m| m.1).map(|m| m.0.slide).collect();
    if slides.len() > 1 {
        // What is behind the pieces decides their color, and is usually a photo.
        let behind = deck.layers.iter().filter(|l| l.kind.media() && l.visible);
        let behind = behind.filter(|l| slides.contains(&l.slide) && !l.path.as_os_str().is_empty());
        let paths: HashSet<&std::path::Path> = behind.map(|l| l.path.as_path()).collect();
        backend::glance_all(&paths.into_iter().collect::<Vec<_>>());
    }
    let mut ids = vec![];
    let slides: Vec<usize> = {
        let mut seen = HashSet::new();
        let all = made.iter().map(|(l, _)| l.slide);
        all.filter(|s| seen.insert(*s)).collect()
    };
    for slide in slides {
        let here = || made.iter().filter(|(l, _)| l.slide == slide);
        // Pieces that should stand out from what's behind them all get the same color.
        let light =
            edit::union_bounds(here().filter(|(_, c)| *c).map(|(l, _)| l)).map(|[x, y, w, h]| {
                let top = deck.layers.len();
                text::dark_behind(deck, top, slide, [x + w / 2., y + h / 2.], [w, h])
            });
        let mut block: Vec<Layer> = here()
            .map(|(l, contrast)| {
                let mut l = l.clone();
                if let Some(light) = light.filter(|_| *contrast) {
                    let fill = if light { "#ffffff" } else { "#111111" };
                    Arc::make_mut(&mut l.data)["fill"] = json!(fill);
                }
                l
            })
            .collect();
        if group && block.len() > 1 {
            let id = uid();
            block.iter_mut().for_each(|l| l.set_group(Some(&id), None));
        }
        ids.extend(block.iter().map(|l| l.id.clone()));
        let at = place(deck, slide, spot);
        deck.layers.splice(at..at, block);
    }
    ids
}

/// The index a new layer takes on a slide.
fn place(deck: &Deck, slide: usize, spot: &Spot) -> usize {
    let front = || {
        let below = deck.layers.iter().rposition(|l| l.slide <= slide);
        below.map_or(0, |i| i + 1)
    };
    let found = match spot {
        Spot::Front => None,
        Spot::Back => deck.layers.iter().position(|l| l.slide == slide),
        Spot::Under(ids) => {
            let named = |l: &&Layer| ids.contains(&l.id);
            let groups: HashSet<&str> = deck
                .layers
                .iter()
                .filter(named)
                .filter_map(Layer::group_id)
                .collect();
            deck.layers.iter().position(|l| {
                l.slide == slide && (named(&l) || l.group_id().is_some_and(|g| groups.contains(g)))
            })
        }
    };
    found.unwrap_or_else(front)
}

/// Puts a set of layers on many slides, in place of the ones with the same name that a click
/// added before. No items take them away.
pub fn furnish(deck: &mut Deck, name: &str, items: &[Value]) -> bool {
    let old = deck.layers.iter().filter(|l| l.name == name);
    let old: Vec<String> = old.map(|l| l.id.clone()).collect();
    let removed = edit::delete_layers(deck, &old);
    let added = add(deck, 0, items, true, &Spot::Front);
    removed || !added.is_empty()
}

/// Styles several layers at once. Locked ones stay as they are. Returns what changed, for
/// merging a drag's steps, or nothing if no layer changed.
pub fn style_all(deck: &mut Deck, styles: &[Value]) -> Option<String> {
    let mut changed = vec![];
    for style in styles {
        let (Some(id), Some(values)) = (style["layer"].as_str(), style["values"].as_object())
        else {
            continue;
        };
        let Some(i) = deck.layers.iter().position(|l| l.id == id) else {
            continue;
        };
        if let Some(keys) = edit::apply_style(deck, i, values) {
            changed.push(format!("{id}:{}", keys.join(",")));
        }
    }
    (!changed.is_empty()).then(|| changed.join(";"))
}

/// Gives text boxes a width. Text that shrinks keeps its height, and the rest wraps.
pub fn set_widths(deck: &mut Deck, ids: &[String], width: f32) -> bool {
    if !width.is_finite() {
        return false;
    }
    let (full, mut changed) = (deck.w as f32, false);
    for l in &mut deck.layers {
        if l.kind != Kind::Text || l.locked || !ids.contains(&l.id) {
            continue;
        }
        let old = l.clone();
        l.w = width.clamp(8., 32768.);
        let sizing = if l.data["autoFit"] == true {
            Sizing::Shrink
        } else {
            Sizing::Fixed
        };
        let at = text::anchor(l);
        text::fit(l, &old, sizing, at, full);
        if sizing == Sizing::Fixed && text::sizing(l, full) == Sizing::Auto {
            // Exactly as wide as its text, the box would start to follow it.
            l.w += 2.;
            text::fit(l, &old, sizing, at, full);
        }
        changed |= !l.same(&old);
    }
    changed
}

/// Moves layers together to a corner, an edge or the middle of their slide, `margin` pixels
/// in. `at` is 0, 0.5 or 1 across and down.
pub fn move_to(deck: &mut Deck, ids: &[String], at: [f32; 2], margin: f32) -> bool {
    let Some(slide) = edit::action_slide(deck, ids) else {
        return false;
    };
    let chosen = |l: &&Layer| ids.contains(&l.id) && !l.locked;
    let Some([x, y, w, h]) = edit::union_bounds(deck.layers.iter().filter(chosen)) else {
        return false;
    };
    let (sw, sh) = (deck.w as f32, deck.h as f32);
    // In the middle there is no edge to keep away from.
    let to = |at: f32, full: f32, size: f32| margin + at * (full - 2. * margin - size);
    let (dx, dy) = (
        slide as f32 * sw + to(at[0], sw, w) - x,
        to(at[1], sh, h) - y,
    );
    edit::move_layers(deck, ids, dx, dy)
}

/// Colors text white or black, whichever reads better on what is behind each box.
pub fn make_readable(deck: &mut Deck, ids: &[String]) -> bool {
    let styles: Vec<Value> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(_, l)| l.kind == Kind::Text && !l.locked && ids.contains(&l.id))
        .map(|(i, l)| {
            let middle = [l.x + l.w / 2., l.y + l.h / 2.];
            // A box over a join is judged by the slide its middle is on.
            let slide = (middle[0] / deck.w as f32).max(0.) as usize;
            let slide = slide.min(deck.slides.len() - 1);
            let dark = text::dark_behind(deck, i, slide, middle, [l.w, l.h]);
            let fill = if dark { "#ffffff" } else { "#111111" };
            json!({"layer": l.id, "values": {"fill": fill, "fillGradient": null}})
        })
        .collect();
    style_all(deck, &styles).is_some()
}

/// Puts a shape just behind some layers, `padding` pixels larger on every side. Behind a single
/// layer it turns with it, and behind a group it joins it. Returns the shape's id.
pub fn back_up(deck: &mut Deck, ids: &[String], padding: f32, values: &Value) -> Option<String> {
    let slide = edit::action_slide(deck, ids)?;
    let chosen: Vec<&Layer> = deck
        .layers
        .iter()
        .filter(|l| l.slide == slide && ids.contains(&l.id))
        .collect();
    let (mut frame, mut angle) = (edit::union_bounds(chosen.iter().copied())?, 0.);
    if let &[one] = &chosen[..] {
        (frame, angle) = ([one.x, one.y, one.w, one.h], one.angle);
    }
    let group = chosen[0].group_id().map(str::to_owned);
    let shared = group.filter(|g| {
        chosen
            .iter()
            .all(|l| l.group_id() == Some(g) && l.group_kind().is_none())
    });
    let [x, y, w, h] = frame;
    let item = json!({
        "kind": "shape", "name": "Backdrop", "values": values, "frame": [
            x - slide as f32 * deck.w as f32 - padding, y - padding, w + 2. * padding, h + 2. * padding,
        ],
    });
    let id = add(deck, slide, &[item], false, &Spot::Under(ids.to_vec())).pop()?;
    let at = deck.layers.iter().position(|l| l.id == id)?;
    let mut l = deck.layers.remove(at);
    l.angle = angle;
    l.set_group(shared.as_deref(), None);
    // In a group, only what was chosen gets a shape behind it.
    let lowest = deck.layers.iter().position(|l| ids.contains(&l.id));
    let to = lowest.filter(|_| shared.is_some()).unwrap_or(at);
    deck.layers.insert(to, l);
    Some(id)
}

/// Copies layers to the same place on every other slide, where a copy made before gives way.
/// Returns how many slides got one.
pub fn repeat(deck: &mut Deck, ids: &[String]) -> usize {
    let Some(slide) = edit::action_slide(deck, ids) else {
        return 0;
    };
    let width = deck.w as f32;
    let chosen: Vec<Layer> = deck
        .layers
        .iter()
        .filter(|l| l.slide == slide && l.seam.is_none() && ids.contains(&l.id))
        .cloned()
        .collect();
    if chosen.is_empty() {
        return 0;
    }
    let near = |a: f32, b: f32| (a - b).abs() < 0.5;
    let copied = |l: &Layer| {
        let x = l.x - l.slide as f32 * width;
        l.slide != slide
            && chosen.iter().any(|c| {
                l.kind == c.kind
                    && l.name == c.name
                    && near(x, c.x - slide as f32 * width)
                    && near(l.y, c.y)
            })
    };
    let old = deck.layers.iter().filter(|l| copied(l));
    let old: Vec<String> = old.map(|l| l.id.clone()).collect();
    edit::delete_layers(deck, &old);
    let together = |g: &str| chosen.iter().filter(|l| l.group_id() == Some(g)).count() > 1;
    let others: Vec<usize> = (0..deck.slides.len()).filter(|s| *s != slide).collect();
    for &to in &others {
        let mut groups = std::collections::HashMap::new();
        let copies: Vec<Layer> = chosen
            .iter()
            .map(|c| {
                let mut l = c.clone();
                l.id = uid();
                l.clear_saved();
                l.slide = to;
                l.x += (to as f32 - slide as f32) * width;
                l.data = Arc::new(l.flat_json(width));
                let group = c.group_id().filter(|g| together(g));
                let group = group.map(|g| groups.entry(g.to_owned()).or_insert_with(uid).clone());
                l.set_group(group.as_deref(), None);
                l
            })
            .collect();
        let at = place(deck, to, &Spot::Front);
        deck.layers.splice(at..at, copies);
    }
    others.len()
}

/// Sets the backgrounds of several slides. Returns the slides that changed.
pub fn set_backgrounds(deck: &mut Deck, values: &[Value]) -> Vec<usize> {
    let pairs = values
        .iter()
        .filter_map(|v| Some((v["slide"].as_u64()? as usize, &v["value"])));
    pairs
        .filter(|(slide, value)| edit::set_background(deck, *slide, value))
        .map(|(slide, _)| slide)
        .collect()
}

/// A color as red, green, blue and alpha from 0 to 255.
pub type Rgba = [f32; 4];

pub fn rgba(hex: &str) -> Option<Rgba> {
    Some(rgba_hex(hex)?.to_be_bytes().map(f32::from))
}
fn hex(c: Rgba) -> String {
    let [r, g, b, a] = c.map(|v| v.round().clamp(0., 255.) as u8);
    if a == 255 {
        format!("#{r:02x}{g:02x}{b:02x}")
    } else {
        format!("#{r:02x}{g:02x}{b:02x}{a:02x}")
    }
}

/// The stops of a linear gradient, in order, with its angle.
fn stops(bg: &Value) -> Option<(Vec<(f32, Rgba)>, f32)> {
    if bg["kind"] != "gradient" || bg["type"] == "radial" {
        return None;
    }
    let angle = bg["angle"].as_f64()? as f32;
    let one = |s: &Value| Some((s["offset"].as_f64()? as f32, rgba(s["color"].as_str()?)?));
    let mut all: Vec<_> = match bg["stops"].as_array() {
        Some(all) if all.len() > 1 => all.iter().map(one).collect::<Option<_>>()?,
        _ => vec![
            (0., rgba(bg["from"].as_str()?)?),
            (1., rgba(bg["to"].as_str()?)?),
        ],
    };
    all.sort_by(|a, b| a.0.total_cmp(&b.0));
    Some((all, angle))
}
fn gradient(stops: &[(f32, Rgba)], angle: f32) -> Value {
    let all: Vec<Value> = stops
        .iter()
        .map(|(at, c)| json!({"offset": (f64::from(*at) * 1e4).round() / 1e4, "color": hex(*c)}))
        .collect();
    json!({
        "kind": "gradient", "type": "linear", "angle": angle,
        "from": all[0]["color"], "to": all[all.len() - 1]["color"], "stops": all,
    })
}
/// The color of a gradient background at a point of its slide, as `Renderer` draws it.
pub fn gradient_color(bg: &Value, [x, y]: [f32; 2], [w, h]: [f32; 2]) -> Option<Rgba> {
    let (dx, dy) = (x - w / 2., y - h / 2.);
    if bg["type"] == "radial" {
        let mut flat = bg.clone();
        flat["type"] = json!("linear");
        let (all, _) = stops(&flat)?;
        return Some(color_at(&all, dx.hypot(dy) / (w.hypot(h) / 2.)));
    }
    let (all, angle) = stops(bg)?;
    let (s, c) = angle.to_radians().sin_cos();
    let along = (dx * s - dy * c) / (w * s.abs() + h * c.abs());
    Some(color_at(&all, along + 0.5))
}
fn color_at(stops: &[(f32, Rgba)], at: f32) -> Rgba {
    let next = stops.iter().position(|s| s.0 >= at);
    match next {
        Some(0) => stops[0].1,
        None => stops[stops.len() - 1].1,
        Some(i) => {
            let ((a, from), (b, to)) = (stops[i - 1], stops[i]);
            let t = (at - a) / (b - a).max(1e-6);
            std::array::from_fn(|k| from[k] + (to[k] - from[k]) * t)
        }
    }
}

/// Where each slide starts and ends along a gradient that crosses the whole carousel. Both are
/// drawn at the same angle, corner to corner, so every slide is an exact piece of the whole.
fn pieces(deck: &Deck, angle: f32) -> Vec<(f32, f32)> {
    let (s, c) = angle.to_radians().sin_cos();
    let (w, h, n) = (deck.w as f32, deck.h as f32, deck.slides.len());
    let one = w * s.abs() + h * c.abs();
    let whole = n as f32 * w * s.abs() + h * c.abs();
    (0..n)
        .map(|i| {
            let middle = (i as f32 + 0.5 - n as f32 / 2.) * w * s;
            (
                (middle - one / 2.) / whole + 0.5,
                (middle + one / 2.) / whole + 0.5,
            )
        })
        .collect()
}

/// Splits one linear gradient over every slide, so it runs on from each to the next.
pub fn continue_gradient(deck: &mut Deck, whole: &Value) -> bool {
    let Some((all, angle)) = stops(whole) else {
        return false;
    };
    let mut changed = false;
    for (slide, (a, b)) in pieces(deck, angle).into_iter().enumerate() {
        let inside = all.iter().filter(|s| s.0 > a + 1e-4 && s.0 < b - 1e-4);
        let mut own = vec![(0., color_at(&all, a))];
        own.extend(inside.map(|(at, c)| ((at - a) / (b - a), *c)));
        own.push((1., color_at(&all, b)));
        changed |= edit::set_background(deck, slide, &gradient(&own, angle));
    }
    changed
}

/// The gradient the slides' backgrounds make together, if each one runs on from the last.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn continued_gradient(deck: &Deck) -> Option<Value> {
    if deck.slides.len() < 2 {
        return None;
    }
    let own: Vec<_> = deck
        .slides
        .iter()
        .map(|s| stops(&s.background))
        .collect::<Option<_>>()?;
    let angle = own[0].1;
    if own.iter().any(|(_, a)| (a - angle).abs() > 0.01) {
        return None;
    }
    let pieces = pieces(deck, angle);
    let alike = |a: Rgba, b: Rgba, by: f32| a.iter().zip(b).all(|(a, b)| (a - b).abs() <= by);
    let mut found: Vec<(f32, Rgba, bool)> = vec![];
    for ((stops, _), (a, b)) in own.iter().zip(&pieces) {
        for (at, color) in stops {
            let whole = (a + at * (b - a)).clamp(0., 1.);
            // The ends of a slide's piece may only be where the whole was cut.
            let cut = *at < 1e-3 || *at > 1. - 1e-3;
            let end = whole < 1e-3 || whole > 1. - 1e-3;
            let known = found
                .iter_mut()
                .find(|s| (s.0 - whole).abs() < 1e-3 && alike(s.1, *color, 2.));
            match known {
                Some(known) => known.2 &= cut && !end,
                None => found.push((whole, *color, cut && !end)),
            }
        }
    }
    found.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut all: Vec<(f32, Rgba)> = found.iter().map(|s| (s.0, s.1)).collect();
    // A cut lies on the line between its neighbors. A stop that just happens to be on the edge
    // between two slides doesn't.
    for (at, color, _) in found.iter().filter(|s| s.2) {
        let i = all.iter().position(|s| s.0 == *at && s.1 == *color)?;
        let mut rest = all.clone();
        rest.remove(i);
        if rest.len() > 1 && alike(color_at(&rest, *at), *color, 1.5) {
            all = rest;
        }
    }
    if all.len() < 2 {
        return None;
    }
    let fits = own.iter().zip(&pieces).all(|((stops, _), (a, b))| {
        (0..=16)
            .map(|i| i as f32 / 16.)
            .all(|at| alike(color_at(stops, at), color_at(&all, a + at * (b - a)), 2.5))
    });
    // Slides that are all the same only run on when the gradient has no sideways part.
    let same = (1..own.len()).all(|i| own[i].0 == own[0].0);
    (fits && !same).then(|| gradient(&all, angle))
}

impl Studio {
    /// Whether every layer a command styles is the text being typed in, so typing can go on.
    pub(crate) fn styles_typed_only(&self, c: &Value) -> bool {
        let Some(typed) = self.typing.as_ref().map(|t| t.id.as_str()) else {
            return false;
        };
        match c["command"].as_str() {
            Some("textWidth") => {
                let ids = strings(&c["layers"]);
                !ids.is_empty() && ids.iter().all(|id| id == typed)
            }
            _ => c["styles"].as_array().is_some_and(|all| {
                !all.is_empty()
                    && all
                        .iter()
                        .all(|s| s["layer"] == typed && s["values"].get("text").is_none())
            }),
        }
    }

    /// The commands of the Text, Shapes and Background panels.
    pub(crate) fn look_command(&mut self, name: &str, c: &Value) -> bool {
        let before = self.deck.clone();
        let list = |key: &str| c[key].as_array().cloned().unwrap_or_default();
        match name {
            "styleLayers" => {
                if let Some(what) = style_all(&mut self.deck, &list("styles")) {
                    self.commit_merged(before, format!("styles:{what}"));
                }
            }
            "addLayers" => {
                let spot = Spot::of(c);
                let group = c["group"] == true;
                let ids = add(&mut self.deck, self.active, &list("layers"), group, &spot);
                if !ids.is_empty() {
                    self.remember(before);
                    self.select_layers(ids, None);
                }
            }
            "furnish" => {
                let Some(name) = c["name"].as_str().filter(|n| !n.is_empty()) else {
                    return true;
                };
                if furnish(&mut self.deck, name, &list("layers")) {
                    self.remember(before);
                    self.validate_selection();
                }
            }
            "textWidth" => {
                let ids = strings(&c["layers"]);
                let width = c["value"].as_f64().unwrap_or(f64::NAN) as f32;
                if set_widths(&mut self.deck, &ids, width) {
                    self.commit_merged(before, format!("textWidth:{}", ids.join(",")));
                }
            }
            "readable" => {
                if make_readable(&mut self.deck, &strings(&c["layers"])) {
                    self.remember(before);
                }
            }
            "backdrop" => {
                let padding = c["padding"].as_f64().unwrap_or(0.).clamp(0., 1000.) as f32;
                let ids = self.selection.clone();
                if let Some(id) = back_up(&mut self.deck, &ids, padding, &c["values"]) {
                    self.remember(before);
                    self.select_one(Some(id));
                }
            }
            "repeatLayers" => {
                let ids = self.selection.clone();
                let count = repeat(&mut self.deck, &ids);
                if count > 0 {
                    self.remember(before);
                    let s = if count == 1 { "" } else { "s" };
                    self.say(format!("Copied to {count} other slide{s}"));
                }
            }
            "moveTo" => {
                let at = |key: &str| c[key].as_f64().unwrap_or(0.5).clamp(0., 1.) as f32;
                let margin = c["margin"].as_f64().unwrap_or(0.).clamp(0., 1000.) as f32;
                let named = strings(&c["layers"]);
                let ids = if named.is_empty() {
                    self.selection.clone()
                } else {
                    named
                };
                if move_to(&mut self.deck, &ids, [at("x"), at("y")], margin) {
                    self.remember(before);
                }
            }
            "backgrounds" => {
                let slides = set_backgrounds(&mut self.deck, &list("values"));
                if !slides.is_empty() {
                    let kind = c["key"].as_str().unwrap_or("many");
                    self.commit_merged(before, format!("backgrounds:{kind}"));
                }
            }
            "continueGradient" => {
                if continue_gradient(&mut self.deck, &c["value"]) {
                    self.commit_merged(before, "continueGradient".into());
                }
            }
            _ => return false,
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn deck(slides: usize) -> Deck {
        let mut deck = Deck::new();
        let order: Vec<_> = std::iter::once(Some(0))
            .chain((1..slides).map(|_| None))
            .collect();
        deck.arrange(&order);
        assert_eq!(deck.slides.len(), slides);
        deck
    }
    fn shape(name: &str, slide: usize) -> Value {
        json!({"kind": "shape", "name": name, "slide": slide, "frame": [10., 20., 30., 40.],
            "values": {"shape": "ellipse", "fill": "#ff0000"}})
    }
    fn names(deck: &Deck) -> Vec<&str> {
        deck.layers.iter().map(|l| l.name.as_str()).collect()
    }

    #[test]
    fn layers_go_in_front_behind_and_under_groups() {
        let mut deck = deck(2);
        let a = add(
            &mut deck,
            0,
            &[shape("a", 0), shape("a", 0)],
            true,
            &Spot::Front,
        );
        add(&mut deck, 0, &[shape("next", 1)], false, &Spot::Front);
        assert!(deck.layers[0].group_id().is_some());
        assert_eq!(deck.layers[0].group_id(), deck.layers[1].group_id());

        // Under one member of a group means under all of it.
        let under = Spot::Under(vec![a[1].clone()]);
        add(&mut deck, 0, &[shape("under", 0)], false, &under);
        assert_eq!(names(&deck), ["under", "a", "a", "next"]);
        add(&mut deck, 1, &[shape("back", 1)], false, &Spot::Back);
        assert_eq!(names(&deck), ["under", "a", "a", "back", "next"]);
        add(&mut deck, 0, &[shape("front", 0)], false, &Spot::Front);
        assert_eq!(names(&deck), ["under", "a", "a", "front", "back", "next"]);

        let l = &deck.layers[4];
        assert_eq!([l.x, l.y, l.w, l.h], [deck.w as f32 + 10., 20., 30., 40.]);
        assert_eq!(l.data["shape"], "ellipse");
        assert_eq!(l.data["strokeWidth"], 0.);
        // Sizes that make no sense, and slides that aren't there, are left out.
        let mut bad = shape("bad", 0);
        bad["frame"] = json!([0., 0., 0., 10.]);
        assert!(add(&mut deck, 0, &[bad, shape("far", 9)], false, &Spot::Front).is_empty());
    }

    #[test]
    fn furnishing_again_replaces_what_was_there() {
        let mut deck = deck(3);
        add(&mut deck, 0, &[shape("mine", 0)], false, &Spot::Front);
        let dots = |n: usize| -> Vec<Value> {
            (0..n)
                .flat_map(|s| [shape("Page Dots", s), shape("Page Dots", s)])
                .collect()
        };
        assert!(furnish(&mut deck, "Page Dots", &dots(2)));
        assert_eq!(deck.layers.len(), 5);
        assert!(furnish(&mut deck, "Page Dots", &dots(3)));
        assert_eq!(deck.layers.len(), 7);
        let groups: HashSet<_> = deck.layers.iter().filter_map(Layer::group_id).collect();
        assert_eq!(groups.len(), 3);
        assert!(furnish(&mut deck, "Page Dots", &[]));
        assert_eq!(names(&deck), ["mine"]);
        assert!(!furnish(&mut deck, "Page Dots", &[]));
    }

    #[test]
    fn text_sits_in_the_middle_of_its_frame_and_takes_widths() {
        let mut deck = deck(1);
        let item = json!({"kind": "text", "name": "Number", "frame": [100., 1200., 400., 100.],
            "values": {"text": "1/3", "fontSize": 40., "align": "right"}, "contrast": true});
        let ids = add(&mut deck, 0, &[item], false, &Spot::Front);
        let l = &deck.layers[0];
        assert!((l.y + l.h / 2. - 1250.).abs() < 0.01);
        assert_eq!((l.x, l.w), (100., 400.));
        assert_eq!(l.data["fill"], "#111111");

        // The side the text is aligned to stays put.
        assert!(set_widths(&mut deck, &ids, 300.));
        let l = &deck.layers[0];
        assert!((l.x + l.w - 500.).abs() < 0.01 && l.w == 300.);
        assert!(!set_widths(&mut deck, &ids, 300.));
        deck.layers[0].locked = true;
        assert!(!set_widths(&mut deck, &ids, 200.));
    }

    #[test]
    fn backdrops_go_behind_turn_and_join_groups() {
        let mut deck = deck(2);
        let text = json!({"kind": "text", "name": "t", "frame": [100., 100., 400., 100.], "values": {"text": "Hi"}});
        let ids = add(&mut deck, 1, &[text], false, &Spot::Front);
        deck.layers[0].angle = 20.;
        let (x, w) = (deck.layers[0].x, deck.layers[0].w);
        let id = back_up(&mut deck, &ids, 30., &json!({"fill": "#ffffffcc"})).unwrap();
        let l = &deck.layers[0];
        assert_eq!((&l.id, l.angle, l.slide), (&id, 20., 1));
        assert_eq!((l.x, l.w), (x - 30., w + 60.));
        assert_eq!(l.data["fill"], "#ffffffcc");
        assert!(l.group_id().is_none());

        let pair = add(
            &mut deck,
            0,
            &[shape("a", 0), shape("a", 0)],
            true,
            &Spot::Front,
        );
        let group = deck.layers[0].group_id().map(str::to_owned);
        back_up(&mut deck, &pair, 10., &json!({})).unwrap();
        assert_eq!(names(&deck)[..3], ["Backdrop", "a", "a"]);
        assert_eq!(deck.layers[0].group_id().map(str::to_owned), group);
        assert!(back_up(&mut deck, &[], 10., &json!({})).is_none());
    }

    #[test]
    fn a_backdrop_for_one_group_member_goes_right_behind_it() {
        let mut deck = deck(2);
        let ids = add(
            &mut deck,
            0,
            &[shape("card", 0), shape("word", 0)],
            true,
            &Spot::Front,
        );
        back_up(&mut deck, &ids[1..], 10., &json!({})).unwrap();
        assert_eq!(names(&deck), ["card", "Backdrop", "word"]);
        // Alone on the other slides, a copy of one member isn't in a group.
        assert_eq!(repeat(&mut deck, &ids[..1]), 1);
        assert!(deck.layers.last().unwrap().group_id().is_none());

        // Taking the rest of a group away leaves no group of one.
        furnish(&mut deck, "Dots", &[shape("Dots", 1), shape("Dots", 1)]);
        let dots: Vec<String> = deck
            .layers
            .iter()
            .filter(|l| l.name == "Dots")
            .map(|l| l.id.clone())
            .collect();
        back_up(&mut deck, &dots, 10., &json!({})).unwrap();
        furnish(&mut deck, "Dots", &[]);
        let left: Vec<_> = deck
            .layers
            .iter()
            .filter(|l| l.slide == 1 && l.name == "Backdrop")
            .collect();
        assert!(left.len() == 1 && left[0].group_id().is_none());
    }

    #[test]
    fn text_reads_on_gradients_and_on_shapes_under_it() {
        let mut deck = deck(1);
        let (w, h) = (deck.w as f32, deck.h as f32);
        let text = json!({"kind": "text", "name": "t", "frame": [100., h - 200., 400., 100.], "values": {"text": "Hi", "fill": "#ff0000"}});
        let ids = add(&mut deck, 0, &[text], false, &Spot::Front);
        let fill = |deck: &Deck| deck.layers.last().unwrap().data["fill"].clone();
        let down = json!({"kind": "gradient", "type": "linear", "angle": 180., "from": "#ffffff", "to": "#000000"});
        edit::set_background(&mut deck, 0, &down);
        make_readable(&mut deck, &ids);
        assert_eq!(fill(&deck), "#ffffff");

        let mut panel = shape("panel", 0);
        panel["frame"] = json!([0., 0., w, h]);
        panel["values"] = json!({"fill": "#ffffffee"});
        add(
            &mut deck,
            0,
            std::slice::from_ref(&panel),
            false,
            &Spot::Back,
        );
        make_readable(&mut deck, &ids);
        assert_eq!(fill(&deck), "#111111");
        // A shape over the text says nothing about what is behind it.
        panel["values"] = json!({"fill": "#000000"});
        let top = add(&mut deck, 0, &[panel], false, &Spot::Front);
        assert!(!make_readable(&mut deck, &ids));
        edit::delete_layers(&mut deck, &top);
    }

    #[test]
    fn a_width_never_turns_a_fixed_box_into_one_that_fits() {
        let mut deck = deck(1);
        let w = deck.w as f32;
        let long = "word ".repeat(40);
        let item = json!({"kind": "text", "name": "t", "frame": [0., 0., w * 0.8, 100.], "values": {"text": long}});
        let ids = add(&mut deck, 0, &[item], false, &Spot::Front);
        for percent in 50..=100 {
            set_widths(&mut deck, &ids, w * percent as f32 / 100.);
            assert_eq!(text::sizing(&deck.layers[0], w), Sizing::Fixed, "{percent}");
        }
    }

    #[test]
    fn repeating_a_layer_reaches_every_slide_once() {
        let mut deck = deck(4);
        let ids = add(
            &mut deck,
            1,
            &[shape("a", 1), shape("b", 1)],
            true,
            &Spot::Front,
        );
        assert_eq!(repeat(&mut deck, &ids), 3);
        assert_eq!(deck.layers.len(), 8);
        assert_eq!(repeat(&mut deck, &ids), 3);
        assert_eq!(deck.layers.len(), 8);
        let all: HashSet<_> = deck.layers.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(all.len(), 8);
        let groups: HashSet<_> = deck.layers.iter().filter_map(Layer::group_id).collect();
        assert_eq!(groups.len(), 4);
        let order: Vec<_> = deck.layers.iter().map(|l| l.slide).collect();
        assert_eq!(order, [0, 0, 1, 1, 2, 2, 3, 3]);
        let width = deck.w as f32;
        assert!(
            deck.layers
                .iter()
                .all(|l| l.x - l.slide as f32 * width == 10.)
        );
    }

    #[test]
    fn several_layers_change_style_at_once_but_locked_ones_dont() {
        let mut deck = deck(1);
        let ids = add(
            &mut deck,
            0,
            &[shape("a", 0), shape("b", 0), shape("c", 0)],
            false,
            &Spot::Front,
        );
        deck.layers[1].locked = true;
        let styles: Vec<_> = ids
            .iter()
            .map(|id| json!({"layer": id, "values": {"fill": "#00ff00", "x": 5}}))
            .collect();
        assert!(style_all(&mut deck, &styles).is_some());
        let fills: Vec<_> = deck.layers.iter().map(|l| l.data["fill"].clone()).collect();
        assert_eq!(fills, ["#00ff00", "#ff0000", "#00ff00"]);
        assert!(deck.layers.iter().all(|l| l.x == 10.));
        assert!(style_all(&mut deck, &styles).is_none());
    }

    #[test]
    fn moving_to_a_place_keeps_the_margin() {
        let mut deck = deck(2);
        let ids = add(&mut deck, 1, &[shape("a", 1)], false, &Spot::Front);
        let (w, h) = (deck.w as f32, deck.h as f32);
        assert!(move_to(&mut deck, &ids, [1., 0.], 60.));
        let l = &deck.layers[0];
        assert_eq!([l.x + l.w, l.y], [2. * w - 60., 60.]);
        assert!(move_to(&mut deck, &ids, [0.5, 1.], 60.));
        let l = &deck.layers[0];
        assert_eq!([l.x + l.w / 2., l.y + l.h], [1.5 * w, h - 60.]);
    }

    #[test]
    fn a_gradient_runs_on_across_slides_at_any_angle() {
        let whole = |angle: f32| {
            json!({"kind": "gradient", "type": "linear", "angle": angle, "stops": [
                {"offset": 0.7, "color": "#0000ff"}, {"offset": 0., "color": "#ff0000"},
                {"offset": 1., "color": "#00ff00"},
            ]})
        };
        for angle in [0f32, 30., 90., 135., 200., 270., 340.] {
            let mut deck = deck(4);
            assert!(continue_gradient(&mut deck, &whole(angle)));
            let (s, c) = angle.to_radians().sin_cos();
            let (w, h) = (deck.w as f32, deck.h as f32);
            // The color at a point on a slide, as the renderer draws it.
            let drawn = |slide: usize, x: f32, y: f32| {
                let (stops, _) = stops(&deck.slides[slide].background).unwrap();
                let along = (x - w / 2.) * s - (y - h / 2.) * c;
                color_at(&stops, along / (w * s.abs() + h * c.abs()) + 0.5)
            };
            for slide in 0..3 {
                for y in [0., 0.3, 0.8, 1.] {
                    let (a, b) = (drawn(slide, w, y * h), drawn(slide + 1, 0., y * h));
                    let far = a
                        .iter()
                        .zip(b)
                        .map(|(a, b)| (a - b).abs())
                        .fold(0., f32::max);
                    assert!(far < 2., "{angle} {slide} {y}: {a:?} {b:?}");
                }
            }
            if angle == 0. {
                // Straight up and down, every slide is the same, which is nothing to run on.
                assert!(continued_gradient(&deck).is_none());
                continue;
            }
            // The whole can be read back from its pieces, also after a save.
            let back = continued_gradient(&deck).unwrap();
            let (back, turn) = stops(&back).unwrap();
            assert_eq!(turn, angle);
            assert_eq!(back.len(), 3, "{back:?}");
            assert!((back[1].0 - 0.7).abs() < 0.002);
            let blue = json!({"kind": "solid", "value": "#0000ff"});
            edit::set_background(&mut deck, 2, &blue);
            assert!(continued_gradient(&deck).is_none());
        }
        // Stops on the edge between two slides are told apart from where the whole was cut.
        for (slides, stop) in [(2, 0.5), (4, 0.5), (4, 0.25), (10, 0.3), (21, 0.5)] {
            let mut deck = deck(slides);
            let mut bg = whole(90.);
            bg["stops"][0]["offset"] = json!(stop);
            assert!(continue_gradient(&mut deck, &bg));
            let (back, _) = stops(&continued_gradient(&deck).expect("still one gradient")).unwrap();
            assert_eq!(back.len(), 3, "{slides} {stop}: {back:?}");
            assert!((back[1].0 - stop).abs() < 0.002);
        }
        let radial = json!({"kind": "gradient", "type": "radial", "angle": 0., "from": "#fff", "to": "#000"});
        assert!(!continue_gradient(&mut deck(2), &radial));
    }
}
