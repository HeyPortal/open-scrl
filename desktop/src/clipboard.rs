//! Copy, cut and paste for layers, media files, images and text, matching
//! `EditorController+Clipboard.swift` and sharing the `com.heyportal.openscrl.layer` pasteboard
//! format so the prototype and the original Mac app can paste into each other.
use crate::{
    Studio, backend, drop, edit, save,
    scene::{Deck, Kind, Layer, Media, Origin, is_video, uid},
};
use gpui::{AppContext, Context, Window};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::Arc,
};

#[derive(Clone, Debug)]
pub struct PasteAsset {
    pub id: String,
    pub name: String,
    pub path: PathBuf,
    pub video: bool,
    pub size: [f32; 2],
    pub duration: f64,
    pub origin: Origin,
    pub bookmark: Option<String>,
    pub hash: Option<String>,
}

/// Builds the JSON payload sent to `native/Clipboard.swift` for copying the group-expanded
/// selection in slide paint order.
pub fn build_copy_payload(deck: &Deck, ids: &[String], primary: Option<&str>) -> Option<Value> {
    let slide = edit::action_slide(deck, ids)?;
    let expanded = edit::expanded_to_groups(deck, slide, ids);
    if expanded.is_empty() {
        return None;
    }
    let selected: HashSet<&str> = expanded.iter().map(String::as_str).collect();
    let width = deck.w as f32;
    let layers: Vec<&Layer> = deck
        .layers
        .iter()
        .filter(|l| l.slide == slide && selected.contains(l.id.as_str()))
        .collect();
    if layers.is_empty() {
        return None;
    }

    let saved_assets: HashMap<&str, &Value> = deck
        .saved_doc
        .as_ref()
        .and_then(|d| d["assets"].as_array())
        .into_iter()
        .flatten()
        .filter_map(|a| Some((a["id"].as_str()?, a)))
        .collect();

    let mut asset_ids = HashSet::new();
    let mut assets_out = vec![];
    for l in &layers {
        let Some(aid) = l.asset_id() else { continue };
        if !asset_ids.insert(aid.to_owned()) {
            continue;
        }
        let media = deck
            .media
            .iter()
            .find(|m| m.id == aid || (!l.path.as_os_str().is_empty() && m.path == l.path));
        let path = media
            .map(|m| m.path.clone())
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| l.path.clone());
        if path.as_os_str().is_empty() {
            continue;
        }
        let asset_json = if let Some(saved) = saved_assets.get(aid) {
            (*saved).clone()
        } else if let Some(m) = media {
            let (ext, mime, content_type, media_kind) = media_type_info(&path, m.video);
            let hash = save::sha256_file(&path).unwrap_or_default();
            let size = std::fs::metadata(&path).map_or(0, |meta| meta.len());
            json!({
                "id": m.id,
                "name": m.name,
                "fileName": format!("{}.{ext}", m.id),
                "mime": mime,
                "contentType": content_type,
                "mediaKind": media_kind,
                "width": f64::from(m.size[0]),
                "height": f64::from(m.size[1]),
                "size": size,
                "hash": hash,
                "duration": m.duration,
            })
        } else {
            continue;
        };
        assets_out.push(json!({
            "asset": asset_json,
            "path": path.to_string_lossy(),
        }));
    }

    let project_id = deck
        .saved_doc
        .as_ref()
        .and_then(|d| d["id"].as_str())
        .unwrap_or("gpui-untitled");
    let layer_jsons: Vec<Value> = layers.iter().map(|l| l.flat_json(width)).collect();

    Some(json!({
        "projectID": project_id,
        "primaryID": primary,
        "layers": layer_jsons,
        "assets": assets_out,
    }))
}

