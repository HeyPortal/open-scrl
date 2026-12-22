//! Media linked from the Photos library or from files elsewhere: adding it, getting originals
//! from Photos when a slide needs them, and noticing when an original can't be found.
use crate::{
    Studio,
    backend::{self, Trouble},
    drop::merge_into_library,
    library, save,
    scene::{Deck, Kind, Media, Origin, is_video, uid},
};
use gpui::{AppContext as _, Context, Window};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
    sync::Arc,
};

/// Photos items fetched at once.
const AT_ONCE: usize = 3;
const NO_ACCESS: &str = "Open-SCRL needs access to your Photos library. Allow it in System Settings ▸ Privacy & Security ▸ Photos.";

/// What is known about linked originals. Starts over with every project.
#[derive(Default)]
pub struct Links {
    /// Which project this is about, so late answers for an earlier one are ignored.
    job: u64,
    checked: bool,
    /// The document last looked through for items to fetch.
    seen: Option<u64>,
    fetching: HashSet<String>,
    /// Photos items that couldn't be read. Tried again when the app is next activated.
    failed: HashSet<String>,
    /// Links whose original is gone.
    missing: HashSet<String>,
    /// Blends to match when the photos they join are here.
    unmatched: Vec<String>,
}

impl Links {
    /// Another project opened.
    pub fn reset(&mut self) {
        *self = Self {
            job: self.job + 1,
            ..Self::default()
        };
    }

    /// The document may need items it didn't before.
    pub fn look_again(&mut self) {
        self.seen = None;
    }

    pub fn match_later(&mut self, ids: Vec<String>) {
        self.unmatched.extend(ids);
    }
}

impl Media {
    /// Reads what a file is, unless it can't be opened.
    pub fn read(path: PathBuf) -> Option<Self> {
        let video = is_video(&path);
        let (size, duration) = backend::size(&path, video)?;
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        // An animated PNG or WebP plays too.
        let video = video || duration > 0.;
        let transient = is_transient(&path);
        Some(Self {
            id: uid(),
            name: name.into_owned(),
            video,
            size,
            duration,
            bookmark: (!transient).then(|| backend::bookmark(&path)).flatten(),
            mime: save::media_types(&path, video).0.into(),
            bytes: fs::metadata(&path).map_or(0, |m| m.len()),
            origin: if transient {
                Origin::Pasted
            } else {
                Origin::File(path.clone())
            },
            path,
        })
    }
}

/// Files that won't last or aren't the user's to link: temporary and cache folders, app
/// containers, the Trash and project packages. The same ones as `MediaImporter.isTransient`.
fn is_transient(path: &Path) -> bool {
    let full = path.canonicalize().unwrap_or_else(|_| path.into());
    let temporary = std::env::temp_dir();
    if full.starts_with(temporary.canonicalize().unwrap_or(temporary)) {
        return true;
    }
    let full = full.to_string_lossy();
    let starts = [
        "/private/var/folders/",
        "/var/folders/",
        "/private/tmp/",
        "/tmp/",
    ];
    let inside = [
        "/Library/Caches/",
        "/Library/Containers/",
        "/.Trash/",
        "/.Trashes/",
        ".openscrl/",
    ];
    starts.iter().any(|p| full.starts_with(p)) || inside.iter().any(|p| full.contains(p))
}

/// Media that a slide shows, in a layer or as its background.
fn used(deck: &Deck) -> HashSet<&str> {
    let layers = deck.layers.iter().filter(|l| l.kind.media());
    let backgrounds = deck.slides.iter().filter_map(|s| s.background_asset_id());
    layers
        .filter_map(|l| l.asset_id())
        .chain(backgrounds)
        .collect()
}

/// Photos items on slides that haven't been fetched, as asset and Photos IDs.
fn wanted(deck: &Deck) -> Vec<(String, String)> {
    let absent = |m: &&Media| m.path.as_os_str().is_empty();
    if !deck.media.iter().any(|m| absent(&m)) {
        return vec![];
    }
    let used = used(deck);
    let on_slide = |m: &&Media| absent(m) && used.contains(m.id.as_str());
    { deck.media.iter().filter(on_slide) }
        .filter_map(|m| match &m.origin {
            Origin::Photos(photo) if !photo.is_empty() => Some((m.id.clone(), photo.clone())),
            _ => None,
        })
        .collect()
}

