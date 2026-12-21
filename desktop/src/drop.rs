//! Drag and drop: Finder files onto canvas/sidebar, media tiles onto canvas
//! (placed at drop point or replacing the photo under the pointer), and filmstrip slide reorder.
use crate::{
    Studio, edit,
    scene::{Deck, Layer, Media},
};
use gpui::{AppContext as _, Context, Point, Window, point, px};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::Arc,
};

/// Returns the topmost visible media layer whose rotated bounds contain `p` within `tolerance`.
pub fn hit_photo_at(deck: &Deck, p: [f32; 2], tolerance: f32) -> Option<usize> {
    (0..deck.layers.len()).rev().find(|&i| {
        let l = &deck.layers[i];
        if !l.visible || !l.kind.media() {
            return false;
        }
        let (s, c) = (-l.angle).to_radians().sin_cos();
        let (dx, dy) = (p[0] - (l.x + l.w / 2.), p[1] - (l.y + l.h / 2.));
        let (rx, ry) = (dx * c - dy * s, dx * s + dy * c);
        rx.abs() <= l.w / 2. + tolerance && ry.abs() <= l.h / 2. + tolerance
    })
}

fn layer_centered_at(m: &Media, slide: usize, center: [f32; 2], deck_w: f32, deck_h: f32) -> Layer {
    let mut l = Layer::from_media(m, slide, deck_w, deck_h);
    l.x = center[0] - l.w / 2.;
    l.y = center[1] - l.h / 2.;
    if let Some(obj) = Arc::make_mut(&mut l.data).as_object_mut() {
        obj.insert("x".into(), json!(f64::from(l.x - slide as f32 * deck_w)));
        obj.insert("y".into(), json!(f64::from(l.y)));
    }
    l
}

/// Drops one or more media IDs at canvas point `p`: replaces the photo layer under `p` (plus any
/// empty image slots on that slide when dropping several), or adds centered at `p` on the slide
/// under `p`. Returns `(slide_index, selected_layer_id)`.
pub fn place_media_at(
    deck: &mut Deck,
    media_ids: &[String],
    p: [f32; 2],
    tolerance: f32,
) -> Option<(usize, String)> {
    let items: Vec<Media> = media_ids
        .iter()
        .filter_map(|id| deck.media.iter().find(|m| m.id == *id).cloned())
        .collect();
    if items.is_empty() || deck.slides.is_empty() {
        return None;
    }

    if let Some(target_idx) = hit_photo_at(deck, p, tolerance) {
        let slide = deck.layers[target_idx].slide;
        let target_id = deck.layers[target_idx].id.clone();
        let mut target_ids = vec![target_id.clone()];
        for l in &deck.layers {
            if l.id != target_id
                && l.slide == slide
                && l.visible
                && l.kind.media()
                && l.asset_id().is_none()
                && l.path.as_os_str().is_empty()
                && l.data["groupKind"] != "blend"
            {
                target_ids.push(l.id.clone());
            }
        }
        for (id, media) in target_ids.iter().zip(&items) {
            if let Some(idx) = deck.layers.iter().position(|l| l.id == *id) {
                edit::replace_photo(deck, idx, media);
            }
        }
        return Some((slide, target_id));
    }

    let fw = deck.w as f32;
    let fh = deck.h as f32;
    let slide = ((p[0] / fw).floor() as isize).clamp(0, deck.slides.len() as isize - 1) as usize;
    let mut selected = None;
    for (n, m) in items.iter().enumerate() {
        let offset = n as f32 * 24.;
        let layer = layer_centered_at(m, slide, [p[0] + offset, p[1] + offset], fw, fh);
        selected = Some(edit::insert_on_slide(deck, layer));
    }
    selected.map(|id| (slide, id))
}