fn media_type_info(
    path: &Path,
    video: bool,
) -> (&'static str, &'static str, &'static str, &'static str) {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase)
        .as_deref()
    {
        Some("jpg" | "jpeg") => ("jpg", "image/jpeg", "public.jpeg", "image"),
        Some("png") => ("png", "image/png", "public.png", "image"),
        Some("heic") => ("heic", "image/heic", "public.heic", "image"),
        Some("heif") => ("heif", "image/heif", "public.heif", "image"),
        Some("webp") => ("webp", "image/webp", "org.webmproject.webp", "image"),
        Some("tif" | "tiff") => ("tiff", "image/tiff", "public.tiff", "image"),
        Some("gif") => ("gif", "image/gif", "com.compuserve.gif", "animatedImage"),
        Some("mov") => (
            "mov",
            "video/quicktime",
            "com.apple.quicktime-movie",
            "video",
        ),
        Some("mp4" | "m4v") => ("mp4", "video/mp4", "public.mpeg-4", "video"),
        _ => (
            if video { "mp4" } else { "png" },
            if video { "video/mp4" } else { "image/png" },
            if video { "public.mpeg-4" } else { "public.png" },
            if video { "video" } else { "image" },
        ),
    }
}

/// Builds fresh `Layer` copies from flat `ProjectFile.swift` layer JSONs, remapping layer IDs,
/// group IDs and internal seam-blend targets (matching `Layer.freshCopies` in `Arrangement.swift`).
pub fn fresh_layer_copies(
    deck_w: f32,
    slide: usize,
    raw_layers: &[Value],
    media_by_id: &HashMap<String, Media>,
) -> Vec<(String, Layer)> {
    let id_map: HashMap<String, String> = raw_layers
        .iter()
        .filter_map(|v| v["id"].as_str().map(|id| (id.to_owned(), uid())))
        .collect();
    let mut group_map: HashMap<String, String> = HashMap::new();
    let mut out = Vec::with_capacity(raw_layers.len());

    for raw in raw_layers {
        let Some(old_id) = raw["id"].as_str() else {
            continue;
        };
        let new_id = id_map.get(old_id).cloned().unwrap_or_else(uid);
        let mut data = raw.clone();
        if !data.is_object() {
            continue;
        }
        let kind_str = data["kind"].as_str().unwrap_or("shape").to_owned();
        let name = data["name"].as_str().unwrap_or("Layer").to_owned();
        let local_x = data["x"].as_f64().unwrap_or(0.) as f32;
        let y = data["y"].as_f64().unwrap_or(0.) as f32;
        let w = (data["width"].as_f64().unwrap_or(100.) as f32).clamp(1., 32768.);
        let h = (data["height"].as_f64().unwrap_or(100.) as f32).clamp(1., 32768.);
        let angle = data["rotation"].as_f64().unwrap_or(0.) as f32;
        let opacity = (data["opacity"].as_f64().unwrap_or(1.) as f32).clamp(0., 1.);
        let visible = data["visible"].as_bool().unwrap_or(true);
        let locked = data["locked"].as_bool().unwrap_or(false);
        let crop = (data["cropScale"].as_f64().unwrap_or(1.) as f32).clamp(1., 20.);
        let offset = [
            (data["cropOffsetX"].as_f64().unwrap_or(0.) as f32).clamp(-0.5, 0.5),
            (data["cropOffsetY"].as_f64().unwrap_or(0.) as f32).clamp(-0.5, 0.5),
        ];

        let mut seam: Option<Arc<Value>> = None;
        if let Some(obj) = data.as_object_mut() {
            obj.insert("id".into(), json!(new_id));
            if let Some(old_group) = obj
                .get("groupId")
                .and_then(Value::as_str)
                .map(str::to_owned)
            {
                let fresh_group = group_map.entry(old_group).or_insert_with(uid).clone();
                obj.insert("groupId".into(), json!(fresh_group));
            }
            if let Some(sb) = obj.get_mut("seamBlend").and_then(Value::as_object_mut) {
                let target = sb
                    .get("targetLayerID")
                    .and_then(Value::as_str)
                    .map(str::to_owned);
                if let Some(new_target) = target.as_deref().and_then(|t| id_map.get(t)) {
                    sb.insert("targetLayerID".into(), json!(new_target));
                    sb.remove("analysis");
                    seam = Some(Arc::new(Value::Object(sb.clone())));
                } else {
                    obj.remove("seamBlend");
                }
            }
        }

        let (kind, path) = match kind_str.as_str() {
            "text" => (Kind::Text, PathBuf::new()),
            "shape" => (Kind::Shape, PathBuf::new()),
            "image" | "video" => {
                let media = data["assetId"]
                    .as_str()
                    .and_then(|aid| media_by_id.get(aid));
                match media {
                    Some(m) => (
                        if m.video { Kind::Video } else { Kind::Image },
                        m.path.clone(),
                    ),
                    None => (
                        if kind_str == "video" {
                            Kind::Video
                        } else {
                            Kind::Image
                        },
                        PathBuf::new(),
                    ),
                }
            }
            _ => continue,
        };

        let mut layer = Layer::from_data(kind, name, slide, [local_x, y, w, h], deck_w, data);
        layer.id = new_id;
        layer.path = path;
        layer.visible = visible;
        layer.locked = locked;
        layer.angle = angle;
        layer.opacity = opacity;
        layer.crop = crop;
        layer.offset = offset;
        layer.seam = seam;
        layer.refresh_plain();
        out.push((old_id.to_owned(), layer));
    }
    out
}