/// Points media, and the layers that show it, at files that were just found.
fn set_paths(deck: &mut Deck, found: &HashMap<String, PathBuf>) {
    if !deck.media.iter().any(|m| found.contains_key(&m.id)) {
        return;
    }
    for m in Arc::make_mut(&mut deck.media) {
        if let Some(path) = found.get(&m.id) {
            m.path.clone_from(path);
        }
    }
    let video: HashMap<&str, bool> = deck
        .media
        .iter()
        .map(|m| (m.id.as_str(), m.video))
        .collect();
    for l in deck.layers.iter_mut().filter(|l| l.kind.media()) {
        let id = l.asset_id().unwrap_or_default();
        if let (Some(path), Some(video)) = (found.get(id), video.get(id)) {
            l.path.clone_from(path);
            l.kind = if *video { Kind::Video } else { Kind::Image };
            l.refresh_plain();
        }
    }
}

/// Gets Photos originals a save should store. Never asks for access, as in the Mac app.
pub fn fetch_for_save(deck: &mut Deck, folder: Option<&Path>) {
    let wanted = wanted(deck);
    let Some(folder) = folder.filter(|_| !wanted.is_empty() && backend::photos_access()) else {
        return;
    };
    let fetch = |(id, photo): (String, String)| {
        let file = backend::photos_fetch(&photo, folder, &format!("{id}-save")).ok()?;
        Some((id, file))
    };
    let found = wanted.into_iter().filter_map(fetch).collect();
    set_paths(deck, &found);
}

/// How the sidebar marks an item. The same rules as the Mac app's `storage(of:used:)`.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn storage(links: &Links, m: &Media, used: bool) -> &'static str {
    let here = !m.path.as_os_str().is_empty();
    let lost = match m.origin {
        Origin::Photos(_) => {
            !here && (links.missing.contains(&m.id) || links.failed.contains(&m.id))
        }
        _ => !here || links.missing.contains(&m.id),
    };
    match m.origin {
        _ if lost => "missing",
        Origin::Pasted if !used => "notSaved",
        Origin::File(_) | Origin::Photos(_) if !used => "linked",
        _ => "stored",
    }
}

/// Splits picked media into new items and ones the library has, by their contents. Those come
/// with the file that was picked, in case the library's own can't be read.
fn sort_picked(deck: &Deck, picked: Vec<Media>) -> (Vec<Media>, HashMap<String, PathBuf>) {
    let records = deck.saved_doc.as_ref().and_then(|d| d["assets"].as_array());
    let saved: HashMap<&str, &str> = { records.into_iter().flatten() }
        .filter_map(|a| {
            Some((
                a["id"].as_str()?,
                a["hash"].as_str().filter(|h| !h.is_empty())?,
            ))
        })
        .collect();
    let length = |p: &Path| fs::metadata(p).map(|m| m.len()).ok();
    // Only files of the same length are worth reading.
    let same = |m: &Media, len: Option<u64>, hash: &str| match saved.get(m.id.as_str()) {
        Some(known) => *known == hash,
        None => {
            len.is_some()
                && length(&m.path) == len
                && save::sha256_file(&m.path).is_ok_and(|h| h == hash)
        }
    };
    let (mut new, mut known): (Vec<Media>, HashMap<_, _>) = (vec![], HashMap::new());
    for m in picked {
        let (len, hash) = (length(&m.path), save::sha256_file(&m.path));
        let Ok(hash) = hash else { continue };
        let mut all = deck.media.iter().chain(&new);
        if let Some(id) = all.find(|o| same(o, len, &hash)).map(|o| o.id.clone()) {
            known.insert(id, m.path);
        } else {
            new.push(m);
        }
    }
    (new, known)
}

/// Where an original turned out to be.
#[derive(Debug, PartialEq)]
struct Place {
    path: PathBuf,
    bookmark: Option<String>,
}
impl Place {
    /// Takes a moment, so not for the main thread.
    fn new(path: PathBuf) -> Self {
        Self {
            bookmark: backend::bookmark(&path),
            path,
        }
    }
}

