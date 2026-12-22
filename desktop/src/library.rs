//! The media library in the sidebar: removing items, and placing them in ways a click doesn't.
//! What's shown follows `MediaPanel.swift`, and the edits follow `EditorController`.
use crate::{
    Studio,
    drop::{merge_into_library, probe_media_files},
    edit,
    scene::{Deck, Kind, Layer, Media, Origin},
};
use gpui::{AppContext as _, Context, Window};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::Arc,
};

const MOST_SLIDES: usize = 100;

/// Whether a layer shows this item. One made from a file alone only knows the file.
fn shows(l: &Layer, m: &Media) -> bool {
    l.kind.media()
        && match l.asset_id() {
            Some(id) => id == m.id,
            None => !m.path.as_os_str().is_empty() && l.path == m.path,
        }
}

/// How many layers and slide backgrounds show each item.
pub struct Uses<'a> {
    by_id: HashMap<&'a str, usize>,
    by_path: HashMap<&'a Path, usize>,
}
impl<'a> Uses<'a> {
    pub fn of(deck: &'a Deck) -> Self {
        let (mut by_id, mut by_path) = (HashMap::new(), HashMap::new());
        for l in deck.layers.iter().filter(|l| l.kind.media()) {
            match l.asset_id() {
                Some(id) => *by_id.entry(id).or_default() += 1,
                None => *by_path.entry(l.path.as_path()).or_default() += 1,
            }
        }
        for id in deck.slides.iter().filter_map(|s| s.background_asset_id()) {
            *by_id.entry(id).or_default() += 1;
        }
        by_path.remove(Path::new(""));
        Self { by_id, by_path }
    }
    pub fn count(&self, m: &Media) -> usize {
        self.by_id.get(m.id.as_str()).unwrap_or(&0)
            + self.by_path.get(m.path.as_path()).unwrap_or(&0)
    }
}

/// Takes an item out of the library. Layers that show it keep their frame, crop and blend, as
/// in the Mac app, and wait for another photo. Backgrounds go back to their color.
pub fn remove(deck: &mut Deck, id: &str) -> bool {
    let Some(at) = deck.media.iter().position(|m| m.id == id) else {
        return false;
    };
    let media = Arc::make_mut(&mut deck.media).remove(at);
    for l in deck.layers.iter_mut().filter(|l| shows(l, &media)) {
        l.path = PathBuf::new();
        l.kind = Kind::Image;
        Arc::make_mut(&mut l.data)["assetId"] = Value::Null;
        l.refresh_plain();
    }
    for s in &mut deck.slides {
        if s.background_asset_id() == Some(id) {
            let mut background = (*s.background).clone();
            background["assetId"] = Value::Null;
            s.set_background(background);
        }
    }
    true
}

/// Takes out copies that older versions made of media no slide shows.
fn remove_unused_copies(deck: &mut Deck) -> usize {
    let uses = Uses::of(deck);
    let unused = |m: &&Media| m.origin == Origin::Copied && uses.count(m) == 0;
    let ids: HashSet<String> = { deck.media.iter().filter(unused) }
        .map(|m| m.id.clone())
        .collect();
    if !ids.is_empty() {
        Arc::make_mut(&mut deck.media).retain(|m| !ids.contains(&m.id));
    }
    ids.len()
}

/// How many slides a photo fills to keep its proportions. Only panoramas at least 2.4 slides wide
/// take more than one; ordinary landscape photos are cropped.
fn span_of(m: &Media, deck: &Deck) -> usize {
    let slides = (m.size[0] / m.size[1].max(1.)) / (deck.w as f32 / deck.h as f32);
    if slides >= 2.4 {
        slides.round().min(20.) as usize
    } else {
        1
    }
}

/// Gives each item slides of its own, edge to edge, in a project that's still blank. Returns how
/// many fit.
fn fill_slides(deck: &mut Deck, ids: &[String]) -> usize {
    let mut start = 0;
    for (n, id) in ids.iter().enumerate() {
        let Some(media) = deck.media.iter().find(|m| m.id == *id) else {
            continue;
        };
        let span = span_of(media, deck);
        if spread(deck, id, start, span).is_none() {
            return n;
        }
        start += span;
    }
    ids.len()
}