/// Pastes decoded clipboard layers onto `slide`, merging any missing media assets into
/// `deck.media` (deduplicating by ID, SHA-256 hash or path). Returns `(pasted_ids, primary_id)`.
pub fn paste_layers(
    deck: &mut Deck,
    slide: usize,
    raw_layers: &[Value],
    primary_id: Option<&str>,
    imported_assets: Vec<PasteAsset>,
    local_center: Option<[f32; 2]>,
) -> (Vec<String>, Option<String>) {
    if slide >= deck.slides.len() || raw_layers.is_empty() {
        return (vec![], None);
    }

    // Build hash index for existing media so cross-project pastes deduplicate cleanly.
    let mut media_list = (*deck.media).clone();
    let mut asset_remap: HashMap<String, String> = HashMap::new();
    let mut existing_hashes: HashMap<String, String> = HashMap::new();
    if let Some(doc) = &deck.saved_doc
        && let Some(arr) = doc["assets"].as_array()
    {
        for a in arr {
            if let (Some(id), Some(h)) = (a["id"].as_str(), a["hash"].as_str())
                && !h.is_empty()
            {
                existing_hashes.insert(h.to_owned(), id.to_owned());
            }
        }
    }
    // Reading every file takes a while, so only when one may be a copy of them.
    let missing = |a: &PasteAsset| !media_list.iter().any(|m| m.id == a.id);
    let hashed = imported_assets.iter().any(missing);
    for m in media_list.iter().filter(|_| hashed) {
        if !existing_hashes.values().any(|id| id == &m.id)
            && let Ok(h) = save::sha256_file(&m.path)
        {
            existing_hashes.entry(h).or_insert_with(|| m.id.clone());
        }
    }

    for a in imported_assets {
        if media_list.iter().any(|m| m.id == a.id) {
            asset_remap.insert(a.id.clone(), a.id);
            continue;
        }
        let hash = a
            .hash
            .filter(|h| !h.is_empty())
            .or_else(|| save::sha256_file(&a.path).ok());
        if let Some(h) = &hash
            && let Some(existing_id) = existing_hashes.get(h)
        {
            asset_remap.insert(a.id, existing_id.clone());
            continue;
        }
        if let Some(existing) = media_list.iter().find(|m| m.path == a.path) {
            asset_remap.insert(a.id, existing.id.clone());
            continue;
        }
        let new_id = uid();
        if let Some(h) = hash {
            existing_hashes.insert(h, new_id.clone());
        }
        media_list.push(Media {
            id: new_id.clone(),
            name: a.name,
            video: a.video,
            size: a.size,
            duration: a.duration,
            origin: a.origin,
            mime: save::media_types(&a.path, a.video).0.into(),
            bytes: std::fs::metadata(&a.path).map_or(0, |m| m.len()),
            path: a.path,
            bookmark: a.bookmark,
        });
        asset_remap.insert(a.id, new_id);
    }

    // Apply asset remapping to the raw layers before constructing fresh copies.
    let remapped_raw: Vec<Value> = raw_layers
        .iter()
        .map(|raw| {
            let mut v = raw.clone();
            if let Some(aid) = v["assetId"].as_str()
                && let Some(mapped) = asset_remap.get(aid)
                && let Some(obj) = v.as_object_mut()
            {
                obj.insert("assetId".into(), json!(mapped));
            }
            v
        })
        .collect();

    let media_by_id: HashMap<String, Media> = media_list
        .iter()
        .map(|m| (m.id.clone(), m.clone()))
        .collect();
    let mut copies = fresh_layer_copies(deck.w as f32, slide, &remapped_raw, &media_by_id);
    if copies.is_empty() {
        return (vec![], None);
    }

    let slide_left = slide as f32 * deck.w as f32;
    if let Some([cx, cy]) = local_center {
        if let Some(bounds) = edit::union_bounds(copies.iter().map(|(_, l)| l)) {
            let dx = slide_left + cx - (bounds[0] + bounds[2] / 2.);
            let dy = cy - (bounds[1] + bounds[3] / 2.);
            for (_, l) in &mut copies {
                l.x += dx;
                l.y += dy;
            }
        }
    } else {
        // Match EditorController+Clipboard.swift: offset +24,+24 only if a layer on this slide
        // already occupies the exact same position; otherwise paste in place.
        let overlaps_exact = copies.iter().any(|(_, copy)| {
            deck.layers.iter().any(|existing| {
                existing.slide == slide
                    && (existing.x - copy.x).abs() < 0.01
                    && (existing.y - copy.y).abs() < 0.01
            })
        });
        if overlaps_exact {
            for (_, l) in &mut copies {
                l.x += 24.;
                l.y += 24.;
            }
        }
    }

    deck.media = Arc::new(media_list);
    let mut pasted_ids = Vec::with_capacity(copies.len());
    let mut mapped_primary = None;
    for (old_id, layer) in copies {
        let new_id = edit::insert_on_slide(deck, layer);
        if primary_id == Some(old_id.as_str()) {
            mapped_primary = Some(new_id.clone());
        }
        pasted_ids.push(new_id);
    }
    if mapped_primary.is_none() {
        mapped_primary = pasted_ids.last().cloned();
    }
    (pasted_ids, mapped_primary)
}