/// Where a bookmark says a file is now, when that's not where it was. The Trash doesn't count.
fn moved(m: &Media, original: &Path) -> Option<PathBuf> {
    let now = backend::bookmarked(m.bookmark.as_deref()?)?;
    let real = |p: &Path| p.canonicalize().unwrap_or_else(|_| p.into());
    let trashed = now.components().any(|c| c.as_os_str() == ".Trash");
    (!trashed && real(&now) != real(original)).then_some(now)
}

/// What checking the links found out.
#[derive(Default)]
struct Checked {
    missing: HashSet<String>,
    /// Files that are back where they were.
    found: HashMap<String, PathBuf>,
    /// Files that are somewhere else now, with where they were.
    moved: HashMap<String, (Origin, Place)>,
}

fn check(media: &[Media], project: Option<&Path>) -> Checked {
    let mut out = Checked::default();
    let mut photos = vec![];
    for m in media {
        let here = !m.path.as_os_str().is_empty();
        let stored = here && project.is_some_and(|p| m.path.starts_with(p));
        match &m.origin {
            Origin::Photos(photo) if !here => photos.push((m.id.clone(), photo.clone())),
            Origin::File(original) => {
                let id = m.id.clone();
                if let Some(now) = moved(m, original) {
                    let place = Place {
                        bookmark: backend::bookmark(&now).or_else(|| m.bookmark.clone()),
                        path: now,
                    };
                    out.moved.insert(id, (m.origin.clone(), place));
                } else if stored || here && m.path.is_file() {
                } else if original.is_file() {
                    out.found.insert(id, original.clone());
                } else {
                    out.missing.insert(id);
                }
            }
            _ => {}
        }
    }
    let (ids, photos): (Vec<_>, Vec<_>) = photos.into_iter().unzip();
    if !photos.is_empty() {
        let gone = { ids.into_iter().zip(backend::photos_check(&photos)) }
            .filter(|(_, exists)| *exists == Some(false));
        out.missing.extend(gone.map(|(id, _)| id));
    }
    out
}

/// A missing original and others from the same folder, where the user says the first one is.
/// The others have to be the same file.
fn locate(
    deck: &Deck,
    missing: &HashSet<String>,
    id: &str,
    chosen: PathBuf,
) -> Vec<(String, Place)> {
    let records = deck.saved_doc.as_ref().and_then(|d| d["assets"].as_array());
    let hash = |id: &str| {
        let mut all = records.into_iter().flatten();
        all.find(|a| a["id"] == id)
            .and_then(|a| a["hash"].as_str())
            .filter(|h| !h.is_empty())
    };
    let folder = chosen.parent().map(Path::to_path_buf).unwrap_or_default();
    let others = deck.media.iter().filter_map(|m| {
        let Origin::File(was) = &m.origin else {
            return None;
        };
        let file = folder.join(was.file_name()?);
        let same = m.id != id
            && missing.contains(&m.id)
            && file.is_file()
            && save::sha256_file(&file).ok().as_deref() == hash(&m.id);
        same.then(|| (m.id.clone(), Place::new(file)))
    });
    let others: Vec<_> = others.collect();
    let mut found = vec![(id.to_owned(), Place::new(chosen))];
    found.extend(others);
    found
}

impl Studio {
    /// Every version of the document there is: this one, the undo history and what edits in
    /// progress started from.
    pub(crate) fn every_deck(&mut self) -> impl Iterator<Item = &mut Deck> {
        let typing = self.typing.iter_mut().map(|t| &mut t.before);
        let dragging = self.drag.iter_mut().map(|d| &mut d.before);
        std::iter::once(&mut self.deck)
            .chain(&mut self.past)
            .chain(&mut self.future)
            .chain(typing)
            .chain(dragging)
    }

    fn found(&mut self, found: &HashMap<String, PathBuf>) {
        if found.is_empty() {
            return;
        }
        for id in found.keys() {
            self.links.missing.remove(id);
            self.links.failed.remove(id);
        }
        for deck in self.every_deck() {
            set_paths(deck, found);
        }
        // Pictures change but the document doesn't, so there's nothing new to save.
        self.revision += 1;
        self.dirty = true;
    }