/// Reorders slides to match `order_ids` (a permutation of all slide IDs). Returns the new index
/// of the previously active slide, or `None` if invalid or unchanged.
pub fn reorder_slides_by_ids(
    deck: &mut Deck,
    active: usize,
    order_ids: &[String],
) -> Option<usize> {
    let count = deck.slides.len();
    if order_ids.len() != count || count == 0 {
        return None;
    }
    let current_order: Vec<&str> = deck.slides.iter().map(|s| s.id.as_str()).collect();
    if current_order
        .iter()
        .zip(order_ids)
        .all(|(a, b)| *a == b.as_str())
    {
        return None;
    }
    let index_by_id: HashMap<&str, usize> = deck
        .slides
        .iter()
        .enumerate()
        .map(|(i, s)| (s.id.as_str(), i))
        .collect();
    let mut seen = HashSet::with_capacity(count);
    let mut order = Vec::with_capacity(count);
    for id in order_ids {
        let &old_idx = index_by_id.get(id.as_str())?;
        if !seen.insert(old_idx) {
            return None;
        }
        order.push(Some(old_idx));
    }
    let active_id = deck
        .slides
        .get(active.min(count - 1))
        .map(|s| s.id.clone())?;
    deck.arrange(&order);
    let next_active = deck
        .slides
        .iter()
        .position(|s| s.id == active_id)
        .unwrap_or(0);
    Some(next_active)
}

/// Reorders the layers belonging to `slide` to match `order_ids` (back-to-front paint order).
/// Layers on other slides stay untouched in their existing slots.
pub fn reorder_slide_layers(deck: &mut Deck, slide: usize, order_ids: &[String]) -> bool {
    let slots: Vec<usize> = deck
        .layers
        .iter()
        .enumerate()
        .filter(|(_, l)| l.slide == slide)
        .map(|(i, _)| i)
        .collect();
    if order_ids.len() != slots.len() || slots.len() < 2 {
        return false;
    }
    if slots
        .iter()
        .zip(order_ids)
        .all(|(&slot, id)| deck.layers[slot].id == *id)
    {
        return false;
    }
    let pos_by_id: HashMap<&str, usize> = slots
        .iter()
        .map(|&slot| (deck.layers[slot].id.as_str(), slot))
        .collect();
    let mut seen = HashSet::with_capacity(slots.len());
    let mut source_slots = Vec::with_capacity(slots.len());
    for id in order_ids {
        let Some(&src) = pos_by_id.get(id.as_str()) else {
            return false;
        };
        if !seen.insert(src) {
            return false;
        }
        source_slots.push(src);
    }
    let reordered: Vec<Layer> = source_slots
        .into_iter()
        .map(|src| deck.layers[src].clone())
        .collect();
    for (slot, layer) in slots.into_iter().zip(reordered) {
        deck.layers[slot] = layer;
    }
    true
}

pub(crate) fn probe_media_files(paths: Vec<PathBuf>) -> (usize, Vec<Media>) {
    let count = paths.len();
    let found: Vec<Media> = paths.into_iter().filter_map(Media::read).collect();
    (count - found.len(), found)
}

pub(crate) fn merge_into_library(deck: &mut Deck, found: Vec<Media>) -> Vec<String> {
    let mut media = (*deck.media).clone();
    let mut ids = Vec::with_capacity(found.len());
    for m in found {
        if let Some(existing) = media.iter().find(|o| o.path == m.path) {
            ids.push(existing.id.clone());
        } else {
            ids.push(m.id.clone());
            media.push(m);
        }
    }
    deck.media = Arc::new(media);
    ids
}

fn parse_paths(v: &Value) -> Vec<PathBuf> {
    v.as_array()
        .into_iter()
        .flatten()
        .filter_map(|p| p.as_str().map(PathBuf::from))
        .collect()
}

impl Studio {
    pub(crate) fn drop_hover(&mut self, c: &Value) -> bool {
        let Some(x) = c["x"].as_f64() else {
            return false;
        };
        let Some(y) = c["y"].as_f64() else {
            return false;
        };
        let canvas_pt = self.to_canvas(point(px(x as f32), px(y as f32)));
        let next = hit_photo_at(&self.deck, canvas_pt, 3. / self.zoom)
            .map(|i| self.deck.layers[i].id.clone());
        if next != self.drop_target {
            self.drop_target = next;
            return true;
        }
        false
    }