/// Pastes plain text onto `slide`, matching `EditorController+Clipboard.swift` (72pt weight 600).
pub fn paste_text_layer(
    deck: &mut Deck,
    slide: usize,
    text: &str,
    local_center: Option<[f32; 2]>,
) -> Option<String> {
    if slide >= deck.slides.len() || text.is_empty() {
        return None;
    }
    let values = json!({
        "name": "Text",
        "text": text,
        "fontSize": 72.0,
        "fontWeight": 600,
    });
    let mut layer = edit::make_text(deck, slide, values.as_object());
    if let Some([cx, cy]) = local_center {
        let left = slide as f32 * deck.w as f32;
        layer.x = left + cx - layer.w / 2.;
        layer.y = cy - layer.h / 2.;
    }
    Some(edit::insert_on_slide(deck, layer))
}

#[cfg(target_os = "macos")]
mod native {
    use serde_json::Value;
    use std::ffi::c_void;

    unsafe extern "C" {
        fn studio_copy_layers(json: *const u8, len: usize) -> bool;
        fn studio_read_pasteboard(
            target: *mut c_void,
            receive: extern "C" fn(*mut c_void, *const u8, usize),
        ) -> bool;
    }

    pub fn copy_layers(payload: &Value) -> bool {
        let text = payload.to_string();
        // SAFETY: Main thread; pointer and length describe `text`.
        unsafe { studio_copy_layers(text.as_ptr(), text.len()) }
    }

    pub fn read_pasteboard() -> Option<Value> {
        extern "C" fn receive(target: *mut c_void, data: *const u8, len: usize) {
            // SAFETY: `target` is the Vec below, and Swift's buffer lives for this call.
            unsafe {
                (*target.cast::<Vec<u8>>())
                    .extend_from_slice(std::slice::from_raw_parts(data, len));
            }
        }
        let mut out = Vec::<u8>::new();
        let target = (&raw mut out).cast();
        // SAFETY: Main thread; Swift writes UTF-8 JSON into `out` before returning.
        if !unsafe { studio_read_pasteboard(target, receive) } {
            return None;
        }
        serde_json::from_slice(&out).ok()
    }
}