/// Adds a photo that fills `span` slides from `start`, with more slides if there aren't enough.
fn spread(deck: &mut Deck, id: &str, start: usize, span: usize) -> Option<String> {
    let media = deck.media.iter().find(|m| m.id == id)?.clone();
    let count = deck.slides.len();
    let end = start + span;
    if start > count || end > MOST_SLIDES {
        return None;
    }
    if end > count {
        let more = std::iter::repeat_n(None, end - count);
        let order: Vec<_> = (0..count).map(Some).chain(more).collect();
        deck.arrange(&order);
    }
    let (w, h) = (deck.w as f32, deck.h as f32);
    let mut layer = Layer::from_media(&media, start, w, h);
    layer.name = if span > 1 {
        "Panorama"
    } else if media.is_video_clip() {
        "Video"
    } else if media.video {
        "Animation"
    } else {
        "Photo"
    }
    .into();
    (layer.x, layer.y) = (start as f32 * w, 0.);
    (layer.w, layer.h) = (span as f32 * w, h);
    layer.data = Arc::new(layer.flat_json(w));
    layer.refresh_plain();
    Some(edit::insert_on_slide(deck, layer))
}

impl Studio {
    /// Starts a carousel from photos and videos opened with the app, one to a slide.
    pub(crate) fn import_as_slides(
        &mut self,
        paths: Vec<PathBuf>,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy || paths.is_empty() {
            return;
        }
        self.busy = true;
        self.say("Importing…");
        let job = cx.background_spawn(async move { probe_media_files(paths) });
        cx.spawn_in(window, async move |this, cx| {
            let (unread, found) = job.await;
            this.update_in(cx, |s, _, cx| {
                s.busy = false;
                s.dirty = true;
                cx.notify();
                if found.is_empty() {
                    return s.say("Couldn’t import those files.");
                }
                s.settle(cx);
                let before = s.deck.clone();
                let ids = merge_into_library(&mut s.deck, found);
                let placed = fill_slides(&mut s.deck, &ids);
                s.remember(before);
                s.go(0);
                s.fit();
                let count =
                    |n: usize, what: &str| format!("{n} {what}{}", if n == 1 { "" } else { "s" });
                let mut said = format!(
                    "Created {} from {}",
                    count(s.deck.slides.len(), "slide"),
                    count(placed, "item")
                );
                if placed < ids.len() {
                    said += &format!(" · projects have up to {MOST_SLIDES} slides");
                }
                if unread > 0 {
                    said += &format!(" · {unread} couldn’t be read");
                }
                s.say(said);
            })
            .ok();
        })
        .detach();
        cx.notify();
    }

    /// Runs one of the library's commands. False if it isn't one.
    pub(crate) fn library_command(
        &mut self,
        name: &str,
        c: &Value,
        window: &Window,
        cx: &mut Context<Self>,
    ) -> bool {
        let id = c["media"].as_str().unwrap_or_default();
        let before = self.deck.clone();
        match name {
            "place" if self.whole_blend() => {
                self.blend_command("blendAdd", &json!({"asset": id}), window, cx);
            }
            "place" => self.place_asset(id),
            "placeNew" => {
                if let Some(new) = edit::place_media(&mut self.deck, self.active, None, id) {
                    self.remember(before);
                    self.select_one(Some(new));
                }
            }
            "placeIn" => {
                let Some(media) = self.deck.media.iter().find(|m| m.id == id).cloned() else {
                    return true;
                };
                let frame = c["layer"].as_str().unwrap_or_default();
                let frame = self.deck.layers.iter().position(|l| l.id == frame);
                if frame.is_some_and(|i| edit::replace_photo(&mut self.deck, i, &media)) {
                    self.remember(before);
                }
            }
            "spread" => {
                let span = c["span"].as_u64().unwrap_or(0).clamp(2, 20) as usize;
                let start = self.active;
                if let Some(new) = spread(&mut self.deck, id, start, span) {
                    self.remember(before);
                    self.select_one(Some(new));
                    self.say(format!(
                        "Spread across slides {}–{}. Move it to choose what lands on each slide.",
                        start + 1,
                        start + span
                    ));
                } else {
                    self.say(format!("Projects have up to {MOST_SLIDES} slides"));
                }
            }
            "removeMedia" => {
                if remove(&mut self.deck, id) {
                    self.remember(before);
                }
            }
            "removeUnused" => {
                if remove_unused_copies(&mut self.deck) > 0 {
                    // Earlier steps still list these items, so undo goes too. It's an edit all
                    // the same, so the project has something to save.
                    self.past.clear();
                    self.future.clear();
                    self.save.forget_history();
                    self.revision += 1;
                    self.last_set = None;
                }
            }
            _ => return false,
        }
        true
    }