    /// Looks for linked originals again, as when a drive may be back or Photos access is new.
    pub(crate) fn check_links(&mut self, window: &Window, cx: &mut Context<Self>) {
        self.links.checked = true;
        if backend::photos_access() {
            self.links.failed.clear();
            self.links.seen = None;
        }
        let (media, project) = (self.deck.media.clone(), self.deck.project.clone());
        if media.iter().all(|m| !m.origin.linked()) {
            return;
        }
        let (job, then) = (self.links.job, media.clone());
        let work = cx.background_spawn(async move { check(&media, project.as_deref()) });
        cx.spawn_in(window, async move |this, cx| {
            let mut checked = work.await;
            this.update_in(cx, |s, _, cx| {
                if s.links.job != job {
                    return;
                }
                // Something located while this was looking is right already.
                let was: HashMap<_, _> = then.iter().map(|m| (&*m.id, &m.origin)).collect();
                let changed = |m: &&Media| was.get(&*m.id).is_none_or(|o| **o != m.origin);
                for m in s.deck.media.iter().filter(changed) {
                    checked.found.remove(&m.id);
                    checked.missing.remove(&m.id);
                    if s.links.missing.contains(&m.id) {
                        checked.missing.insert(m.id.clone());
                    }
                }
                s.dirty |= s.links.missing != checked.missing;
                s.panels_stale(s.links.missing != checked.missing);
                s.links.missing = checked.missing;
                s.found(&checked.found);
                s.follow(&checked.moved);
                cx.notify();
            })
            .ok();
        })
        .detach();
        cx.notify();
    }

    /// Starts getting the Photos originals that slides need.
    pub(crate) fn fetch_links(&mut self, window: &Window, cx: &mut Context<Self>) {
        if !self.links.checked {
            self.check_links(window, cx);
        }
        if self.links.seen == Some(self.revision) || self.links.fetching.len() >= AT_ONCE {
            return;
        }
        let links = &self.links;
        let idle = |id: &String| !links.fetching.contains(id) && !links.failed.contains(id);
        let mut next: Vec<_> = { wanted(&self.deck).into_iter() }
            .filter(|(id, _)| idle(id))
            .collect();
        let room = AT_ONCE - links.fetching.len();
        if next.len() <= room {
            self.links.seen = Some(self.revision);
        }
        next.truncate(room);
        if next.is_empty() {
            return;
        }
        let Ok(folder) = self.save.undo_dir() else {
            return;
        };
        let job = self.links.job;
        for (id, photo) in next {
            self.links.fetching.insert(id.clone());
            let (folder, name) = (folder.clone(), id.clone());
            let work =
                cx.background_spawn(async move { backend::photos_fetch(&photo, &folder, &name) });
            cx.spawn_in(window, async move |this, cx| {
                let result = work.await;
                this.update_in(cx, |s, window, cx| {
                    if s.links.job != job {
                        return;
                    }
                    s.links.fetching.remove(&id);
                    s.links.seen = None;
                    match result {
                        Ok(path) => {
                            s.found(&HashMap::from([(id, path)]));
                            s.save.auto.store_again();
                            let blends = std::mem::take(&mut s.links.unmatched);
                            if !blends.is_empty() {
                                s.match_blends(blends, true, window, cx);
                            }
                        }
                        Err(trouble) => s.not_fetched(id, trouble),
                    }
                    cx.notify();
                })
                .ok();
            })
            .detach();
        }
    }

    fn not_fetched(&mut self, id: String, trouble: Trouble) {
        let name = { self.deck.media.iter() }.find(|m| m.id == id);
        let name = name.map(|m| m.name.clone()).unwrap_or_default();
        self.say(match trouble {
            Trouble::NoAccess => NO_ACCESS.into(),
            Trouble::Gone => format!("“{name}” is no longer in your Photos library"),
            Trouble::Failed => format!("Photos couldn't provide “{name}”"),
        });
        if trouble == Trouble::Gone {
            self.links.missing.insert(id.clone());
        }
        self.links.failed.insert(id);
        self.panels_stale(true);
    }