#[cfg(not(target_os = "macos"))]
mod native {
    use serde_json::{Value, json};
    use std::cell::RefCell;

    thread_local! {
        static LOCAL: RefCell<Option<Value>> = const { RefCell::new(None) };
    }

    pub fn copy_layers(payload: &Value) -> bool {
        LOCAL.with(|cell| {
            *cell.borrow_mut() = Some(json!({
                "kind": "layers",
                "primaryID": payload["primaryID"],
                "layers": payload["layers"],
                "assets": payload["assets"],
            }));
        });
        true
    }

    pub fn read_pasteboard() -> Option<Value> {
        LOCAL.with(|cell| cell.borrow().clone())
    }
}

impl Studio {
    pub(crate) fn copy_selection(&mut self) {
        if self.selection.is_empty() {
            return;
        }
        if let Some(payload) =
            build_copy_payload(&self.deck, &self.selection, self.selected.as_deref())
        {
            native::copy_layers(&payload);
        }
    }

    pub(crate) fn cut_selection(&mut self) {
        if self.selection.is_empty() {
            return;
        }
        self.copy_selection();
        self.delete();
    }

    pub(crate) fn paste_clipboard(&mut self, window: &Window, cx: &mut Context<Self>) {
        let Some(payload) = native::read_pasteboard() else {
            return;
        };
        let slide = self.active;
        match payload["kind"].as_str() {
            Some("layers") => {
                let raw_layers = payload["layers"].as_array().cloned().unwrap_or_default();
                if raw_layers.is_empty() {
                    return;
                }
                let primary_id = payload["primaryID"].as_str().map(str::to_owned);
                let raw_assets = payload["assets"].as_array().cloned().unwrap_or_default();
                let mut imported = vec![];
                for entry in raw_assets {
                    let asset = entry.get("asset").unwrap_or(&entry);
                    let Some(id) = asset["id"].as_str() else {
                        continue;
                    };
                    let Some(path_str) = entry["path"].as_str() else {
                        continue;
                    };
                    let path = PathBuf::from(path_str);
                    if !path.is_file() {
                        continue;
                    }
                    let video = asset["mediaKind"].as_str().is_some_and(|k| k != "image")
                        || is_video(&path);
                    let mut size = [
                        asset["width"].as_f64().unwrap_or(0.) as f32,
                        asset["height"].as_f64().unwrap_or(0.) as f32,
                    ];
                    let mut duration = asset["duration"].as_f64().unwrap_or(0.);
                    if size[0] <= 0. || size[1] <= 0. {
                        if let Some((probed, dur)) = backend::size(&path, video) {
                            size = probed;
                            if duration <= 0. {
                                duration = dur;
                            }
                        } else {
                            size = [self.deck.w as f32, self.deck.h as f32];
                        }
                    }
                    let name = asset["name"]
                        .as_str()
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned)
                        .unwrap_or_else(|| {
                            path.file_name()
                                .unwrap_or_default()
                                .to_string_lossy()
                                .into_owned()
                        });
                    let hash = asset["hash"].as_str().map(str::to_owned);
                    imported.push(PasteAsset {
                        id: id.to_owned(),
                        name,
                        path,
                        video: video || duration > 0.,
                        size,
                        duration,
                        // Media copied from another project keeps its link to the original.
                        origin: match Origin::of(asset) {
                            origin if origin.linked() => origin,
                            _ => Origin::Pasted,
                        },
                        bookmark: asset["origin"]["bookmark"].as_str().map(Into::into),
                        hash,
                    });
                }
                let before = self.deck.clone();
                let (pasted, mapped_primary) = paste_layers(
                    &mut self.deck,
                    slide,
                    &raw_layers,
                    primary_id.as_deref(),
                    imported,
                    None,
                );
                if !pasted.is_empty() {
                    self.remember(before);
                    self.select_layers(pasted, mapped_primary.as_deref());
                }
            }
            Some("files") => {
                let paths: Vec<PathBuf> = payload["paths"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|v| v.as_str().map(PathBuf::from))
                    .collect();
                if paths.is_empty() {
                    return;
                }
                self.paste_media_files(paths, slide, window, cx);
            }
            Some("image") => {
                let Some(path) = payload["path"].as_str().map(PathBuf::from) else {
                    return;
                };
                if !path.is_file() {
                    return;
                }
                let name = payload["name"]
                    .as_str()
                    .unwrap_or("Pasted Image")
                    .to_owned();
                let Some(mut media) = Media::read(path) else {
                    self.say("That image couldn't be opened");
                    return;
                };
                media.name = name;
                let before = self.deck.clone();
                let ids = drop::merge_into_library(&mut self.deck, vec![media]);
                if let Some(m) = ids
                    .first()
                    .and_then(|id| self.deck.media.iter().find(|m| m.id == *id))
                    .cloned()
                {
                    let id = self.insert(&m, slide);
                    self.remember(before);
                    self.select_one(Some(id));
                }
            }
            Some("text") => {
                let Some(text) = payload["text"].as_str().filter(|s| !s.is_empty()) else {
                    return;
                };
                let before = self.deck.clone();
                if let Some(id) = paste_text_layer(&mut self.deck, slide, text, None) {
                    self.remember(before);
                    self.select_one(Some(id));
                }
            }
            _ => {}
        }
    }

    fn paste_media_files(
        &mut self,
        paths: Vec<PathBuf>,
        slide: usize,
        window: &Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy || paths.is_empty() {
            return;
        }
        self.busy = true;
        self.say("Importing…");
        let job = cx.background_spawn(async move { drop::probe_media_files(paths) });
        cx.spawn_in(window, async move |this, cx| {
            let (unread, found) = job.await;
            this.update_in(cx, |s, _, cx| {
                s.busy = false;
                s.message.clear();
                if !found.is_empty() {
                    s.settle(cx);
                    let before = s.deck.clone();
                    let ids = drop::merge_into_library(&mut s.deck, found);
                    let mut pasted = vec![];
                    let target = slide.min(s.deck.slides.len().saturating_sub(1));
                    for id in ids {
                        if let Some(m) = s.deck.media.iter().find(|m| m.id == id).cloned() {
                            pasted.push(s.insert(&m, target));
                        }
                    }
                    if !pasted.is_empty() {
                        s.remember(before);
                        s.select_layers(pasted, None);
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
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn temp_png(name: &str, bytes: &[u8]) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("scrl-clip-test-{}", uid()));
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join(name);
        fs::write(&path, bytes).unwrap();
        path
    }

    #[test]
    fn copy_and_paste_remaps_ids_groups_blends_and_offsets_on_overlap() {
        let mut deck = Deck::new();
        let p1 = temp_png("a.png", b"image-bytes-one");
        let m1 = Media {
            id: "m1".into(),
            name: "a.png".into(),
            path: p1.clone(),
            video: false,
            size: [800., 600.],
            duration: 0.,
            ..Media::default()
        };
        deck.media = Arc::new(vec![m1.clone()]);
        let mut a = Layer::from_media(&m1, 0, deck.w as f32, deck.h as f32);
        a.id = "l1".into();
        a.set_group(Some("g1"), Some("blend"));
        let mut b = Layer::from_media(&m1, 0, deck.w as f32, deck.h as f32);
        b.id = "l2".into();
        b.x += 100.;
        b.set_group(Some("g1"), Some("blend"));
        b.seam = Some(Arc::new(json!({
            "version": 2,
            "targetLayerID": "l1",
            "edge": "left",
            "analysis": {"score": 1},
        })));
        edit::insert_on_slide(&mut deck, a);
        edit::insert_on_slide(&mut deck, b);

        // Copying one member expands to the whole group.
        let payload = build_copy_payload(&deck, &["l2".into()], Some("l2")).unwrap();
        let raw_layers = payload["layers"].as_array().unwrap();
        assert_eq!(raw_layers.len(), 2);

        // Paste onto same slide -> offsets +24,+24, fresh IDs, fresh shared group ID, remapped seam.
        let (pasted, primary) = paste_layers(&mut deck, 0, raw_layers, Some("l2"), vec![], None);
        assert_eq!(pasted.len(), 2);
        assert_eq!(primary.as_deref(), Some(pasted[1].as_str()));
        let orig0_pos = {
            let orig0 = deck.layers.iter().find(|l| l.id == "l1").unwrap();
            (orig0.x, orig0.y)
        };
        let copy0 = deck.layers.iter().find(|l| l.id == pasted[0]).unwrap();
        let copy1 = deck.layers.iter().find(|l| l.id == pasted[1]).unwrap();
        assert!((copy0.x - (orig0_pos.0 + 24.)).abs() < 0.01);
        assert!((copy0.y - (orig0_pos.1 + 24.)).abs() < 0.01);
        assert_ne!(copy0.group_id(), Some("g1"));
        assert_eq!(copy0.group_id(), copy1.group_id());
        assert_eq!(copy1.target(), Some(copy0.id.as_str()));
        assert!(copy1.seam.as_ref().unwrap().get("analysis").is_none());

        // Paste onto empty slide 1 -> stays in place (same slide-local x/y, no +24 offset).
        let (pasted2, _) = paste_layers(&mut deck, 1, raw_layers, Some("l2"), vec![], None);
        let s1_copy = deck.layers.iter().find(|l| l.id == pasted2[0]).unwrap();
        assert_eq!(s1_copy.slide, 1);
        assert!(((s1_copy.x - deck.w as f32) - orig0_pos.0).abs() < 0.01);
        assert!((s1_copy.y - orig0_pos.1).abs() < 0.01);

        let _ = fs::remove_dir_all(p1.parent().unwrap());
    }

    #[test]
    fn cross_project_paste_imports_and_deduplicates_media_by_hash() {
        let p1 = temp_png("one.png", b"same-bytes");
        let p2 = temp_png("dup.png", b"same-bytes");
        let mut target = Deck::new();
        let raw = vec![json!({
            "id": "src1",
            "kind": "image",
            "name": "Photo",
            "x": 100.0,
            "y": 100.0,
            "width": 300.0,
            "height": 200.0,
            "assetId": "foreign-a",
        })];
        let imported = vec![PasteAsset {
            id: "foreign-a".into(),
            name: "one.png".into(),
            path: p1.clone(),
            video: false,
            size: [800., 600.],
            duration: 0.,
            origin: Origin::Pasted,
            bookmark: None,
            hash: None,
        }];
        let (first, _) = paste_layers(&mut target, 0, &raw, Some("src1"), imported, None);
        assert_eq!(target.media.len(), 1);
        let first_aid = target
            .layers
            .iter()
            .find(|l| l.id == first[0])
            .unwrap()
            .asset_id()
            .unwrap()
            .to_owned();

        // Pasting again with a different asset ID & file path but identical content hash reuses the asset.
        let imported_dup = vec![PasteAsset {
            id: "foreign-b".into(),
            name: "dup.png".into(),
            path: p2.clone(),
            video: false,
            size: [800., 600.],
            duration: 0.,
            origin: Origin::Pasted,
            bookmark: None,
            hash: None,
        }];
        let mut raw2 = raw.clone();
        raw2[0]["assetId"] = json!("foreign-b");
        let (second, _) = paste_layers(&mut target, 1, &raw2, Some("src1"), imported_dup, None);
        assert_eq!(target.media.len(), 1);
        let second_aid = target
            .layers
            .iter()
            .find(|l| l.id == second[0])
            .unwrap()
            .asset_id()
            .unwrap();
        assert_eq!(second_aid, first_aid);

        let _ = fs::remove_dir_all(p1.parent().unwrap());
        let _ = fs::remove_dir_all(p2.parent().unwrap());
    }

    #[test]
    fn paste_text_uses_mac_clipboard_defaults() {
        let mut deck = Deck::new();
        let id = paste_text_layer(&mut deck, 0, "Hello world", None).unwrap();
        let l = deck.layers.iter().find(|l| l.id == id).unwrap();
        assert_eq!(l.kind, Kind::Text);
        assert_eq!(l.data["text"], json!("Hello world"));
        assert_eq!(l.data["fontSize"], json!(72.0));
        assert_eq!(l.data["fontWeight"], json!(600));
    }
}