    /// Whether the selection is exactly one blend group.
    fn whole_blend(&self) -> bool {
        let Some(first) = self.selection.first() else {
            return false;
        };
        let Some(l) = self.deck.layers.iter().find(|l| l.id == *first) else {
            return false;
        };
        let members = edit::group_member_ids(&self.deck, l.slide, first);
        l.group_kind() == Some("blend")
            && members.len() == self.selection.len()
            && members.iter().all(|id| self.selection.contains(id))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::grids;
    use crate::scene::Format;

    fn item(id: &str, origin: Origin) -> Media {
        Media {
            id: id.into(),
            name: format!("{id}.png"),
            path: format!("/media/{id}.png").into(),
            size: [400., 100.],
            origin,
            ..Media::default()
        }
    }
    fn deck() -> Deck {
        let mut d = Deck::new();
        d.media = Arc::new(vec![
            item("a", Origin::Copied),
            item("b", Origin::Copied),
            item("c", Origin::default()),
        ]);
        d
    }

    #[test]
    fn removing_media_empties_its_frames_and_backgrounds() {
        let mut d = deck();
        for _ in 0..2 {
            edit::place_media(&mut d, 0, None, "a").unwrap();
        }
        edit::place_media(&mut d, 0, None, "b").unwrap();
        d.layers[0].crop = 2.;
        // A layer made from a file knows only the file.
        Arc::make_mut(&mut d.layers[1].data)["assetId"] = Value::Null;
        let background = json!({"kind": "image", "assetId": "a", "color": "#123456"});
        edit::set_background(&mut d, 0, &background);
        assert_eq!(Uses::of(&d).count(&d.media[0]), 3);

        let before = d.clone();
        assert!(remove(&mut d, "a") && !remove(&mut d, "a"));
        assert_eq!(d.media.len(), 2);
        assert!(d.layers[..2].iter().all(grids::is_empty_slot));
        assert_eq!((d.layers[0].crop, d.layers[2].asset_id()), (2., Some("b")));
        let left = json!({"kind": "image", "assetId": null, "color": "#123456"});
        assert_eq!(*d.slides[0].background, left);
        assert_eq!(
            (
                before.media.len(),
                Uses::of(&before).count(&before.media[0])
            ),
            (3, 3)
        );
    }

    #[test]
    fn only_unused_copies_go() {
        let mut d = deck();
        edit::place_media(&mut d, 0, None, "a").unwrap();
        assert_eq!(remove_unused_copies(&mut d), 1);
        let left: Vec<_> = d.media.iter().map(|m| &*m.id).collect();
        assert_eq!(left, ["a", "c"]);
        assert_eq!(remove_unused_copies(&mut d), 0);
    }

    #[test]
    fn spreading_fills_slides_and_adds_them() {
        let mut d = deck();
        let (w, h, count) = (d.w as f32, d.h as f32, d.slides.len());
        let id = spread(&mut d, "a", count - 1, 4).unwrap();
        assert_eq!(d.slides.len(), count + 3);
        let l = d.layers.iter().find(|l| l.id == id).unwrap();
        assert_eq!((l.slide, &*l.name), (count - 1, "Panorama"));
        assert_eq!(
            [l.x, l.y, l.w, l.h],
            [(count - 1) as f32 * w, 0., 4. * w, h]
        );
        assert_eq!(
            (l.asset_id(), l.data["width"].as_f64()),
            (Some("a"), Some(f64::from(4. * w)))
        );
        assert!(spread(&mut d, "a", 0, 101).is_none());
    }

    #[test]
    fn opened_files_get_a_slide_each_and_panoramas_more() {
        let mut d = Deck::blank(Format {
            name: "IG Portrait".into(),
            w: 1080,
            h: 1350,
        });
        let sized = |id: &str, size, mime: &str| Media {
            size,
            video: mime != "image/jpeg",
            path: format!("/media/{id}.{}", &mime[6..]).into(),
            mime: mime.into(),
            ..item(id, Origin::default())
        };
        d.media = Arc::new(vec![
            sized("photo", [3000., 2000.], "image/jpeg"),
            sized("wide", [4000., 1250.], "image/jpeg"),
            sized("clip", [1080., 1920.], "video/mp4"),
            sized("gif", [400., 400.], "image/gif"),
        ]);
        let ids: Vec<String> = d.media.iter().map(|m| m.id.clone()).collect();
        assert_eq!(fill_slides(&mut d, &ids), 4);
        assert_eq!(d.slides.len(), 7);
        let placed: Vec<_> = { d.layers.iter() }
            .map(|l| (&*l.name, l.slide, l.x / 1080., l.w / 1080., l.h))
            .collect();
        assert_eq!(
            placed,
            [
                ("Photo", 0, 0., 1., 1350.),
                ("Panorama", 1, 1., 4., 1350.),
                ("Video", 5, 5., 1., 1350.),
                ("Animation", 6, 6., 1., 1350.),
            ]
        );
        // The rest stay in the library once the project is full.
        let mut full = Deck::blank(Format {
            name: "IG Portrait".into(),
            w: 1080,
            h: 1350,
        });
        full.media = d.media.clone();
        let many = vec!["photo".to_owned(); MOST_SLIDES + 5];
        assert_eq!(fill_slides(&mut full, &many), MOST_SLIDES);
    }
}