    /// Makes the sidebar show its items again after something other than the document changed.
    fn panels_stale(&mut self, stale: bool) {
        self.dirty |= stale;
        #[cfg(target_os = "macos")]
        if stale {
            self.panels.refresh_deck();
        }
    }

    /// Adds what the Photos picker gave to the library. The files are copies to keep.
    pub(crate) fn import_photos(&mut self, c: &Value, window: &Window, cx: &mut Context<Self>) {
        let items = c["items"].as_array().into_iter().flatten();
        let items: Vec<(PathBuf, Option<String>)> = items
            .filter_map(|i| {
                Some((
                    i["path"].as_str()?.into(),
                    i["photo"].as_str().map(Into::into),
                ))
            })
            .collect();
        let unread = c["unread"].as_u64().unwrap_or(0) as usize;
        let Ok(folder) = self.save.undo_dir() else {
            return self.say("There's no room for these photos");
        };
        self.say("Importing…");
        let (deck, job, count) = (self.deck.clone(), self.links.job, items.len());
        let work = cx.background_spawn(async move {
            let read = |(from, photo): (PathBuf, Option<String>)| {
                let ext = from.extension().unwrap_or_default().to_ascii_lowercase();
                let to = folder.join(uid()).with_extension(ext);
                fs::rename(&from, &to)
                    .or_else(|_| fs::copy(&from, &to).map(|_| ()))
                    .ok()?;
                // Swift made a folder for each file. This only removes it once it's empty.
                let _ = fs::remove_file(&from);
                from.parent().map(fs::remove_dir);
                let name = from.file_name().unwrap_or_default().to_string_lossy();
                let mut m = Media::read(to)?;
                m.name = name.into_owned();
                m.origin = photo.map_or(Origin::Pasted, Origin::Photos);
                Some(m)
            };
            let picked: Vec<_> = items.into_iter().filter_map(read).collect();
            let unread = unread + count - picked.len();
            (unread, sort_picked(&deck, picked))
        });
        cx.spawn_in(window, async move |this, cx| {
            let (unread, (new, known)) = work.await;
            this.update_in(cx, |s, _, cx| {
                s.message.clear();
                if s.links.job != job {
                    return;
                }
                let (added, again) = (new.len(), known.len());
                if added > 0 {
                    s.settle(cx);
                    let before = s.deck.clone();
                    merge_into_library(&mut s.deck, new);
                    s.remember(before);
                }
                let absent = |id: &String| {
                    let mut media = s.deck.media.iter();
                    media.any(|m| m.id == *id && m.path.as_os_str().is_empty())
                };
                let known = known.into_iter().filter(|(id, _)| absent(id)).collect();
                s.found(&known);
                let items = |n: usize| {
                    if n == 1 {
                        "1 item".into()
                    } else {
                        format!("{n} items")
                    }
                };
                let mut said = vec![];
                if added > 0 {
                    said.push(format!("Added {} to Media", items(added)));
                }
                if again > 0 {
                    said.push(format!("{} already in this project", items(again)));
                }
                if unread > 0 {
                    said.push(format!("{} couldn't be opened", items(unread)));
                }
                s.say(said.join(". "));
                cx.notify();
            })
            .ok();
        })
        .detach();
        cx.notify();
    }