    pub(crate) fn drop_exit(&mut self) -> bool {
        self.drop_target.take().is_some()
    }

    pub(crate) fn drop_media(&mut self, c: &Value) {
        self.drop_target = None;
        let ids: Vec<String> = c["media"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str().map(str::to_owned))
            .collect();
        let (Some(x), Some(y)) = (c["x"].as_f64(), c["y"].as_f64()) else {
            return;
        };
        let p = self.to_canvas(point(px(x as f32), px(y as f32)));
        let before = self.deck.clone();
        if let Some((slide, selected)) = place_media_at(&mut self.deck, &ids, p, 3. / self.zoom) {
            self.remember(before);
            self.activate(slide);
            self.select_one(Some(selected));
        }
    }

    pub(crate) fn drop_files_on_canvas(
        &mut self,
        c: &Value,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        self.drop_target = None;
        let paths = parse_paths(&c["paths"]);
        let (Some(x), Some(y)) = (c["x"].as_f64(), c["y"].as_f64()) else {
            return;
        };
        self.drop_external_paths(paths, point(px(x as f32), px(y as f32)), window, cx);
    }

    pub(crate) fn drop_external_paths(
        &mut self,
        paths: Vec<PathBuf>,
        position: Point<gpui::Pixels>,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy || paths.is_empty() {
            return;
        }
        // Dropping an .openscrl project opens it (with unsaved-changes confirmation).
        if paths.len() == 1 && paths[0].join("project.json").is_file() {
            // Defer through request_open_path via command so we have &mut Window when needed.
            self.say("Use File ▸ Open… to open another project");
            return cx.notify();
        }
        let canvas_pt = self.to_canvas(position);
        let tol = 3. / self.zoom;
        self.busy = true;
        self.say("Importing…");
        let job = cx.background_spawn(async move { probe_media_files(paths) });
        cx.spawn_in(window, async move |this, cx| {
            let (unread, found) = job.await;
            this.update_in(cx, |s, _, cx| {
                s.busy = false;
                s.message.clear();
                if !found.is_empty() {
                    s.settle(cx);
                    let before = s.deck.clone();
                    let ids = merge_into_library(&mut s.deck, found);
                    if let Some((slide, selected)) =
                        place_media_at(&mut s.deck, &ids, canvas_pt, tol)
                    {
                        s.remember(before);
                        s.activate(slide);
                        s.select_one(Some(selected));
                    }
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

    pub(crate) fn import_library_only(
        &mut self,
        c: &Value,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy {
            return;
        }
        let paths = parse_paths(&c["paths"]);
        if paths.is_empty() {
            return;
        }
        self.busy = true;
        self.say("Importing…");
        let job = cx.background_spawn(async move { probe_media_files(paths) });
        cx.spawn_in(window, async move |this, cx| {
            let (unread, found) = job.await;
            this.update_in(cx, |s, _, cx| {
                s.busy = false;
                s.message.clear();
                let before_count = s.deck.media.len();
                if !found.is_empty() {
                    s.settle(cx);
                    let before = s.deck.clone();
                    let _ = merge_into_library(&mut s.deck, found);
                    let added = s.deck.media.len().saturating_sub(before_count);
                    if added > 0 {
                        s.remember(before);
                        s.say(format!(
                            "Added {added} {} to Media",
                            if added == 1 { "item" } else { "items" }
                        ));
                    }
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

    pub(crate) fn reorder_slides(&mut self, c: &Value) {
        let ids: Vec<String> = c["order"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str().map(str::to_owned))
            .collect();
        let before = self.deck.clone();
        if let Some(next_active) = reorder_slides_by_ids(&mut self.deck, self.active, &ids) {
            self.remember(before);
            self.go(next_active);
        }
    }

    pub(crate) fn reorder_layers(&mut self, c: &Value) {
        let ids: Vec<String> = c["order"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|v| v.as_str().map(str::to_owned))
            .collect();
        let regroup = c.get("regroup").and_then(Value::as_object).and_then(|obj| {
            let id = obj.get("id").and_then(Value::as_str)?.to_owned();
            let group_id = obj
                .get("groupId")
                .and_then(Value::as_str)
                .map(str::to_owned);
            Some((id, group_id))
        });
        let before = self.deck.clone();
        let reordered = reorder_slide_layers(&mut self.deck, self.active, &ids);
        let mut regrouped = false;
        if let Some((ref id, ref group_id)) = regroup
            && let Some(idx) = self
                .deck
                .layers
                .iter()
                .position(|l| l.slide == self.active && l.id == *id)
        {
            let kind = group_id.as_deref().and_then(|g| {
                self.deck
                    .layers
                    .iter()
                    .find(|l| l.slide == self.active && l.group_id() == Some(g) && l.id != *id)
                    .and_then(|l| l.group_kind().map(str::to_owned))
            });
            let old_group = self.deck.layers[idx].group_id().map(str::to_owned);
            if old_group != *group_id {
                self.deck.layers[idx].set_group(group_id.as_deref(), kind.as_deref());
                regrouped = true;
            }
            edit::normalize_singleton_groups(&mut self.deck, self.active);
        }
        if reordered || regrouped {
            self.remember(before);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_media(id: &str, name: &str) -> Media {
        Media {
            id: id.into(),
            name: name.into(),
            path: PathBuf::from(format!("/tmp/{name}")),
            video: false,
            size: [400., 300.],
            duration: 0.,
            ..Media::default()
        }
    }

    #[test]
    fn hit_photo_at_respects_rotation_visibility_and_media_only() {
        let mut deck = Deck::new();
        let m1 = test_media("m1", "a.png");
        deck.media = Arc::new(vec![m1.clone()]);
        let mut photo = Layer::from_media(&m1, 0, 1080., 1350.);
        photo.x = 100.;
        photo.y = 100.;
        photo.w = 200.;
        photo.h = 100.;
        photo.angle = 90.; // Rotated 90 deg around center (200, 150) -> spans x=[150..250], y=[50..250].
        edit::insert_on_slide(&mut deck, photo);

        // Place a text layer right on top of the photo: hit_photo_at must ignore text!
        let text = edit::make_text(&deck, 0, None);
        edit::insert_on_slide(&mut deck, text);

        // Inside rotated photo (x=200, y=70 is inside rotated 90-deg box, outside unrotated).
        assert_eq!(hit_photo_at(&deck, [200., 70.], 3.), Some(0));
        // Outside rotated photo (x=120, y=150 is outside rotated box).
        assert_eq!(hit_photo_at(&deck, [120., 150.], 3.), None);
        // Hidden photo is ignored.
        deck.layers[0].visible = false;
        assert_eq!(hit_photo_at(&deck, [200., 70.], 3.), None);
    }

    #[test]
    fn place_media_at_replaces_photo_under_pointer_and_adds_at_drop_point() {
        let mut deck = Deck::new();
        let m1 = test_media("m1", "one.png");
        let m2 = test_media("m2", "two.png");
        deck.media = Arc::new(vec![m1.clone(), m2.clone()]);

        // Drop m1 onto empty slide 1 at (300, 400).
        let (slide, id1) = place_media_at(&mut deck, &["m1".into()], [300., 400.], 3.).unwrap();
        assert_eq!(slide, 0);
        assert_eq!(deck.layers.len(), 1);
        let l = &deck.layers[0];
        assert!(((l.x + l.w / 2.) - 300.).abs() < 0.1);
        assert!(((l.y + l.h / 2.) - 400.).abs() < 0.1);
        assert_eq!(l.asset_id(), Some("m1"));

        // Drop m2 directly onto m1's center -> replaces m1's photo in place!
        let (slide2, id2) = place_media_at(&mut deck, &["m2".into()], [300., 400.], 3.).unwrap();
        assert_eq!(slide2, 0);
        assert_eq!(id2, id1);
        assert_eq!(deck.layers.len(), 1);
        assert_eq!(deck.layers[0].asset_id(), Some("m2"));

        // Drop m1 + m2 on slide 2 empty area (world x = 1080 + 500 = 1580, y = 600).
        let (slide3, _) =
            place_media_at(&mut deck, &["m1".into(), "m2".into()], [1580., 600.], 3.).unwrap();
        assert_eq!(slide3, 1);
        assert_eq!(deck.layers.len(), 3);
        assert_eq!(deck.layers[1].slide, 1);
        assert_eq!(deck.layers[2].slide, 1);
        assert!(((deck.layers[2].x + deck.layers[2].w / 2.) - 1604.).abs() < 0.1);
    }

    #[test]
    fn reorder_slides_by_ids_moves_layers_and_tracks_active_slide() {
        let mut deck = Deck::new();
        let m1 = test_media("m1", "a.png");
        deck.media = Arc::new(vec![m1.clone()]);
        let l = Layer::from_media(&m1, 0, 1080., 1350.);
        let orig_local_x = l.x;
        edit::insert_on_slide(&mut deck, l);

        let ids: Vec<String> = deck.slides.iter().map(|s| s.id.clone()).collect();
        // Move slide 0 to index 2.
        let reordered = vec![
            ids[1].clone(),
            ids[2].clone(),
            ids[0].clone(),
            ids[3].clone(),
            ids[4].clone(),
        ];
        // Active slide was 0 -> should follow to index 2.
        let next_active = reorder_slides_by_ids(&mut deck, 0, &reordered).unwrap();
        assert_eq!(next_active, 2);
        assert_eq!(deck.slides[2].id, ids[0]);
        assert_eq!(deck.layers[0].slide, 2);
        assert!((deck.layers[0].x - (2. * 1080. + orig_local_x)).abs() < 0.1);

        // Same order is a no-op.
        assert!(reorder_slides_by_ids(&mut deck, 2, &reordered).is_none());
    }

    #[test]
    fn reorder_slide_layers_updates_only_target_slide_and_rejects_bad_orders() {
        let mut deck = Deck::new();
        let la = edit::make_text(&deck, 0, None);
        let a = edit::insert_on_slide(&mut deck, la);
        let lb = edit::make_shape(&deck, 0, "rect", None).unwrap();
        let b = edit::insert_on_slide(&mut deck, lb);
        let lc = edit::make_shape(&deck, 0, "ellipse", None).unwrap();
        let c = edit::insert_on_slide(&mut deck, lc);
        let lother = edit::make_text(&deck, 1, None);
        let other = edit::insert_on_slide(&mut deck, lother);

        // Same order is a no-op.
        assert!(!reorder_slide_layers(
            &mut deck,
            0,
            &[a.clone(), b.clone(), c.clone()]
        ));
        // Wrong count / unknown ID / duplicate ID are rejected.
        assert!(!reorder_slide_layers(&mut deck, 0, &[a.clone(), b.clone()]));
        assert!(!reorder_slide_layers(
            &mut deck,
            0,
            &[a.clone(), b.clone(), other.clone()]
        ));
        assert!(!reorder_slide_layers(
            &mut deck,
            0,
            &[a.clone(), a.clone(), c.clone()]
        ));

        // Reorder slide 0 to [c, a, b] (back-to-front).
        assert!(reorder_slide_layers(
            &mut deck,
            0,
            &[c.clone(), a.clone(), b.clone()]
        ));
        let s0: Vec<&str> = deck
            .layers
            .iter()
            .filter(|l| l.slide == 0)
            .map(|l| l.id.as_str())
            .collect();
        assert_eq!(s0, [c.as_str(), a.as_str(), b.as_str()]);
        // Slide 1 layer is untouched.
        assert_eq!(deck.layers.last().unwrap().id, other);
    }
}