    /// Uses the file the user chose for a missing original, and finds others beside it.
    pub(crate) fn locate_media(&mut self, c: &Value, window: &Window, cx: &mut Context<Self>) {
        let (Some(id), Some(path)) = (c["media"].as_str(), c["path"].as_str()) else {
            return;
        };
        let (id, path) = (id.to_owned(), PathBuf::from(path));
        let (deck, missing, job) = (
            self.deck.clone(),
            self.links.missing.clone(),
            self.links.job,
        );
        let work = cx.background_spawn(async move {
            let opens = backend::size(&path, is_video(&path)).is_some();
            opens.then(|| locate(&deck, &missing, &id, path))
        });
        cx.spawn_in(window, async move |this, cx| {
            let found = work.await;
            this.update_in(cx, |s, _, cx| {
                if s.links.job != job {
                    return;
                }
                if let Some(found) = found {
                    s.settle(cx);
                    s.located(found);
                } else {
                    s.say("That file can't be opened");
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    /// Links items to where their files have moved. That isn't an edit, as the next save finds
    /// them the same way.
    fn follow(&mut self, moved: &HashMap<String, (Origin, Place)>) {
        if moved.is_empty() {
            return;
        }
        for id in moved.keys() {
            self.links.missing.remove(id);
        }
        for deck in self.every_deck() {
            follow(deck, moved);
        }
        self.revision += 1;
        self.dirty = true;
    }

    fn located(&mut self, found: Vec<(String, Place)>) {
        let count = found.len();
        let before = self.deck.clone();
        let now = |m: &Media| found.iter().find(|(id, _)| *id == m.id).map(|(_, p)| p);
        for m in Arc::make_mut(&mut self.deck.media) {
            if let Some(place) = now(m) {
                m.origin = Origin::File(place.path.clone());
                m.bookmark.clone_from(&place.bookmark);
            }
        }
        let paths = { found.into_iter() }.map(|(id, p)| (id, p.path)).collect();
        set_paths(&mut self.deck, &paths);
        self.links.missing.retain(|id| !paths.contains_key(id));
        self.remember(before);
        self.say(if count == 1 {
            "Found the original".into()
        } else {
            format!("Found {count} originals in that folder")
        });
    }
}

/// Updates links to files that moved. Stored media is still read from the project.
fn follow(deck: &mut Deck, moved: &HashMap<String, (Origin, Place)>) {
    let place = |m: &Media| moved.get(&m.id).filter(|(was, _)| *was == m.origin);
    if !deck.media.iter().any(|m| place(m).is_some()) {
        return;
    }
    let project = deck.project.clone();
    let mut paths = HashMap::new();
    for m in Arc::make_mut(&mut deck.media) {
        let Some((_, now)) = place(m) else { continue };
        m.origin = Origin::File(now.path.clone());
        m.bookmark.clone_from(&now.bookmark);
        let path = &m.path;
        if path.as_os_str().is_empty() || !project.as_ref().is_some_and(|p| path.starts_with(p)) {
            paths.insert(m.id.clone(), now.path.clone());
        }
    }
    set_paths(deck, &paths);
}

/// What the sidebar shows for each library item.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn describe(links: &Links, deck: &Deck) -> Value {
    let all = library::Uses::of(deck);
    let item = |m: &Media| {
        let uses = all.count(m);
        let (photo, original) = match &m.origin {
            Origin::Photos(id) => (Some(id), None),
            Origin::File(path) => (None, Some(path)),
            _ => (None, None),
        };
        json!({
            "id": m.id, "name": m.name, "path": m.path, "video": m.video, "uses": uses,
            "size": m.size, "photo": photo, "original": original, "mime": m.mime,
            "duration": m.duration, "bytes": m.bytes, "copied": m.origin == Origin::Copied,
            "storage": storage(links, m, uses > 0),
        })
    };
    deck.media.iter().map(item).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{edit, scene::Layer};

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("scrl-links-{name}-{}", uid()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }
    fn png(path: &Path, shade: u8) {
        let pixel = image::Rgba([shade, 40, 80, 255]);
        image::RgbaImage::from_pixel(8, 4, pixel)
            .save(path)
            .unwrap();
    }
    fn item(id: &str, path: PathBuf, origin: Origin) -> Media {
        Media {
            id: id.into(),
            name: format!("{id}.png"),
            path,
            size: [8., 4.],
            origin,
            ..Media::default()
        }
    }
    fn deck(media: Vec<Media>) -> Deck {
        let mut deck = Deck::new();
        deck.media = Arc::new(media);
        deck
    }
    fn place(deck: &mut Deck, id: &str) {
        let m = deck.media.iter().find(|m| m.id == id).unwrap().clone();
        let layer = Layer::from_media(&m, 0, deck.w as f32, deck.h as f32);
        edit::insert_on_slide(deck, layer);
    }

    #[test]
    fn photos_come_when_a_slide_needs_them_and_show_up_everywhere() {
        let dir = folder("fetch");
        let mut d = deck(vec![
            item("a", PathBuf::new(), Origin::Photos("PH-A".into())),
            item("b", PathBuf::new(), Origin::Photos("PH-B".into())),
            item("c", PathBuf::new(), Origin::File("/gone/c.png".into())),
        ]);
        assert!(wanted(&d).is_empty(), "the library alone fetches nothing");
        place(&mut d, "a");
        place(&mut d, "c");
        edit::set_background(&mut d, 1, &json!({"kind": "image", "assetId": "b"}));
        let needs = [("a", "PH-A"), ("b", "PH-B")].map(|(a, b)| (a.to_owned(), b.to_owned()));
        assert_eq!(wanted(&d), needs);

        let (a, b) = (dir.join("a.png"), dir.join("b.png"));
        png(&a, 10);
        png(&b, 20);
        let requests = [d.request(0), d.request(1)];
        set_paths(&mut d, &[("a".into(), a.clone()), ("b".into(), b)].into());
        assert!(wanted(&d).is_empty());
        assert!(d.layers[0].path == a && d.layers[0].simple());
        assert!(d.layers[1].path.as_os_str().is_empty());
        // Both slides are drawn again.
        assert!(requests[0] != d.request(0) && requests[1] != d.request(1));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn filling_an_empty_slot_with_an_unfetched_photo_replaces_it() {
        let mut d = deck(vec![item("a", PathBuf::new(), Origin::Photos("PH".into()))]);
        place(&mut d, "a");
        let slot = &mut d.layers[0];
        Arc::make_mut(&mut slot.data)["assetId"] = Value::Null;
        let id = slot.id.clone();
        assert_eq!(edit::place_media(&mut d, 0, Some(&id), "a"), Some(id));
        assert_eq!((d.layers.len(), d.layers[0].asset_id()), (1, Some("a")));
    }

    #[test]
    fn the_sidebar_marks_links_like_the_mac_app() {
        let here = PathBuf::from("/some/file.png");
        let mut links = Links::default();
        let photo = item("p", PathBuf::new(), Origin::Photos("PH".into()));
        let file = item("f", here.clone(), Origin::File(here.clone()));
        let pasted = item("c", here.clone(), Origin::Pasted);
        let mark = |links: &Links, m: &Media| (storage(links, m, false), storage(links, m, true));
        assert_eq!(mark(&links, &photo), ("linked", "stored"));
        assert_eq!(mark(&links, &file), ("linked", "stored"));
        assert_eq!(mark(&links, &pasted), ("notSaved", "stored"));
        assert_eq!(
            mark(&links, &item("o", here, Origin::Copied)),
            ("stored", "stored")
        );
        links.missing = ["p", "f"].map(str::to_owned).into();
        assert_eq!(mark(&links, &photo), ("missing", "missing"));
        assert_eq!(mark(&links, &file), ("missing", "missing"));
    }

    #[test]
    fn empty_layers_dont_count_as_uses() {
        let mut d = deck(vec![item("p", PathBuf::new(), Origin::Photos("PH".into()))]);
        place(&mut d, "p");
        Arc::make_mut(&mut d.layers[0].data)["assetId"] = Value::Null;
        assert_eq!(describe(&Links::default(), &d)[0]["uses"], 0);
    }

    #[test]
    fn picking_something_again_is_noticed_by_its_contents() {
        let dir = folder("again");
        let files = ["old", "saved", "same", "copy", "new"].map(|n| dir.join(format!("{n}.png")));
        for (file, shade) in files.iter().zip([1, 2, 1, 2, 3]) {
            png(file, shade);
        }
        let [old, saved, same, copy, new] = files;
        let mut d = deck(vec![
            item("old", old, Origin::File("x".into())),
            item("saved", PathBuf::new(), Origin::Photos("PH".into())),
        ]);
        // What a project remembers of an item that isn't here.
        let hash = save::sha256_file(&saved).unwrap();
        d.saved_doc = Some(Arc::new(json!({"assets": [{"id": "saved", "hash": hash}]})));
        let picked = [&same, &copy, &new, &new].into_iter().enumerate();
        let picked = picked.map(|(i, p)| item(&format!("n{i}"), p.clone(), Origin::default()));
        let (added, known) = sort_picked(&d, picked.collect());
        assert_eq!(added.iter().map(|m| &*m.id).collect::<Vec<_>>(), ["n2"]);
        assert!(known["old"] == same && known["saved"] == copy && known["n2"] == new);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn locating_one_original_finds_the_others_beside_it() {
        let dir = folder("locate");
        for (name, shade) in [("a.png", 1), ("b.png", 2), ("c.png", 3)] {
            png(&dir.join(name), shade);
        }
        let hash = |name: &str| save::sha256_file(&dir.join(name)).unwrap();
        let lost = |id: &str| {
            let was = PathBuf::from(format!("/old/{id}.png"));
            item(id, PathBuf::new(), Origin::File(was))
        };
        let mut d = deck(["a", "b", "c", "d"].map(lost).into());
        // Another picture took the name of the third.
        d.saved_doc = Some(Arc::new(json!({"assets": [
            {"id": "b", "hash": hash("b.png")}, {"id": "c", "hash": "other"}, {"id": "d", "hash": "x"},
        ]})));
        let checked = check(&d.media, None);
        assert_eq!(checked.missing.len(), 4);
        let mut found = locate(&d, &checked.missing, "a", dir.join("a.png"));
        found.sort_by(|a, b| a.0.cmp(&b.0));
        let found: Vec<_> = found.into_iter().map(|(id, p)| (id, p.path)).collect();
        assert_eq!(
            found,
            ["a", "b"].map(|id| (id.to_owned(), dir.join(format!("{id}.png"))))
        );
        // A drive that comes back needs no help.
        let mut back = item("a", PathBuf::new(), Origin::File(dir.join("a.png")));
        assert!(
            check(std::slice::from_ref(&back), None)
                .found
                .contains_key("a")
        );
        back.path = dir.join("a.png");
        let checked = check(&[back], None);
        assert!(checked.found.is_empty() && checked.missing.is_empty());
        fs::remove_dir_all(dir).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn bookmarks_follow_files_that_move() {
        let dir = folder("bookmark").canonicalize().unwrap();
        let (from, to) = (dir.join("a.png"), dir.join("b.png"));
        png(&from, 1);
        let mut m = item("a", from.clone(), Origin::File(from.clone()));
        m.bookmark = backend::bookmark(&from);
        assert!(m.bookmark.is_some());
        fs::rename(&from, &to).unwrap();
        let checked = check(std::slice::from_ref(&m), None);
        assert!(checked.missing.is_empty() && checked.moved["a"].1.path == to);
        let mut d = deck(vec![m.clone()]);
        place(&mut d, "a");
        follow(&mut d, &checked.moved);
        assert!(d.layers[0].path == to && d.media[0].origin == Origin::File(to.clone()));
        assert!(check(&d.media, None).moved.is_empty());
        // Stored media is still read from the project.
        let stored = dir.join("P.openscrl/Media/a.png");
        m.path = stored.clone();
        let mut d = deck(vec![m.clone()]);
        d.project = Some(dir.join("P.openscrl"));
        let checked = check(&d.media, d.project.as_deref());
        follow(&mut d, &checked.moved);
        assert!(d.media[0].path == stored && d.media[0].origin == Origin::File(to.clone()));
        (m.path, m.origin) = (PathBuf::new(), Origin::File(dir.join("gone.png")));
        fs::remove_file(&to).unwrap();
        assert!(check(&[m], None).missing.contains("a"));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn files_that_wont_last_arent_linked() {
        let dir = folder("transient");
        png(&dir.join("a.png"), 1);
        let m = Media::read(dir.join("a.png")).unwrap();
        assert_eq!((m.origin, m.size), (Origin::Pasted, [8., 4.]));
        assert!(is_transient(Path::new(
            "/Users/x/Trip.openscrl/Media/a.png"
        )));
        assert!(!is_transient(Path::new("/Users/x/Pictures/a.png")));
        fs::remove_dir_all(dir).unwrap();
    }
}
