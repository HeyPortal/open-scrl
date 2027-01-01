//! Save (⌘S) over the opened project and Save a Copy (⇧⌘S): writes a complete `.openscrl`
//! package (schema v2, packageVersion 2) in a sibling staging folder, verifies it reads back,
//! and atomically swaps it into place so failures leave the old project untouched.
use crate::{
    Studio,
    autosave::{self, Autosave},
    follow::Held,
    links,
    scene::{Deck, Media, Origin, uid},
};
use anyhow::{Context as _, Result, ensure};
use gpui::{App, AppContext as _, Context, PromptButton, PromptLevel, Window};
use serde_json::{Map, Value, json};
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::{Read, Write},
    path::{Component, Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

fn now_ms() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0., |d| (d.as_secs_f64() * 1000.).floor())
}

fn single_file_name(name: &str) -> bool {
    let mut parts = Path::new(name).components();
    matches!(parts.next(), Some(Component::Normal(_))) && parts.next().is_none()
}

pub fn media_types(path: &Path, video: bool) -> (&'static str, &'static str, &'static str) {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase);
    match ext.as_deref() {
        Some("png") => (
            "image/png",
            "public.png",
            if video { "gif" } else { "image" },
        ),
        Some("jpg" | "jpeg") => ("image/jpeg", "public.jpeg", "image"),
        Some("webp") => (
            "image/webp",
            "org.webmproject.webp",
            if video { "gif" } else { "image" },
        ),
        Some("heic") => ("image/heic", "public.heic", "image"),
        Some("heif") => ("image/heif", "public.heif", "image"),
        Some("gif") => ("image/gif", "com.compuserve.gif", "gif"),
        Some("tif" | "tiff") => ("image/tiff", "public.tiff", "image"),
        Some("mov") => ("video/quicktime", "com.apple.quicktime-movie", "video"),
        Some("mp4") => ("video/mp4", "public.mpeg-4", "video"),
        Some("m4v") => ("video/x-m4v", "com.apple.m4v-video", "video"),
        _ => (
            "application/octet-stream",
            "public.data",
            if video { "video" } else { "image" },
        ),
    }
}

/// SHA-256 hex digest of an in-memory buffer.
pub fn sha256_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hasher.finish_hex()
}

/// Streaming SHA-256 hex digest matching `MediaImporter.sha256` without extra crates.
pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = fs::File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hasher.finish_hex())
}

struct Sha256 {
    state: [u32; 8],
    buf: [u8; 64],
    len: usize,
    total: u64,
}
impl Sha256 {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4,
        0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe,
        0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f,
        0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
        0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
        0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116,
        0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7,
        0xc67178f2,
    ];
    fn new() -> Self {
        Self {
            state: [
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
                0x5be0cd19,
            ],
            buf: [0; 64],
            len: 0,
            total: 0,
        }
    }
    fn compress(&mut self, block: &[u8; 64]) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes(block[i * 4..i * 4 + 4].try_into().unwrap());
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut h] = self.state;
        for (wi, ki) in w.into_iter().zip(Self::K) {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = h
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(ki)
                .wrapping_add(wi);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            h = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        for (s, v) in self.state.iter_mut().zip([a, b, c, d, e, f, g, h]) {
            *s = s.wrapping_add(v);
        }
    }
    fn update(&mut self, mut data: &[u8]) {
        self.total = self.total.wrapping_add(data.len() as u64);
        if self.len > 0 {
            let take = (64 - self.len).min(data.len());
            self.buf[self.len..self.len + take].copy_from_slice(&data[..take]);
            self.len += take;
            data = &data[take..];
            if self.len == 64 {
                let block = self.buf;
                self.compress(&block);
                self.len = 0;
            }
        }
        while data.len() >= 64 {
            let block: [u8; 64] = data[..64].try_into().unwrap();
            self.compress(&block);
            data = &data[64..];
        }
        if !data.is_empty() {
            self.buf[..data.len()].copy_from_slice(data);
            self.len = data.len();
        }
    }
    fn finish_hex(mut self) -> String {
        let bits = self.total.wrapping_mul(8);
        self.update(&[0x80]);
        let pad = if self.len <= 56 {
            56 - self.len
        } else {
            120 - self.len
        };
        let zeros = [0u8; 64];
        if pad > 64 {
            self.update(&zeros);
            self.update(&zeros[..pad - 64]);
        } else {
            self.update(&zeros[..pad]);
        }
        self.update(&bits.to_be_bytes());
        let mut out = String::with_capacity(64);
        for word in self.state {
            use std::fmt::Write;
            let _ = write!(&mut out, "{word:08x}");
        }
        out
    }
}

/// Fingerprint of a project package on disk so Save refuses to overwrite external edits.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DiskStamp {
    pub json_sha256: String,
    pub media: Vec<(String, u64, Option<SystemTime>)>,
}

impl DiskStamp {
    pub fn capture(dir: &Path) -> Result<Self> {
        let json_bytes = fs::read(dir.join("project.json"))
            .with_context(|| format!("Cannot read {}", dir.join("project.json").display()))?;
        Self::capture_with_json(dir, &json_bytes)
    }

    pub fn capture_with_json(dir: &Path, json_bytes: &[u8]) -> Result<Self> {
        let json_sha256 = sha256_bytes(json_bytes);
        let mut media = vec![];
        let media_dir = dir.join("Media");
        if media_dir.is_dir() {
            for entry in fs::read_dir(&media_dir)? {
                let entry = entry?;
                let name = entry.file_name().to_string_lossy().into_owned();
                if name.starts_with('.') {
                    continue;
                }
                let meta = entry.metadata()?;
                media.push((name, meta.len(), meta.modified().ok()));
            }
            media.sort_by(|a, b| a.0.cmp(&b.0));
        }
        Ok(Self { json_sha256, media })
    }

    pub fn matches(&self, dir: &Path) -> bool {
        Self::capture(dir).is_ok_and(|current| current == *self)
    }
}

/// Tracks clean/dirty state across undo/redo, disk conflict detection, and undo media backups.
pub struct SaveState {
    pub state_id: u64,
    next_state_id: u64,
    pub saved_state_id: Option<u64>,
    past_ids: Vec<u64>,
    future_ids: Vec<u64>,
    pub disk_stamp: Option<DiskStamp>,
    pub last_updated_at: f64,
    undo_media_dir: Option<PathBuf>,
    pub allow_close: bool,
    pub prompting: bool,
    last_edited: bool,
    unfinished: bool,
    /// The attempt to quit that this project was let go for, and its state and revision then.
    let_go: Option<(usize, u64, u64)>,
    pub auto: Autosave,
    /// Where the project goes when it's moved.
    pub held: Held,
}

impl Default for SaveState {
    fn default() -> Self {
        Self {
            state_id: 0,
            next_state_id: 1,
            saved_state_id: Some(0),
            past_ids: vec![],
            future_ids: vec![],
            disk_stamp: None,
            last_updated_at: 0.,
            undo_media_dir: None,
            allow_close: false,
            prompting: false,
            last_edited: false,
            unfinished: false,
            let_go: None,
            auto: Autosave::opened(),
            held: Held::default(),
        }
    }
}

impl Drop for SaveState {
    fn drop(&mut self) {
        self.clear_undo_media();
    }
}

impl SaveState {
    pub fn reset(&mut self, stamp: Option<DiskStamp>, updated_at: f64) {
        self.clear_undo_media();
        self.state_id = 0;
        self.next_state_id = 1;
        self.saved_state_id = Some(0);
        self.past_ids.clear();
        self.future_ids.clear();
        self.disk_stamp = stamp;
        self.last_updated_at = updated_at;
        self.held = Held::default();
        self.allow_close = false;
        self.auto = Autosave::opened();
    }

    pub fn is_edited(&self) -> bool {
        self.saved_state_id != Some(self.state_id)
    }

    pub fn remember(&mut self, history_cap: usize) {
        if self.past_ids.len() >= history_cap {
            self.past_ids.remove(0);
        }
        self.past_ids.push(self.state_id);
        self.future_ids.clear();
        self.state_id = self.next_state_id;
        self.next_state_id += 1;
    }

    /// Undo was cleared after an edit that can't be undone.
    pub fn forget_history(&mut self) {
        self.past_ids.clear();
        self.future_ids.clear();
        self.mark_merged_edit();
    }

    pub fn step(&mut self, back: bool) {
        let (from, to) = if back {
            (&mut self.past_ids, &mut self.future_ids)
        } else {
            (&mut self.future_ids, &mut self.past_ids)
        };
        let Some(id) = from.pop() else { return };
        to.push(std::mem::replace(&mut self.state_id, id));
    }

    /// An edit joined the last undo step. It still needs saving, even when a save of the state
    /// before it is under way.
    pub fn mark_merged_edit(&mut self) {
        self.state_id = self.next_state_id;
        self.next_state_id += 1;
    }

    /// Files this session needs after their own place is gone, or that came from Photos.
    pub(crate) fn undo_dir(&mut self) -> Result<PathBuf> {
        if let Some(dir) = &self.undo_media_dir
            && dir.is_dir()
        {
            return Ok(dir.clone());
        }
        let dir = make_temp_dir(&std::env::temp_dir())?;
        self.undo_media_dir = Some(dir.clone());
        Ok(dir)
    }

    fn clear_undo_media(&mut self) {
        if let Some(dir) = self.undo_media_dir.take() {
            let _ = fs::remove_dir_all(dir);
        }
    }
}

#[derive(Clone, Debug)]
pub enum PendingAction {
    Close,
    Quit,
    Save,
    SaveCopy,
    /// Puts the project somewhere else, under this name.
    MoveTo(PathBuf),
    /// Opens a copy as a new project.
    Duplicate,
    /// Lists the versions macOS keeps of the project.
    Versions,
    /// Goes back to the version from this time.
    Revert(f64),
}

fn make_temp_dir(parent: &Path) -> Result<PathBuf> {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let pid = std::process::id();
    loop {
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = parent.join(format!(".scrl-save-{pid}-{n}.tmp"));
        match fs::create_dir(&dir) {
            Ok(()) => return Ok(dir),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e.into()),
        }
    }
}

fn unique_file_name(id: &str, path: &Path, used: &mut HashSet<String>) -> String {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .filter(|e| !e.is_empty())
        .map(str::to_ascii_lowercase)
        .unwrap_or_else(|| "bin".into());
    let first = format!("{id}.{ext}");
    if used.insert(first.clone()) {
        return first;
    }
    for n in 2usize.. {
        let candidate = format!("{id}-{n}.{ext}");
        if used.insert(candidate.clone()) {
            return candidate;
        }
    }
    unreachable!()
}

#[cfg(target_os = "macos")]
fn try_clonefile(src: &Path, dst: &Path) -> bool {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};
    unsafe extern "C" {
        fn clonefile(src: *const std::ffi::c_char, dst: *const std::ffi::c_char, flags: u32)
        -> i32;
    }
    let (Ok(s), Ok(d)) = (
        CString::new(src.as_os_str().as_bytes()),
        CString::new(dst.as_os_str().as_bytes()),
    ) else {
        return false;
    };
    // SAFETY: Both paths are null-terminated C strings.
    unsafe { clonefile(s.as_ptr(), d.as_ptr(), 0) == 0 }
}

/// Transfers a media file into the staged package, avoiding a byte copy when APFS `clonefile`
/// or same-filesystem hard links (for media already inside the old package) work.
fn transfer_media(src: &Path, dst: &Path, from_old_package: bool) -> Result<()> {
    #[cfg(target_os = "macos")]
    if try_clonefile(src, dst) {
        return Ok(());
    }
    if from_old_package && fs::hard_link(src, dst).is_ok() {
        return Ok(());
    }
    fs::copy(src, dst)?;
    Ok(())
}

#[cfg(target_os = "macos")]
fn verify_native_package(dir: &Path) -> Result<()> {
    use std::{
        ffi::{CStr, CString, c_char},
        os::unix::ffi::OsStrExt,
    };
    unsafe extern "C" {
        fn studio_verify_package(path: *const c_char, err: *mut *mut c_char) -> bool;
        fn studio_free_cstring(ptr: *mut c_char);
    }
    let c_dir = CString::new(dir.as_os_str().as_bytes())?;
    let mut err_ptr: *mut c_char = std::ptr::null_mut();
    // SAFETY: `c_dir` is null-terminated; `err_ptr` is freed via `studio_free_cstring` if non-null.
    let ok = unsafe { studio_verify_package(c_dir.as_ptr(), &mut err_ptr) };
    if ok {
        return Ok(());
    }
    let msg = if !err_ptr.is_null() {
        let s = unsafe { CStr::from_ptr(err_ptr) }
            .to_string_lossy()
            .into_owned();
        unsafe { studio_free_cstring(err_ptr) };
        s
    } else {
        "Saved project could not be decoded".into()
    };
    anyhow::bail!("Verification failed: {msg}");
}

#[cfg(not(target_os = "macos"))]
fn verify_native_package(_: &Path) -> Result<()> {
    Ok(())
}

/// Atomically swaps `staged` into `target`, removing the old package only after the swap succeeds.
/// On any failure, `target` is untouched.
fn replace_package(staged: &Path, target: &Path) -> Result<()> {
    #[cfg(target_os = "macos")]
    {
        use std::{
            ffi::{CStr, CString, c_char},
            os::unix::ffi::OsStrExt,
        };
        unsafe extern "C" {
            fn studio_replace_item(
                target: *const c_char,
                replacement: *const c_char,
                err: *mut *mut c_char,
            ) -> bool;
            fn studio_free_cstring(ptr: *mut c_char);
        }
        let c_dst = CString::new(target.as_os_str().as_bytes())?;
        let c_src = CString::new(staged.as_os_str().as_bytes())?;
        let mut err_ptr: *mut c_char = std::ptr::null_mut();
        // SAFETY: Both paths are null-terminated; `err_ptr` is freed via `studio_free_cstring`.
        let ok = unsafe { studio_replace_item(c_dst.as_ptr(), c_src.as_ptr(), &mut err_ptr) };
        if ok {
            return Ok(());
        }
        let msg = if !err_ptr.is_null() {
            let s = unsafe { CStr::from_ptr(err_ptr) }
                .to_string_lossy()
                .into_owned();
            unsafe { studio_free_cstring(err_ptr) };
            s
        } else {
            "Cannot replace existing project".into()
        };
        anyhow::bail!("{msg}");
    }
    #[cfg(target_os = "linux")]
    {
        use std::{
            ffi::{CString, c_char, c_int},
            os::unix::ffi::OsStrExt,
        };
        const AT_FDCWD: c_int = -100;
        const RENAME_EXCHANGE: u32 = 2;
        unsafe extern "C" {
            fn renameat2(
                olddirfd: c_int,
                oldpath: *const c_char,
                newdirfd: c_int,
                newpath: *const c_char,
                flags: u32,
            ) -> c_int;
        }
        let c_src = CString::new(staged.as_os_str().as_bytes())?;
        let c_dst = CString::new(target.as_os_str().as_bytes())?;
        // SAFETY: Both paths are null-terminated C strings.
        let rc = unsafe {
            renameat2(
                AT_FDCWD,
                c_src.as_ptr(),
                AT_FDCWD,
                c_dst.as_ptr(),
                RENAME_EXCHANGE,
            )
        };
        if rc != 0 {
            return Err(std::io::Error::last_os_error())
                .context("Cannot swap saved project into place");
        }
        // `staged` now points to the old package; clean it up without failing the already-committed save.
        let _ = fs::remove_dir_all(staged);
        Ok(())
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        let parent = target.parent().context("Invalid target path")?;
        let backup = make_temp_dir(parent)?;
        let _ = fs::remove_dir(&backup);
        fs::rename(target, &backup).context("Cannot move existing project aside")?;
        if let Err(e) = fs::rename(staged, target) {
            let _ = fs::rename(&backup, target);
            return Err(e).context("Cannot move saved project into place");
        }
        let _ = fs::remove_dir_all(&backup);
        Ok(())
    }
}

#[cfg(target_os = "macos")]
pub(crate) fn set_quit_allowed(allow: bool) {
    unsafe extern "C" {
        fn studio_allow_quit(allow: bool);
    }
    // SAFETY: Called on the main thread.
    unsafe { studio_allow_quit(allow) }
}

#[cfg(not(target_os = "macos"))]
pub(crate) fn set_quit_allowed(_: bool) {}

#[derive(Clone, Copy, PartialEq, Eq)]
enum SaveMode {
    Copy,
    InPlace,
}

/// Whether each Photos item still exists, or `None` when that can't be told without asking.
type PhotosCheck = fn(&[String]) -> Vec<Option<bool>>;

struct WrittenPackage {
    doc: Arc<Value>,
    stored_files: HashMap<String, String>,
    /// Asset IDs whose old-package copy was omitted from this save, with their old file path and
    /// optional confirmed original file path.
    omitted_from_old: HashMap<String, (PathBuf, Option<PathBuf>)>,
}

/// Result of a committed Save (either over an opened project or saving an untitled project).
pub struct SaveOutcome {
    pub target: PathBuf,
    pub name: String,
    pub doc: Arc<Value>,
    pub stamp: DiskStamp,
    pub stored_paths: HashMap<String, PathBuf>,
    /// Asset ID -> `(replacement_path, needs_inline_layer)` for history decks whose media left `Media/`.
    pub retired_paths: HashMap<String, (PathBuf, bool)>,
    /// Photos items whose copy left `Media/` and that Photos can provide again.
    pub unlinked: HashSet<String>,
}

fn verify_staged_package(
    deck: &Deck,
    staged: &Path,
    stored_files: &HashMap<String, String>,
) -> Result<()> {
    let media_dir = staged.join("Media");
    for file_name in stored_files.values() {
        let p = media_dir.join(file_name);
        let meta = fs::metadata(&p)
            .with_context(|| format!("Staged media '{}' is unreadable", file_name))?;
        ensure!(meta.is_file(), "Staged media '{}' is not a file", file_name);
        fs::File::open(&p).with_context(|| format!("Cannot open staged media '{}'", file_name))?;
    }
    let verified = Deck::open_from_disk(staged).context("Saved project failed readback check")?;
    ensure!(
        verified.slides.len() == deck.slides.len() && verified.layers.len() == deck.layers.len(),
        "Saved project readback did not match slide or layer count"
    );
    verify_native_package(staged)?;
    Ok(())
}

fn write_quicklook_thumbnail(deck: &Deck, dir: &Path) {
    let ql = dir.join("QuickLook");
    if !deck.slides.is_empty() && fs::create_dir_all(&ql).is_ok() {
        let out = ql.join("Thumbnail.png");
        let req = deck.request(0);
        if crate::backend::write_thumbnail(&req, &out) {
            return;
        }
        // Preserve existing thumbnail if rendering wasn't available (e.g. non-Mac).
        if let Some(old) = deck
            .project
            .as_ref()
            .map(|p| p.join("QuickLook/Thumbnail.png"))
            .filter(|p| p.is_file())
            && transfer_media(&old, &out, true).is_ok()
        {
            return;
        }
        let _ = fs::remove_dir_all(&ql);
    }
}

/// Writes `deck` as a new `.openscrl` package at `dest`. Refuses existing paths and anything
/// inside the opened project or another `.openscrl` package. Builds in a sibling temp folder,
/// verifies readback, and renames on success; removes the temp folder on any error.
pub fn save_copy(deck: &Deck, dest: &Path) -> Result<()> {
    ensure!(
        dest.symlink_metadata().is_err(),
        "{} already exists. Choose a different name.",
        dest.display()
    );
    let parent = dest
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .context("Invalid save destination")?;
    let parent = parent
        .canonicalize()
        .with_context(|| format!("Destination folder {} does not exist", parent.display()))?;
    let file_name = dest.file_name().context("Invalid save file name")?;
    let target = parent.join(file_name);
    ensure!(
        target.symlink_metadata().is_err(),
        "{} already exists. Choose a different name.",
        target.display()
    );
    if let Some(opened) = &deck.project {
        let opened = opened.canonicalize().unwrap_or_else(|_| opened.clone());
        ensure!(
            target != opened && !target.starts_with(&opened) && !parent.starts_with(&opened),
            "Cannot save inside the opened project"
        );
    }
    ensure!(
        !parent.ancestors().any(|p| {
            p.extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("openscrl"))
        }),
        "Choose a folder outside any .openscrl project"
    );

    let tmp = make_temp_dir(&parent)?;
    let photos = crate::backend::photos_check;
    let result =
        write_package(deck, &tmp, &target, SaveMode::Copy, 0., photos).and_then(|written| {
            write_quicklook_thumbnail(deck, &tmp);
            verify_staged_package(deck, &tmp, &written.stored_files)?;
            ensure!(
                target.symlink_metadata().is_err(),
                "{} already exists. Choose a different name.",
                target.display()
            );
            fs::rename(&tmp, &target).context("Cannot move saved project into place")
        });
    if result.is_err() {
        let _ = fs::remove_dir_all(&tmp);
    }
    result
}

/// Atomically saves `deck` over its opened project package. Refuses if the project on disk
/// changed since `expected_stamp` was captured. Leaves the old project untouched on any failure.
pub fn save_over(
    deck: &Deck,
    expected_stamp: &DiskStamp,
    min_updated_at: f64,
    history_ids: &HashSet<String>,
    undo_dir: Option<&Path>,
) -> Result<SaveOutcome> {
    save_over_with_hook(
        deck,
        expected_stamp,
        min_updated_at,
        history_ids,
        undo_dir,
        crate::backend::photos_check,
        |_| Ok(()),
    )
}

fn save_over_with_hook(
    deck: &Deck,
    expected_stamp: &DiskStamp,
    min_updated_at: f64,
    history_ids: &HashSet<String>,
    undo_dir: Option<&Path>,
    photos: PhotosCheck,
    after_stage: impl FnOnce(&Path) -> Result<()>,
) -> Result<SaveOutcome> {
    let opened = deck
        .project
        .as_ref()
        .context("Project has no location on disk")?;
    ensure!(
        opened.is_dir() && opened.join("project.json").is_file(),
        "The project was deleted or moved to another disk. Put it back to keep your changes."
    );
    let target = opened
        .canonicalize()
        .context("The opened project was moved or deleted")?;
    ensure!(
        expected_stamp.matches(&target),
        "The project changed on disk since it was opened. Use Save a Copy to keep your changes."
    );
    let parent = target
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .context("Invalid project location")?;

    let tmp = make_temp_dir(parent).with_context(|| {
        format!(
            "Cannot write in '{}' (folder may be read-only)",
            parent.display()
        )
    })?;
    let result = (|| -> Result<SaveOutcome> {
        let written = write_package(
            deck,
            &tmp,
            &target,
            SaveMode::InPlace,
            min_updated_at,
            photos,
        )?;
        write_quicklook_thumbnail(deck, &tmp);
        after_stage(&tmp)?;
        verify_staged_package(deck, &tmp, &written.stored_files)?;
        ensure!(
            expected_stamp.matches(&target),
            "The project changed on disk while saving. Use Save a Copy to keep your changes."
        );

        // The library and undo history still show media this save leaves out, so keep its bytes
        // before the old package is replaced. Photos can provide its own again.
        let mut retired_paths = HashMap::new();
        let mut unlinked = HashSet::new();
        for (id, (old_path, confirmed_original)) in &written.omitted_from_old {
            let media = deck.media.iter().find(|m| m.id == *id);
            if !history_ids.contains(id) {
                match media {
                    // Removed from the library for good.
                    None => continue,
                    Some(m) if matches!(m.origin, Origin::Photos(_)) => {
                        unlinked.insert(id.clone());
                        continue;
                    }
                    _ => {}
                }
            }
            if let Some(orig) = confirmed_original {
                retired_paths.insert(id.clone(), (orig.clone(), false));
            } else {
                let backup_root = undo_dir.context("Cannot preserve removed media for Undo")?;
                let ext = old_path
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("bin");
                let backup = backup_root.join(format!("{}-{}.{ext}", id, uid()));
                transfer_media(old_path, &backup, false)
                    .context("Cannot preserve removed media for Undo")?;
                retired_paths.insert(id.clone(), (backup, true));
            }
        }

        replace_package(&tmp, &target)?;

        let stamp = DiskStamp::capture(&target)?;
        let target_media = target.join("Media");
        let stored_paths = written
            .stored_files
            .into_iter()
            .map(|(id, file_name)| (id, target_media.join(file_name)))
            .collect();
        let name = target
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(&deck.name)
            .to_owned();
        Ok(SaveOutcome {
            target,
            name,
            doc: written.doc,
            stamp,
            stored_paths,
            retired_paths,
            unlinked,
        })
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&tmp);
    }
    result
}

/// Saves a brand-new untitled project to `dest` (creating it or atomically replacing if the user
/// confirmed replacement in the save panel).
pub fn save_first(deck: &Deck, dest: &Path, min_updated_at: f64) -> Result<SaveOutcome> {
    let parent = dest
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .context("Invalid save destination")?;
    let parent = parent
        .canonicalize()
        .with_context(|| format!("Destination folder {} does not exist", parent.display()))?;
    ensure!(
        !parent.ancestors().any(|p| {
            p.extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("openscrl"))
        }),
        "Choose a folder outside any .openscrl project"
    );
    let file_name = dest.file_name().context("Invalid save file name")?;
    let target = parent.join(file_name);

    let tmp = make_temp_dir(&parent).with_context(|| {
        format!(
            "Cannot write in '{}' (folder may be read-only)",
            parent.display()
        )
    })?;
    let result = (|| -> Result<SaveOutcome> {
        let written = write_package(
            deck,
            &tmp,
            &target,
            SaveMode::InPlace,
            min_updated_at,
            crate::backend::photos_check,
        )?;
        write_quicklook_thumbnail(deck, &tmp);
        verify_staged_package(deck, &tmp, &written.stored_files)?;
        if target.symlink_metadata().is_ok() {
            replace_package(&tmp, &target)?;
        } else {
            fs::rename(&tmp, &target).context("Cannot move saved project into place")?;
        }
        let target = target.canonicalize().unwrap_or(target);
        let stamp = DiskStamp::capture(&target)?;
        let target_media = target.join("Media");
        let stored_paths = written
            .stored_files
            .into_iter()
            .map(|(id, file_name)| (id, target_media.join(file_name)))
            .collect();
        let name = target
            .file_stem()
            .and_then(|s| s.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(&deck.name)
            .to_owned();
        Ok(SaveOutcome {
            target,
            name,
            doc: written.doc,
            stamp,
            stored_paths,
            retired_paths: HashMap::new(),
            unlinked: HashSet::new(),
        })
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&tmp);
    }
    result
}

/// Writes the canvas format, keeping its other fields and leaving a size that's still right alone.
fn set_format(doc: &mut Map<String, Value>, deck: &Deck) {
    let mut format = doc
        .get("format")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    format.insert("name".into(), json!(deck.format));
    for (key, size) in [("width", deck.w), ("height", deck.h)] {
        let size = f64::from(size);
        if format.get(key).and_then(Value::as_f64) != Some(size) {
            format.insert(key.into(), json!(size));
        }
    }
    doc.insert("format".into(), Value::Object(format));
}

fn write_package(
    deck: &Deck,
    dir: &Path,
    target: &Path,
    mode: SaveMode,
    min_updated_at: f64,
    photos: PhotosCheck,
) -> Result<WrittenPackage> {
    let media_dir = dir.join("Media");
    fs::create_dir(&media_dir)?;

    let mut used_ids: HashSet<String> = HashSet::new();
    for slide in &deck.slides {
        if let Some(id) = slide.background_asset_id() {
            used_ids.insert(id.to_owned());
        }
    }
    for layer in &deck.layers {
        if layer.kind.media()
            && let Some(id) = layer.asset_id()
        {
            used_ids.insert(id.to_owned());
        }
    }

    let media_by_id: HashMap<&str, &Media> =
        deck.media.iter().map(|m| (m.id.as_str(), m)).collect();
    let old_media_dir = deck.project.as_ref().map(|p| p.join("Media"));
    let mut saved_assets: Vec<Value> = deck
        .saved_doc
        .as_ref()
        .and_then(|d| d["assets"].as_array())
        .cloned()
        .unwrap_or_default();
    relink(&mut saved_assets, &media_by_id);

    let mut used_names: HashSet<String> = saved_assets
        .iter()
        .filter_map(|a| a["fileName"].as_str().map(str::to_owned))
        .collect();
    let mut seen_asset_ids: HashSet<String> = HashSet::new();
    let mut stored_files: HashMap<String, String> = HashMap::new();
    let mut written_file_names: HashSet<String> = HashSet::new();
    let mut omitted_from_old: HashMap<String, (PathBuf, Option<PathBuf>)> = HashMap::new();
    let mut out_assets: Vec<Value> = vec![];
    let mut linked_only: HashSet<String> = HashSet::new();

    let mut put_media = |src: &Path, file_name: &str, name: &str, from_old: bool| -> Result<()> {
        if written_file_names.insert(file_name.to_owned()) {
            transfer_media(src, &media_dir.join(file_name), from_old)
                .with_context(|| format!("Cannot copy media '{name}'"))?;
        }
        Ok(())
    };

    // 1. Existing assets from the opened project, keeping unknown keys and packageVersion 2 rules.
    for rec in saved_assets {
        let Some(id) = rec["id"].as_str().map(str::to_owned) else {
            continue;
        };
        if !seen_asset_ids.insert(id.clone()) {
            continue;
        }
        let is_used = used_ids.contains(&id);
        let removed = !media_by_id.contains_key(id.as_str());
        let file_name = rec["fileName"].as_str().unwrap_or_default();
        let name = rec["name"].as_str().unwrap_or(file_name);
        let origin_kind = rec.get("origin").and_then(|o| o["kind"].as_str());
        let in_old_pkg = old_media_dir
            .as_ref()
            .filter(|_| single_file_name(file_name))
            .map(|d| d.join(file_name))
            .filter(|p| p.is_file());
        let original_file = rec
            .get("origin")
            .and_then(|o| o["path"].as_str())
            .map(PathBuf::from)
            .filter(|p| p.is_file());
        if removed && !is_used {
            if let Some(old_path) = in_old_pkg {
                omitted_from_old.insert(id, (old_path, original_file));
            }
            continue;
        }
        let bytes_path = media_by_id
            .get(id.as_str())
            .map(|m| m.path.clone())
            .filter(|p| p.is_file())
            .or_else(|| in_old_pkg.clone())
            .or_else(|| original_file.clone());

        if is_used {
            ensure!(
                single_file_name(file_name),
                "Invalid media file name for '{name}'"
            );
            // The link is all there is to save while the original can't be read.
            if bytes_path.is_none() && Origin::of(&rec).linked() {
                linked_only.insert(id);
                out_assets.push(rec);
                continue;
            }
            let src = bytes_path
                .with_context(|| format!("Media file for '{name}' is missing on disk"))?;
            let from_old = in_old_pkg.as_ref().is_some_and(|p| p == &src);
            put_media(&src, file_name, name, from_old)?;
            stored_files.insert(id, file_name.to_owned());
            out_assets.push(rec);
            continue;
        }
        match origin_kind {
            Some("pasted") => {
                if let Some(old_path) = in_old_pkg {
                    omitted_from_old.insert(id, (old_path, None));
                }
            }
            Some("file") => {
                if let Some(orig) = original_file {
                    if let Some(old_path) = in_old_pkg {
                        omitted_from_old.insert(id, (old_path, Some(orig)));
                    }
                    out_assets.push(rec);
                } else if let Some(src) = in_old_pkg {
                    ensure!(
                        single_file_name(file_name),
                        "Invalid media file name for '{name}'"
                    );
                    put_media(&src, file_name, name, true)?;
                    stored_files.insert(id, file_name.to_owned());
                    out_assets.push(rec);
                } else {
                    out_assets.push(rec);
                }
            }
            Some("photos") => {
                let found = rec["origin"]["photosID"]
                    .as_str()
                    .and_then(|photo| photos(&[photo.to_owned()]).first().copied().flatten());
                // Identifiers belong to one Mac's library, so a stored copy stays until Photos
                // confirms that it has the item. One that's gone from Photos is stored again.
                let keep = match found {
                    Some(true) => None,
                    Some(false) => bytes_path,
                    None => in_old_pkg.clone(),
                };
                if let Some(src) = keep {
                    ensure!(
                        single_file_name(file_name),
                        "Invalid media file name for '{name}'"
                    );
                    let from_old = in_old_pkg.as_ref().is_some_and(|p| p == &src);
                    put_media(&src, file_name, name, from_old)?;
                    stored_files.insert(id, file_name.to_owned());
                } else if let Some(old_path) = in_old_pkg {
                    omitted_from_old.insert(id, (old_path, None));
                }
                out_assets.push(rec);
            }
            _ => {
                // Legacy asset with no origin: stays stored in Media/.
                ensure!(
                    single_file_name(file_name),
                    "Invalid media file name for '{name}'"
                );
                let src = bytes_path
                    .with_context(|| format!("Media file for '{name}' is missing on disk"))?;
                let from_old = in_old_pkg.as_ref().is_some_and(|p| p == &src);
                put_media(&src, file_name, name, from_old)?;
                stored_files.insert(id, file_name.to_owned());
                out_assets.push(rec);
            }
        }
    }

    // 2. Newly imported media added in this session.
    for m in deck.media.iter() {
        if !seen_asset_ids.insert(m.id.clone()) {
            continue;
        }
        let is_used = used_ids.contains(&m.id);
        if m.origin == Origin::Pasted && !is_used {
            continue;
        }
        // The link is all there is to save while the original can't be read.
        let here = m.path.is_file();
        ensure!(
            here || m.origin.linked(),
            "Media file for '{}' is missing on disk",
            m.name
        );
        let file_name = unique_file_name(&m.id, &m.path, &mut used_names);
        let (size, hash) = if here {
            (fs::metadata(&m.path)?.len(), sha256_file(&m.path)?)
        } else {
            (m.bytes, String::new())
        };
        let (mime, content_type, media_kind) = media_types(&m.path, m.video);
        let rec = json!({
            "id": m.id,
            "name": m.name,
            "fileName": file_name,
            "mime": mime,
            "contentType": content_type,
            "width": f64::from(m.size[0]),
            "height": f64::from(m.size[1]),
            "size": size,
            "hash": hash,
            "mediaKind": media_kind,
            "duration": m.duration,
            "origin": m.origin_json(),
        });
        if here && (is_used || m.origin == Origin::Copied) {
            put_media(&m.path, &file_name, &m.name, false)?;
            stored_files.insert(m.id.clone(), file_name);
        } else if is_used {
            linked_only.insert(m.id.clone());
        }
        out_assets.push(rec);
    }

    // Fail if any slide or layer references media that wasn't stored.
    for id in &used_ids {
        ensure!(
            stored_files.contains_key(id) || linked_only.contains(id),
            "Media '{id}' used in the carousel is missing on disk"
        );
    }

    // Build project.json, preserving all unknown fields from the original document.
    let mut doc: Map<String, Value> = deck
        .saved_doc
        .as_ref()
        .and_then(|d| d.as_object())
        .cloned()
        .unwrap_or_default();

    let now = now_ms();
    let prev_updated = doc
        .get("updatedAt")
        .and_then(Value::as_f64)
        .unwrap_or(0.)
        .max(min_updated_at);
    let updated_at = now.max(prev_updated + 1.);
    let prev_id = doc
        .get("id")
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    let project_id = match mode {
        SaveMode::Copy => {
            let mut new_id = uid();
            while prev_id.as_deref() == Some(new_id.as_str()) {
                new_id = uid();
            }
            new_id
        }
        SaveMode::InPlace => prev_id.unwrap_or_else(uid),
    };
    let name = target
        .file_stem()
        .and_then(|s| s.to_str())
        .filter(|s| !s.is_empty())
        .unwrap_or(&deck.name);

    doc.insert("schemaVersion".into(), json!(2));
    doc.insert("packageVersion".into(), json!(2));
    match mode {
        SaveMode::Copy => {
            doc.entry("revision").or_insert_with(|| json!(0));
        }
        SaveMode::InPlace => {
            let prev_rev = doc.get("revision").and_then(Value::as_i64).unwrap_or(0);
            doc.insert("revision".into(), json!(prev_rev + 1));
        }
    }
    doc.insert("id".into(), json!(project_id));
    doc.insert("name".into(), json!(name));
    doc.entry("createdAt").or_insert_with(|| json!(now));
    doc.insert("updatedAt".into(), json!(updated_at));
    doc.entry("generator")
        .or_insert_with(|| json!("Open-SCRL for Mac"));

    set_format(&mut doc, deck);

    let slide_order: Vec<Value> = deck.slides.iter().map(|s| json!(s.id)).collect();
    doc.insert("slideOrder".into(), Value::Array(slide_order));

    let mut slides_map = Map::new();
    let mut layers_map = Map::new();
    let width = deck.w as f32;
    for (i, slide) in deck.slides.iter().enumerate() {
        let mut s_obj = slide
            .saved_record
            .as_ref()
            .and_then(|r| r.as_object())
            .cloned()
            .unwrap_or_default();
        let mut layer_order = vec![];
        for layer in deck.layers.iter().filter(|l| l.slide == i) {
            layer_order.push(json!(layer.id));
            layers_map.insert(layer.id.clone(), layer.saved_json(width));
        }
        s_obj.insert("id".into(), json!(slide.id));
        s_obj.insert("background".into(), (*slide.background).clone());
        s_obj.insert("layerOrder".into(), Value::Array(layer_order));
        slides_map.insert(slide.id.clone(), Value::Object(s_obj));
    }
    doc.insert("slides".into(), Value::Object(slides_map));
    doc.insert("layers".into(), Value::Object(layers_map));
    add_bookmarks(&mut out_assets);
    doc.insert("assets".into(), Value::Array(out_assets));

    let doc_value = Value::Object(doc);
    let bytes = serde_json::to_vec_pretty(&doc_value)?;
    let mut file = fs::File::create(dir.join("project.json"))?;
    file.write_all(&bytes)?;
    file.sync_all()?;
    Ok(WrittenPackage {
        doc: Arc::new(doc_value),
        stored_files,
        omitted_from_old,
    })
}

/// Records where the user found originals that had moved.
fn relink(assets: &mut [Value], media: &HashMap<&str, &Media>) {
    for a in assets {
        let Some(m) = a["id"].as_str().and_then(|id| media.get(id)) else {
            continue;
        };
        let (Origin::File(now), Origin::File(was)) = (&m.origin, Origin::of(a)) else {
            continue;
        };
        if *now != was || (m.bookmark.is_some() && a["origin"]["bookmark"] != json!(m.bookmark)) {
            a["origin"] = m.origin_json();
        }
    }
}

/// Links made before files had bookmarks get one.
fn add_bookmarks(assets: &mut [Value]) {
    for origin in assets.iter_mut().filter_map(|a| a.get_mut("origin")) {
        if origin["kind"] == "file"
            && origin["bookmark"].is_null()
            && let Some(path) = origin["path"].as_str().map(Path::new)
            && path.is_file()
            && let Some(bookmark) = crate::backend::bookmark(path)
        {
            origin["bookmark"] = json!(bookmark);
        }
    }
}

/// Builds an in-memory `ProjectFile` v2 JSON + media path map for native `CarouselExporter`
/// and `PhonePreview` without touching disk or hashing large media.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn project_snapshot_json(deck: &Deck) -> Result<String> {
    let media_by_id: HashMap<&str, &Media> =
        deck.media.iter().map(|m| (m.id.as_str(), m)).collect();
    let old_media_dir = deck.project.as_ref().map(|p| p.join("Media"));
    let mut saved_assets: Vec<Value> = deck
        .saved_doc
        .as_ref()
        .and_then(|d| d["assets"].as_array())
        .cloned()
        .unwrap_or_default();
    relink(&mut saved_assets, &media_by_id);

    let mut used_names: HashSet<String> = saved_assets
        .iter()
        .filter_map(|a| a["fileName"].as_str().map(str::to_owned))
        .collect();
    let mut seen_ids: HashSet<String> = HashSet::new();
    let mut out_assets: Vec<Value> = vec![];
    let mut files = Map::new();

    for rec in saved_assets {
        let Some(id) = rec["id"].as_str().map(str::to_owned) else {
            continue;
        };
        // One that's gone from the library was removed.
        if !seen_ids.insert(id.clone()) || !media_by_id.contains_key(id.as_str()) {
            continue;
        }
        let file_name = rec["fileName"].as_str().unwrap_or_default();
        let in_old_pkg = old_media_dir
            .as_ref()
            .filter(|_| single_file_name(file_name))
            .map(|d| d.join(file_name))
            .filter(|p| p.is_file());
        let original_file = rec
            .get("origin")
            .and_then(|o| o["path"].as_str())
            .map(PathBuf::from)
            .filter(|p| p.is_file());
        let path = media_by_id
            .get(id.as_str())
            .map(|m| m.path.clone())
            .filter(|p| p.is_file())
            .or(in_old_pkg)
            .or(original_file);
        if let Some(p) = path {
            files.insert(id, json!(p.to_string_lossy()));
        }
        out_assets.push(rec);
    }

    for m in deck.media.iter() {
        if !seen_ids.insert(m.id.clone()) {
            continue;
        }
        let file_name = unique_file_name(&m.id, &m.path, &mut used_names);
        let (mime, content_type, media_kind) = media_types(&m.path, m.video);
        let rec = json!({
            "id": m.id,
            "name": m.name,
            "fileName": file_name,
            "mime": mime,
            "contentType": content_type,
            "width": f64::from(m.size[0]),
            "height": f64::from(m.size[1]),
            "size": 0,
            "hash": "",
            "mediaKind": media_kind,
            "duration": m.duration,
            "origin": m.origin_json(),
        });
        if m.path.is_file() {
            files.insert(m.id.clone(), json!(m.path.to_string_lossy()));
        }
        out_assets.push(rec);
    }

    let now = now_ms();
    let mut doc: Map<String, Value> = deck
        .saved_doc
        .as_ref()
        .and_then(|d| d.as_object())
        .cloned()
        .unwrap_or_default();
    doc.insert("schemaVersion".into(), json!(2));
    doc.insert("packageVersion".into(), json!(2));
    doc.entry("revision").or_insert_with(|| json!(0));
    doc.entry("id").or_insert_with(|| json!(uid()));
    doc.insert("name".into(), json!(deck.name));
    doc.entry("createdAt").or_insert_with(|| json!(now));
    doc.insert("updatedAt".into(), json!(now));

    set_format(&mut doc, deck);

    let slide_order: Vec<Value> = deck.slides.iter().map(|s| json!(s.id)).collect();
    doc.insert("slideOrder".into(), Value::Array(slide_order));

    let mut slides_map = Map::new();
    let mut layers_map = Map::new();
    let width = deck.w as f32;
    for (i, slide) in deck.slides.iter().enumerate() {
        let mut s_obj = slide
            .saved_record
            .as_ref()
            .and_then(|r| r.as_object())
            .cloned()
            .unwrap_or_default();
        let mut layer_order = vec![];
        for layer in deck.layers.iter().filter(|l| l.slide == i) {
            layer_order.push(json!(layer.id));
            layers_map.insert(layer.id.clone(), layer.saved_json(width));
        }
        s_obj.insert("id".into(), json!(slide.id));
        s_obj.insert("background".into(), (*slide.background).clone());
        s_obj.insert("layerOrder".into(), Value::Array(layer_order));
        slides_map.insert(slide.id.clone(), Value::Object(s_obj));
    }
    doc.insert("slides".into(), Value::Object(slides_map));
    doc.insert("layers".into(), Value::Object(layers_map));
    doc.insert("assets".into(), Value::Array(out_assets));

    Ok(json!({
        "project": Value::Object(doc),
        "files": Value::Object(files),
    })
    .to_string())
}

/// Media that undo and redo need kept: what their slides show, and what they'd bring back to
/// the library.
fn collect_history_ids(now: &Deck, past: &[Deck], future: &[Deck]) -> HashSet<String> {
    let mut ids = HashSet::new();
    let here: HashSet<&str> = now.media.iter().map(|m| m.id.as_str()).collect();
    for deck in past.iter().chain(future.iter()) {
        if !Arc::ptr_eq(&deck.media, &now.media) {
            let others = deck.media.iter().filter(|m| !here.contains(m.id.as_str()));
            ids.extend(others.map(|m| m.id.clone()));
        }
        for slide in &deck.slides {
            if let Some(id) = slide.background_asset_id() {
                ids.insert(id.to_owned());
            }
        }
        for layer in &deck.layers {
            if layer.kind.media()
                && let Some(id) = layer.asset_id()
            {
                ids.insert(id.to_owned());
            }
        }
    }
    ids
}

fn merge_saved_doc_for_history(existing: Option<&Arc<Value>>, saved: &Arc<Value>) -> Arc<Value> {
    let Some(existing) = existing else {
        return saved.clone();
    };
    let Some(mut obj) = existing.as_object().cloned() else {
        return saved.clone();
    };
    for key in ["id", "name", "updatedAt", "revision"] {
        if let Some(v) = saved.get(key) {
            obj.insert(key.into(), v.clone());
        }
    }
    if let Some(new_assets) = saved["assets"].as_array() {
        let mut merged = obj
            .get("assets")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        let mut have: HashSet<String> = merged
            .iter()
            .filter_map(|a| a["id"].as_str().map(str::to_owned))
            .collect();
        for a in new_assets {
            if let Some(id) = a["id"].as_str()
                && have.insert(id.to_owned())
            {
                merged.push(a.clone());
            }
        }
        obj.insert("assets".into(), Value::Array(merged));
    }
    Arc::new(Value::Object(obj))
}

/// Documents already merged with a save's. The undo history shares a few between its steps, and
/// copying one for every step would hold up the window.
type Merged = Vec<(Option<Arc<Value>>, Arc<Value>)>;

fn update_deck_after_save(
    deck: &mut Deck,
    outcome: &SaveOutcome,
    is_current: bool,
    merged: &mut Merged,
) {
    deck.project = Some(outcome.target.clone());
    deck.name = outcome.name.clone();
    let old = deck.saved_doc.take();
    let same = |(from, _): &&(Option<Arc<Value>>, _)| match (from, &old) {
        (Some(a), Some(b)) => Arc::ptr_eq(a, b),
        (None, None) => true,
        _ => false,
    };
    deck.saved_doc = Some(if is_current {
        outcome.doc.clone()
    } else if let Some((_, doc)) = merged.iter().find(same) {
        doc.clone()
    } else {
        let doc = merge_saved_doc_for_history(old.as_ref(), &outcome.doc);
        merged.push((old, doc.clone()));
        doc
    });

    // Links that just got a bookmark.
    let records = outcome.doc["assets"].as_array().into_iter().flatten();
    let new: HashMap<&str, (&Value, &str)> = records
        .filter_map(|a| Some((a["id"].as_str()?, (a, a["origin"]["bookmark"].as_str()?))))
        .collect();
    let lacks = |m: &Media| {
        let found = new.get(m.id.as_str()).filter(|_| m.bookmark.is_none());
        found.filter(|(a, _)| Origin::of(a) == m.origin)
    };
    if deck.media.iter().any(|m| lacks(m).is_some()) {
        for m in Arc::make_mut(&mut deck.media) {
            m.bookmark = lacks(m).map(|(_, b)| (*b).into()).or(m.bookmark.take());
        }
    }

    if !outcome.stored_paths.is_empty()
        || !outcome.retired_paths.is_empty()
        || !outcome.unlinked.is_empty()
    {
        let mut media = (*deck.media).clone();
        let mut changed = false;
        for m in &mut media {
            if let Some(p) = outcome.stored_paths.get(&m.id)
                && m.path != *p
            {
                m.path = p.clone();
                changed = true;
            } else if let Some((p, _)) = outcome.retired_paths.get(&m.id)
                && m.path != *p
            {
                m.path = p.clone();
                changed = true;
            } else if outcome.unlinked.contains(&m.id) {
                m.path = PathBuf::new();
                changed = true;
            }
        }
        if changed {
            deck.media = Arc::new(media);
        }
        for layer in &mut deck.layers {
            let Some(id) = layer.asset_id().map(str::to_owned) else {
                continue;
            };
            if let Some(p) = outcome.stored_paths.get(&id) {
                if layer.path != *p {
                    layer.path = p.clone();
                    layer.refresh_plain();
                }
            } else if let Some((p, needs_inline)) = outcome.retired_paths.get(&id) {
                layer.path = p.clone();
                if *needs_inline {
                    layer.clear_saved();
                }
            } else if outcome.unlinked.contains(&id) {
                // Placed while it saved. Photos provides it again.
                layer.path = PathBuf::new();
                layer.refresh_plain();
            }
        }
    }
}

fn ensure_openscrl_extension(dest: &mut PathBuf) {
    if dest
        .extension()
        .is_none_or(|e| !e.eq_ignore_ascii_case("openscrl"))
        && let Some(name) = dest.file_name().map(|n| {
            let mut s = n.to_os_string();
            s.push(".openscrl");
            s
        })
    {
        dest.set_file_name(name);
    }
}

/// Waits for an autosave that started while a panel was open.
async fn autosaved(studio: &gpui::WeakEntity<Studio>, cx: &mut gpui::AsyncApp) {
    while { studio.read_with(cx, |s, _| s.save.auto.writing) }.unwrap_or(false) {
        cx.background_executor()
            .timer(Duration::from_millis(50))
            .await;
    }
}

thread_local! {
    /// Counts attempts to quit, so an answer given for one that was cancelled doesn't count later.
    /// Only the main thread quits, and each test has a thread of its own.
    static QUITS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// Quits once every window's project is saved or let go. Each window asks for itself.
pub(crate) fn quit(cx: &mut App) {
    QUITS.set(QUITS.get() + 1);
    quit_next(cx);
}

fn quit_next(cx: &mut App) {
    let attempt = QUITS.get();
    let editors = crate::welcome::editors(cx);
    for editor in &editors {
        let waiting = editor.update(cx, |s, window, cx| {
            s.settle(cx);
            // Edits made since it was let go are asked about too.
            let let_go = s.save.let_go == Some((attempt, s.save.state_id, s.revision));
            if (!s.is_edited() || let_go) && !s.busy && !s.save.auto.writing {
                return false;
            }
            s.finish_first(PendingAction::Quit, window, cx);
            true
        });
        if waiting.unwrap_or(false) {
            return;
        }
    }
    // Nothing is left to recover.
    for editor in &editors {
        editor
            .update(cx, |s, _, _| s.save.auto = Autosave::opened())
            .ok();
    }
    #[cfg(test)]
    QUIT.set(true);
    set_quit_allowed(true);
    cx.quit();
}

#[cfg(test)]
thread_local! {
    /// Whether a test's app has quit.
    pub(crate) static QUIT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

impl Studio {
    pub(crate) fn is_edited(&self) -> bool {
        self.save.is_edited()
    }

    pub(crate) fn sync_window_edited(&mut self, window: &mut Window) {
        let edited = self.is_edited();
        if self.save.last_edited != edited {
            self.save.last_edited = edited;
            window.set_window_edited(edited);
        }
        // Whether quitting has to wait for this window, for when the system asks.
        let unfinished = edited
            || self.busy
            || self.save.auto.writing
            || self.drag.is_some()
            || self.typing.is_some();
        if std::mem::replace(&mut self.save.unfinished, unfinished) != unfinished {
            #[cfg(target_os = "macos")]
            self.panels.unfinished(unfinished);
        }
    }

    pub(crate) fn save(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.save_and_then(None, window, cx);
    }

    /// Takes in what a save wrote. `state` and `revision` are what the document was then, and
    /// `typing` says whether text was being typed.
    fn apply_save_outcome(
        &mut self,
        outcome: SaveOutcome,
        [state, revision]: [u64; 2],
        typing: bool,
        [started, now]: [Instant; 2],
        window: &mut Window,
    ) {
        if self.deck.project.as_ref() != Some(&outcome.target)
            && let Err(e) =
                crate::backend::register_session(&outcome.target, self.deck.project.as_deref())
        {
            eprintln!("Cannot register saved session: {e:#}");
        }
        self.save.disk_stamp = Some(outcome.stamp.clone());
        // Saving puts another folder in the place of the one before.
        self.save.held = Held::new(&outcome.target);
        self.save
            .auto
            .wrote(state, revision, typing, now - started, now);
        let scratch = { self.save.auto.scratch.as_ref() }.is_some_and(|s| s.holds(&outcome.target));
        if !scratch {
            self.save.auto.retire();
            self.save.saved_state_id = (!typing).then_some(state);
            crate::welcome::recent(&outcome.target);
        }
        if let Some(ts) = outcome.doc["updatedAt"].as_f64() {
            self.save.last_updated_at = self.save.last_updated_at.max(ts);
        }
        // After edits made while it saved, the document has more to keep than what was written.
        let unchanged = self.save.state_id == state && self.revision == revision;
        let paths =
            |deck: &Deck| -> Vec<_> { deck.layers.iter().map(|l| l.path.clone()).collect() };
        let before = paths(&self.deck);
        let mut merged = vec![];
        update_deck_after_save(&mut self.deck, &outcome, unchanged, &mut merged);
        for (from, to) in before.iter().zip(paths(&self.deck)) {
            self.frames.moved(from, &to);
        }
        self.links.look_again();
        // What an edit in progress started from becomes an undo step when it ends.
        let typing = self.typing.iter_mut().map(|t| &mut t.before);
        let dragging = self.drag.iter_mut().map(|d| &mut d.before);
        let history = self.past.iter_mut().chain(&mut self.future);
        for d in history.chain(typing).chain(dragging) {
            update_deck_after_save(d, &outcome, false, &mut merged);
        }
        self.last_set = None;
        self.sync_window_edited(window);
        self.dirty = true;
    }

    fn run_pending(&mut self, action: PendingAction, window: &mut Window, cx: &mut Context<Self>) {
        match action {
            PendingAction::Close => {
                self.save.allow_close = true;
                self.save.auto = Autosave::opened();
                window.remove_window();
            }
            PendingAction::Quit => {
                cx.defer(quit_next);
            }
            PendingAction::Save => self.save(window, cx),
            PendingAction::SaveCopy => self.save_copy(cx),
            PendingAction::MoveTo(to) => self.move_to(to, window, cx),
            PendingAction::Duplicate => self.open_duplicate(window, cx),
            PendingAction::Versions =>
            {
                #[cfg(target_os = "macos")]
                if let Some(project) = &self.deck.project {
                    self.panels.versions(project);
                }
            }
            PendingAction::Revert(date) => self.revert(date, window, cx),
        }
    }

    /// Writes the project where it is, in the background. `auto` is for when nobody asked: it says
    /// nothing unless it fails, and gives a project that was never saved a place to stay until it is.
    pub(crate) fn write(
        &mut self,
        auto: bool,
        after: Option<PendingAction>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.follow_project(cx);
        let saved = [self.save.state_id, self.revision];
        let typing = self.typing.is_some();
        let min_updated_at = self.save.last_updated_at;
        let place = match (&self.deck.project, &self.save.disk_stamp) {
            (Some(_), Some(stamp)) => Ok(stamp.clone()),
            (Some(_), None) => {
                self.say("Save failed. Missing project disk state; use Save a Copy.");
                if matches!(after, Some(PendingAction::Quit)) {
                    crate::welcome::quit_cancelled();
                }
                return cx.notify();
            }
            (None, _) => match self.make_scratch() {
                Ok(dest) => Err(dest),
                Err(e) => {
                    let now = cx.background_executor().now();
                    if matches!(after, Some(PendingAction::Quit)) {
                        crate::welcome::quit_cancelled();
                    }
                    return self.could_not_write(saved, format!("{e:#}"), now);
                }
            },
        };
        let version = self.has_home() && self.save.auto.version_due();
        let history_used = collect_history_ids(&self.deck, &self.past, &self.future);
        let undo_dir = self.save.undo_dir().ok();
        let mut deck = self.deck.clone();
        if auto {
            self.save.auto.writing = true;
        } else {
            self.busy = true;
            self.say("Saving…");
        }
        cx.notify();
        let started = cx.background_executor().now();
        let job = cx.background_spawn(async move {
            if !auto {
                links::fetch_for_save(&mut deck, undo_dir.as_deref());
            }
            match place {
                Ok(stamp) => {
                    if version && let Some(project) = &deck.project {
                        crate::backend::keep_version(project);
                    }
                    let undo_dir = undo_dir.as_deref();
                    save_over(&deck, &stamp, min_updated_at, &history_used, undo_dir)
                }
                Err(dest) => save_first(&deck, &dest, min_updated_at),
            }
        });
        cx.spawn_in(window, async move |this, cx| {
            let result = job.await;
            this.update_in(cx, |s, window, cx| {
                let now = cx.background_executor().now();
                if auto {
                    s.save.auto.writing = false;
                } else {
                    s.busy = false;
                }
                match result {
                    Ok(outcome) => {
                        let label = outcome.name.clone();
                        s.apply_save_outcome(outcome, saved, typing, [started, now], window);
                        if !auto {
                            s.save.auto.mark_version();
                            s.say(format!("Saved {label}"));
                        }
                    }
                    Err(e) if auto => {
                        if s.deck.project.is_none() {
                            s.save.auto.scratch = None;
                        }
                        s.could_not_write(saved, format!("{e:#}"), now);
                    }
                    Err(e) => {
                        s.say(format!("Save failed. {e:#}"));
                        let cancelling_quit = matches!(after, Some(PendingAction::Quit))
                            || matches!(s.save.auto.next, Some(PendingAction::Quit));
                        s.save.auto.next = None;
                        if cancelling_quit {
                            crate::welcome::quit_cancelled();
                        }
                        return cx.notify();
                    }
                }
                // Asks if there's something that still isn't saved.
                if let Some(after) = after {
                    s.save.auto.queue(after);
                }
                if let Some(action) = s.save.auto.next.take() {
                    s.finish_first(action, window, cx);
                }
                s.watch(window, cx);
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    fn save_and_then(
        &mut self,
        after: Option<PendingAction>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.busy {
            if matches!(after, Some(PendingAction::Quit)) {
                crate::welcome::quit_cancelled();
            }
            return;
        }
        if self.save.auto.writing {
            self.save.auto.queue(after.unwrap_or(PendingAction::Save));
            return;
        }
        // Already saved on disk: save over it atomically.
        if self.has_home() {
            return self.write(false, after, window, cx);
        }

        // Unsaved new project: ask for a location with the Save panel.
        let dir = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("."));
        let suggested = format!("{}.openscrl", self.deck.name);
        let prompt = cx.prompt_for_new_path(&dir, Some(&suggested));
        cx.spawn_in(window, async move |this, cx| {
            let Ok(Ok(Some(mut dest))) = prompt.await else {
                if matches!(after, Some(PendingAction::Quit)) {
                    crate::welcome::quit_cancelled();
                }
                return;
            };
            ensure_openscrl_extension(&mut dest);
            // Another window would go on writing its own project there.
            let app: &gpui::AsyncApp = cx;
            let taken = app.update(|cx| crate::welcome::showing(&dest, cx).is_some());
            autosaved(&this, cx).await;
            let Ok(Some((mut deck, folder, saved, min_ts))) = this.update(cx, |s, cx| {
                if s.busy {
                    return None;
                }
                cx.notify();
                if taken {
                    s.say("That project is open in another window. Choose a different name.");
                    return None;
                }
                s.stop_typing();
                s.busy = true;
                s.say("Saving…");
                let folder = s.save.undo_dir().ok();
                Some((
                    s.deck.clone(),
                    folder,
                    [s.save.state_id, s.revision],
                    s.save.last_updated_at,
                ))
            }) else {
                if matches!(after, Some(PendingAction::Quit)) {
                    crate::welcome::quit_cancelled();
                }
                return;
            };
            let started = cx.background_executor().now();
            let result = cx
                .background_spawn(async move {
                    links::fetch_for_save(&mut deck, folder.as_deref());
                    save_first(&deck, &dest, min_ts)
                })
                .await;
            this.update_in(cx, |s, window, cx| {
                s.busy = false;
                match result {
                    Ok(outcome) => {
                        let label = outcome.name.clone();
                        let now = cx.background_executor().now();
                        s.apply_save_outcome(outcome, saved, false, [started, now], window);
                        s.say(format!("Saved {label}"));
                        if let Some(action) = after {
                            s.finish_first(action, window, cx);
                        }
                    }
                    Err(e) => {
                        s.say(format!("Save failed. {e:#}"));
                        if matches!(after, Some(PendingAction::Quit)) {
                            crate::welcome::quit_cancelled();
                        }
                    }
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    /// Does something that needs the project saved. One that has a place on disk is written
    /// without asking. Otherwise the user chooses whether to save it.
    pub(crate) fn finish_first(
        &mut self,
        action: PendingAction,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.save.prompting {
            if matches!(action, PendingAction::Quit) {
                crate::welcome::quit_cancelled();
            }
            return window.activate_window();
        }
        let leaving = matches!(action, PendingAction::Close | PendingAction::Quit);
        if self.save.auto.writing || self.busy && leaving {
            return self.save.auto.queue(action);
        }
        if self.busy {
            return;
        }
        self.follow_project(cx);
        // These take the document as it is now.
        let current = matches!(
            action,
            PendingAction::Save
                | PendingAction::SaveCopy
                | PendingAction::MoveTo(_)
                | PendingAction::Duplicate
        );
        if !self.is_edited() || current {
            self.run_pending(action, window, cx);
            return;
        }
        let now = (self.save.state_id, self.revision);
        let failed = { self.save.auto.failed.as_ref() }.filter(|f| (f.0, f.1) == now);
        if autosave::on() && self.has_home() && failed.is_none() {
            return self.write(true, Some(action), window, cx);
        }
        let detail = match failed {
            Some((_, _, why)) => format!("They couldn’t be saved automatically. {why}"),
            None => "Your changes will be lost if you don’t save them.".into(),
        };
        self.save.prompting = true;
        window.activate_window();
        let msg = format!(
            "Do you want to save the changes made to the document “{}”?",
            self.deck.name
        );
        let answers = [
            PromptButton::ok("Save"),
            PromptButton::new("Don’t Save"),
            PromptButton::cancel("Cancel"),
        ];
        let prompt = window.prompt(PromptLevel::Warning, &msg, Some(&detail), &answers, cx);
        cx.spawn_in(window, async move |this, cx| {
            let answer = prompt.await.ok();
            this.update_in(cx, |s, window, cx| {
                s.save.prompting = false;
                match answer {
                    Some(0) => s.save_and_then(Some(action), window, cx),
                    Some(1) => {
                        let attempt = QUITS.get();
                        s.save.let_go = Some((attempt, s.save.state_id, s.revision));
                        s.run_pending(action, window, cx);
                    }
                    _ => {
                        if matches!(action, PendingAction::Quit) {
                            crate::welcome::quit_cancelled();
                        }
                    }
                }
            })
            .ok();
        })
        .detach();
    }

    pub(crate) fn request_close(&mut self, window: &mut Window, cx: &mut Context<Self>) -> bool {
        self.settle(cx);
        let writing = self.busy || self.save.auto.writing;
        if self.save.allow_close || (!self.is_edited() && !writing) {
            // Nothing is left to recover, however long the window's memory lasts.
            self.save.auto = Autosave::opened();
            return true;
        }
        self.finish_first(PendingAction::Close, window, cx);
        false
    }

    /// Lists earlier versions, or goes back to one, once the latest edits are written.
    pub(crate) fn request_version(
        &mut self,
        date: Option<f64>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.settle(cx);
        if !self.has_home() {
            self.say("Save this project first. Earlier versions are kept from then on.");
            return cx.notify();
        }
        let action = date.map_or(PendingAction::Versions, PendingAction::Revert);
        self.finish_first(action, window, cx);
    }

    fn revert(&mut self, date: f64, window: &mut Window, cx: &mut Context<Self>) {
        let Some(project) = self.deck.project.clone() else {
            return;
        };
        self.busy = true;
        self.say("Reverting…");
        cx.notify();
        let job = cx.background_spawn(async move {
            // What's there now can be gone back to as well.
            ensure!(
                crate::backend::keep_version(&project),
                "The project as it is now couldn’t be kept"
            );
            crate::backend::restore_version(&project, date)?;
            Deck::open(&project)
        });
        cx.spawn_in(window, async move |this, cx| {
            let result = job.await;
            this.update_in(cx, |s, window, cx| {
                s.busy = false;
                match result {
                    Ok(deck) => {
                        s.show(deck, window);
                        s.say("Went back to an earlier version");
                    }
                    Err(e) => s.say(format!("Couldn’t revert. {e:#}")),
                }
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    pub(crate) fn save_copy(&mut self, cx: &mut Context<Self>) {
        if self.busy {
            return;
        }
        // The files being copied mustn't be replaced meanwhile.
        if self.save.auto.writing {
            self.save.auto.queue(PendingAction::SaveCopy);
            return;
        }
        let dir = { self.deck.project.as_ref() }
            .filter(|_| self.has_home())
            .and_then(|p| p.parent().map(Path::to_path_buf))
            .or_else(|| std::env::var_os("HOME").map(PathBuf::from))
            .unwrap_or_else(|| PathBuf::from("."));
        let suggested = if self.has_home() {
            format!("{} Copy.openscrl", self.deck.name)
        } else {
            format!("{}.openscrl", self.deck.name)
        };
        let prompt = cx.prompt_for_new_path(&dir, Some(&suggested));
        cx.spawn(async move |this, cx| {
            let Ok(Ok(Some(mut dest))) = prompt.await else {
                return;
            };
            ensure_openscrl_extension(&mut dest);
            autosaved(&this, cx).await;
            let Ok(Some((mut deck, folder))) = this.update(cx, |s, cx| {
                if s.busy {
                    return None;
                }
                s.follow_project(cx);
                s.busy = true;
                s.say("Saving copy…");
                cx.notify();
                Some((s.deck.clone(), s.save.undo_dir().ok()))
            }) else {
                return;
            };
            let result = cx
                .background_spawn(async move {
                    links::fetch_for_save(&mut deck, folder.as_deref());
                    save_copy(&deck, &dest).map(|()| dest)
                })
                .await;
            this.update(cx, |s, cx| {
                s.busy = false;
                match result {
                    Ok(dest) => {
                        // The platform tests run on can't show files.
                        if !cfg!(test) {
                            cx.reveal_path(&dest);
                        }
                        let label = dest
                            .file_name()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .into_owned();
                        s.say(format!("Saved {label}"));
                    }
                    Err(e) => s.say(format!("Save failed. {e:#}")),
                }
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
    use crate::{edit, library, scene::Layer};
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    use std::sync::Arc;

    fn temp_root(name: &str) -> PathBuf {
        let root =
            std::env::temp_dir().join(format!("scrl-save-{name}-{}-{}", std::process::id(), uid()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root).unwrap();
        root
    }

    fn write_png(path: &Path, w: u32, h: u32, r: u8) {
        image::RgbaImage::from_fn(w, h, |_, _| image::Rgba([r, 40, 80, 255]))
            .save(path)
            .unwrap();
    }

    fn make_project(root: &Path, name: &str) -> (PathBuf, PathBuf) {
        let pkg = root.join(format!("{name}.openscrl"));
        fs::create_dir_all(pkg.join("Media")).unwrap();
        write_png(&pkg.join("Media/used.png"), 8, 4, 200);
        write_png(&pkg.join("Media/bg.png"), 4, 4, 50);
        let linked = root.join("external-linked.png");
        write_png(&linked, 6, 6, 120);

        let doc = json!({
            "schemaVersion": 2,
            "packageVersion": 2,
            "revision": 3,
            "id": "orig123456",
            "name": name,
            "createdAt": 1_700_000_000_000.0,
            "updatedAt": 1_700_000_000_500.0,
            "unknownTop": {"keep": [1, 2, 3]},
            "format": {"name": "Test", "width": 100, "height": 100, "customFmt": true},
            "slideOrder": ["s1", "s2"],
            "slides": {
                "s1": {
                    "id": "s1",
                    "background": {"kind": "solid", "color": "#ffffff"},
                    "layerOrder": ["l_photo", "l_hidden"],
                    "grid": {"templateId": "duo", "gap": 8, "margin": 12, "slotIds": ["l_photo"]},
                    "unknownSlide": "keep-slide"
                },
                "s2": {
                    "id": "s2",
                    "background": {"kind": "image", "assetId": "a_bg", "blur": 4, "dim": 0.25, "color": "#111111"},
                    "layerOrder": []
                }
            },
            "layers": {
                "l_photo": {
                    "id": "l_photo",
                    "kind": "image",
                    "name": "Precise Photo",
                    "x": 12.34567890123456,
                    "y": 0.123456789012345,
                    "width": 80.5,
                    "height": 40.25,
                    "rotation": 0,
                    "opacity": 1,
                    "visible": true,
                    "locked": false,
                    "assetId": "a_used",
                    "cornerRadius": 0,
                    "cropOffsetX": 0,
                    "cropOffsetY": 0,
                    "cropScale": 1,
                    "mask": "rect",
                    "stroke": "#ffffff",
                    "strokeWidth": 0,
                    "unknownLayerKey": {"nested": 42}
                },
                "l_hidden": {
                    "id": "l_hidden",
                    "kind": "shape",
                    "name": "Hidden Box",
                    "x": 5,
                    "y": 5,
                    "width": 20,
                    "height": 20,
                    "rotation": 0,
                    "opacity": 1,
                    "visible": false,
                    "locked": true,
                    "shape": "rect",
                    "fill": "#ff0000",
                    "stroke": "transparent",
                    "strokeWidth": 0,
                    "cornerRadius": 4
                }
            },
            "assets": [
                {
                    "id": "a_used", "name": "used.png", "fileName": "used.png",
                    "mime": "image/png", "contentType": "public.png",
                    "width": 8, "height": 4, "size": 1, "hash": "h1",
                    "mediaKind": "image", "duration": 0, "extraAsset": "keep"
                },
                {
                    "id": "a_bg", "name": "bg.png", "fileName": "bg.png",
                    "mime": "image/png", "contentType": "public.png",
                    "width": 4, "height": 4, "size": 1, "hash": "h2",
                    "mediaKind": "image", "duration": 0,
                    "origin": {"kind": "file", "path": linked.to_string_lossy()}
                },
                {
                    "id": "a_linked", "name": "external-linked.png", "fileName": "linked.png",
                    "mime": "image/png", "contentType": "public.png",
                    "width": 6, "height": 6, "size": 1, "hash": "h3",
                    "mediaKind": "image", "duration": 0,
                    "origin": {"kind": "file", "path": linked.to_string_lossy()}
                },
                {
                    "id": "a_photos", "name": "IMG_0001.HEIC", "fileName": "photos.heic",
                    "mime": "image/heic", "contentType": "public.heic",
                    "width": 100, "height": 100, "size": 1, "hash": "h4",
                    "mediaKind": "image", "duration": 0,
                    "origin": {"kind": "photos", "photosID": "PH-LOCAL-1"}
                },
                {
                    "id": "a_pasted", "name": "Pasted.png", "fileName": "pasted.png",
                    "mime": "image/png", "contentType": "public.png",
                    "width": 10, "height": 10, "size": 1, "hash": "h5",
                    "mediaKind": "image", "duration": 0,
                    "origin": {"kind": "pasted"}
                }
            ]
        });
        fs::write(
            pkg.join("project.json"),
            serde_json::to_vec_pretty(&doc).unwrap(),
        )
        .unwrap();
        (pkg, linked)
    }

    #[test]
    fn a_changed_format_is_saved_and_an_unchanged_one_stays_as_it_was() {
        let mut deck = Deck::new();
        deck.saved_doc = Some(Arc::new(json!({
            "format": {"name": "IG Portrait", "width": 1080, "height": 1350, "customFmt": true}
        })));
        let saved = |deck: &Deck| {
            let mut doc = deck
                .saved_doc
                .as_ref()
                .unwrap()
                .as_object()
                .unwrap()
                .clone();
            set_format(&mut doc, deck);
            doc["format"].clone()
        };
        (deck.format, deck.w, deck.h) = ("IG Portrait".into(), 1080, 1350);
        assert_eq!(saved(&deck), deck.saved_doc.as_ref().unwrap()["format"]);
        deck.set_format(crate::scene::Format {
            name: "Story".into(),
            w: 1080,
            h: 1920,
        });
        assert_eq!(
            saved(&deck),
            json!({"name": "Story", "width": 1080, "height": 1920.0, "customFmt": true})
        );
    }

    #[test]
    fn sha256_matches_nist_vectors() {
        let root = temp_root("sha");
        let empty = root.join("empty");
        fs::write(&empty, b"").unwrap();
        assert_eq!(
            sha256_file(&empty).unwrap(),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        let abc = root.join("abc");
        fs::write(&abc, b"abc").unwrap();
        assert_eq!(
            sha256_file(&abc).unwrap(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn round_trip_open_save_open_preserves_requests_json_unknowns_hidden_and_source() {
        let root = temp_root("roundtrip");
        let (src, _linked) = make_project(&root, "Source");
        let src_json_before = fs::read(src.join("project.json")).unwrap();
        let src_media_before = fs::read(src.join("Media/used.png")).unwrap();

        let deck_a = Deck::open(&src).unwrap();
        let copy_path = root.join("Copy.openscrl");
        save_copy(&deck_a, &copy_path).unwrap();

        // Source package is byte-identical.
        assert_eq!(fs::read(src.join("project.json")).unwrap(), src_json_before);
        assert_eq!(
            fs::read(src.join("Media/used.png")).unwrap(),
            src_media_before
        );

        // Saved JSON preserves unknown fields, exact untouched layer JSON, hidden layers,
        // bumps updatedAt, assigns a new id, and obeys packageVersion 2 media rules.
        let doc_a: Value = serde_json::from_slice(&src_json_before).unwrap();
        let doc_b: Value =
            serde_json::from_slice(&fs::read(copy_path.join("project.json")).unwrap()).unwrap();
        assert_ne!(doc_b["id"], doc_a["id"]);
        assert!(doc_b["updatedAt"].as_f64().unwrap() > doc_a["updatedAt"].as_f64().unwrap());
        assert_eq!(doc_b["unknownTop"], doc_a["unknownTop"]);
        assert_eq!(doc_b["format"]["customFmt"], json!(true));
        assert_eq!(doc_b["slides"]["s1"]["grid"], doc_a["slides"]["s1"]["grid"]);
        assert_eq!(doc_b["slides"]["s1"]["unknownSlide"], json!("keep-slide"));
        assert_eq!(doc_b["layers"]["l_photo"], doc_a["layers"]["l_photo"]);
        assert_eq!(doc_b["layers"]["l_hidden"], doc_a["layers"]["l_hidden"]);

        // Used photo & slide-background photo copied to Media/; linked unused NOT copied;
        // unused pasted asset dropped; Photos-linked record kept.
        assert!(copy_path.join("Media/used.png").is_file());
        assert!(copy_path.join("Media/bg.png").is_file());
        assert!(!copy_path.join("Media/linked.png").exists());
        assert!(!copy_path.join("Media/photos.heic").exists());
        let asset_ids: Vec<&str> = doc_b["assets"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|a| a["id"].as_str())
            .collect();
        assert_eq!(asset_ids, ["a_used", "a_bg", "a_linked", "a_photos"]);
        assert_eq!(doc_b["assets"][0]["extraAsset"], json!("keep"));

        // Re-opening yields equal render requests (normalized for project directory path).
        let deck_b = Deck::open(&copy_path).unwrap();
        assert_eq!(deck_b.layers.len(), deck_a.layers.len());
        let src_canon = src.canonicalize().unwrap().to_string_lossy().into_owned();
        let dst_canon = copy_path
            .canonicalize()
            .unwrap()
            .to_string_lossy()
            .into_owned();
        for i in 0..deck_a.slides.len() {
            let ra = deck_a.request(i);
            let mut rb = deck_b.request(i);
            rb.json = rb.json.replace(&dst_canon, &src_canon);
            assert!(
                ra == rb,
                "slide {i} mismatch:\na={}\nb={}",
                ra.json,
                rb.json
            );
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn copied_slides_get_their_own_groups_and_grid_slots() {
        let root = temp_root("grid");
        let (src, _) = make_project(&root, "Grid");
        let file = src.join("project.json");
        let mut doc: Value = serde_json::from_slice(&fs::read(&file).unwrap()).unwrap();
        doc["slides"]["s1"]["grid"] = json!({"templateId": "t", "gap": 1, "margin": 2,
            "slotIds": ["l_photo", "deleted"], "detachedSlotIds": ["l_photo"]});
        doc["layers"]["l_photo"]["groupId"] = json!("g");
        fs::write(&file, doc.to_string()).unwrap();

        let mut deck = Deck::open(&src).unwrap();
        edit::sample(&mut deck);
        let dest = root.join("Copy.openscrl");
        save_copy(&deck, &dest).unwrap();
        let saved: Value =
            serde_json::from_slice(&fs::read(dest.join("project.json")).unwrap()).unwrap();
        assert_eq!(saved["slides"]["s1"]["grid"], doc["slides"]["s1"]["grid"]);
        let last = saved["slideOrder"].as_array().unwrap().last().unwrap();
        let slide = &saved["slides"][last.as_str().unwrap()];
        let slots = slide["grid"]["slotIds"].as_array().unwrap();
        assert_eq!(slots.len(), 2);
        assert_eq!(slide["grid"]["detachedSlotIds"], json!([slots[0]]));
        let layer = &saved["layers"][slots[0].as_str().unwrap()];
        assert_eq!(layer["assetId"], doc["layers"]["l_photo"]["assetId"]);
        assert_ne!(layer["groupId"], json!("g"));
        assert_eq!(saved["layers"]["l_photo"]["groupId"], json!("g"));
        assert!(saved["layers"][slots[1].as_str().unwrap()].is_null());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn refuses_existing_destination_and_inside_opened_project() {
        let root = temp_root("refuse");
        let (src, _) = make_project(&root, "Original");
        let deck = Deck::open(&src).unwrap();

        // Same path as opened project.
        assert!(save_copy(&deck, &src).is_err());
        // Inside opened project.
        assert!(save_copy(&deck, &src.join("Nested.openscrl")).is_err());
        assert!(save_copy(&deck, &src.join("Media/Nested.openscrl")).is_err());
        // Existing file or directory.
        let taken = root.join("Taken.openscrl");
        fs::create_dir(&taken).unwrap();
        assert!(save_copy(&deck, &taken).is_err());
        let taken_file = root.join("TakenFile.openscrl");
        fs::write(&taken_file, b"keep").unwrap();
        assert!(save_copy(&deck, &taken_file).is_err());
        assert_eq!(fs::read(&taken_file).unwrap(), b"keep");

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn missing_media_fails_cleanly_and_leaves_nothing_behind() {
        let root = temp_root("missing");
        let (src, _) = make_project(&root, "Broken");
        let deck = Deck::open(&src).unwrap();
        // Delete a used file after opening.
        fs::remove_file(src.join("Media/used.png")).unwrap();

        let out_dir = root.join("out");
        fs::create_dir(&out_dir).unwrap();
        let dest = out_dir.join("ShouldFail.openscrl");
        let err = save_copy(&deck, &dest).unwrap_err();
        assert!(format!("{err:#}").contains("missing"));
        assert!(!dest.exists());
        // No leftover temporary sibling directory.
        assert_eq!(fs::read_dir(&out_dir).unwrap().count(), 0);

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn groups_blends_and_grids_survive_saving_and_reopening() {
        let root = temp_root("groups");
        let img = root.join("photo.png");
        write_png(&img, 16, 12, 90);
        let mut deck = Deck::new();
        deck.media = Arc::new(vec![Media {
            id: "imp1".into(),
            name: "photo.png".into(),
            path: img,
            video: false,
            size: [16., 12.],
            duration: 0.,
            ..Media::default()
        }]);
        // A blend group and an ordinary group on one slide.
        let mut photo = |target: Option<&str>| {
            let mut l = Layer::from_media(&deck.media[0], 0, deck.w as f32, deck.h as f32);
            l.seam = target.map(|t| {
                Arc::new(json!({"version": 2, "targetLayerID": t, "edge": "left", "width": 80}))
            });
            edit::insert_on_slide(&mut deck, l)
        };
        let under = photo(None);
        let over = photo(Some(&under));
        crate::blends::create(
            &mut deck,
            &[under, over.clone()],
            Some(&over),
            None,
            crate::blends::Join::Seam,
        )
        .unwrap();
        let shapes: Vec<String> = ["rect", "ellipse"]
            .map(|kind| {
                let shape = edit::make_shape(&deck, 0, kind, None).unwrap();
                edit::insert_on_slide(&mut deck, shape)
            })
            .to_vec();
        edit::group_layers(&mut deck, &shapes);
        // A grid on the next, with one slot filled and another moved by hand.
        crate::grids::apply_grid(&mut deck, 1, "four-grid", 12., 20., false).unwrap();
        let slots = |d: &Deck| -> Vec<usize> {
            let on = |i: &usize| d.layers[*i].slide == 1;
            (0..d.layers.len()).filter(on).collect()
        };
        let slot = deck.layers[slots(&deck)[0]].id.clone();
        edit::place_media(&mut deck, 1, Some(&slot), "imp1").unwrap();
        let moved = slots(&deck)[1];
        deck.layers[moved].x += 50.;
        crate::grids::relayout_grid(&mut deck, 1, 24., 40.);

        let summary = |d: &Deck| {
            let layers: Vec<Value> = d.layers.iter().map(|l| l.flat_json(d.w as f32)).collect();
            let grid = d.slides[1].saved_record.as_ref().unwrap()["grid"].clone();
            (layers, grid)
        };
        let expected = summary(&deck);
        let dest = root.join("Groups.openscrl");
        save_copy(&deck, &dest).unwrap();
        let reopened = Deck::open(&dest).unwrap();
        assert_eq!(summary(&reopened), expected);
        let live = crate::grids::live_grid(&reopened, 1).unwrap();
        assert_eq!((live.grid.gap, live.grid.margin), (24., 40.));
        assert_eq!((live.grid.slot_ids.len(), live.moved_slots), (4, 1));
        let kinds: Vec<_> = reopened.layers[..4].iter().map(Layer::group_kind).collect();
        assert_eq!(kinds, [Some("blend"), Some("blend"), None, None]);
        assert!(reopened.layers[..4].iter().all(|l| l.group_id().is_some()));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn never_saved_deck_with_new_imports_saves_and_reopens() {
        let root = temp_root("fresh");
        let used_img = root.join("used_import.png");
        let unused_img = root.join("unused_import.png");
        write_png(&used_img, 16, 12, 90);
        write_png(&unused_img, 10, 10, 180);

        let mut deck = Deck::new();
        deck.media = Arc::new(vec![
            Media {
                id: "imp1".into(),
                name: "used_import.png".into(),
                path: used_img.clone(),
                video: false,
                size: [16., 12.],
                duration: 0.,
                ..Media::default()
            },
            Media {
                id: "imp2".into(),
                name: "unused_import.png".into(),
                path: unused_img.clone(),
                video: false,
                size: [10., 10.],
                duration: 0.,
                ..Media::default()
            },
        ]);
        edit::place_media(&mut deck, 0, None, "imp1").unwrap();
        let text = edit::make_text(&deck, 0, None);
        edit::insert_on_slide(&mut deck, text);
        let shape = edit::make_shape(&deck, 1, "ellipse", None).unwrap();
        edit::insert_on_slide(&mut deck, shape);

        let dest = root.join("Fresh.openscrl");
        save_copy(&deck, &dest).unwrap();

        let doc: Value =
            serde_json::from_slice(&fs::read(dest.join("project.json")).unwrap()).unwrap();
        assert_eq!(doc["schemaVersion"], json!(2));
        assert_eq!(doc["packageVersion"], json!(2));
        let assets = doc["assets"].as_array().unwrap();
        assert_eq!(assets.len(), 2);
        assert_eq!(assets[0]["hash"], json!(sha256_file(&used_img).unwrap()));
        assert_eq!(assets[0]["mime"], json!("image/png"));
        assert_eq!(assets[0]["contentType"], json!("public.png"));
        assert_eq!(assets[0]["mediaKind"], json!("image"));
        assert_eq!(
            assets[0]["size"],
            json!(fs::metadata(&used_img).unwrap().len())
        );
        assert!(
            dest.join("Media")
                .join(assets[0]["fileName"].as_str().unwrap())
                .is_file()
        );
        // Unused imported file stays linked only (not copied into Media/).
        assert!(
            !dest
                .join("Media")
                .join(assets[1]["fileName"].as_str().unwrap())
                .exists()
        );
        assert_eq!(assets[1]["origin"]["kind"], json!("file"));

        let reopened = Deck::open(&dest).unwrap();
        assert_eq!(reopened.slides.len(), 5);
        assert_eq!(reopened.layers.len(), 3);
        assert_eq!(reopened.media.len(), 2);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn save_over_preserves_id_unknowns_media_hardlink_and_supports_edit_undo_resave() {
        let root = temp_root("save-over");
        let (pkg, _linked) = make_project(&root, "Live");
        let orig_inode = fs::metadata(pkg.join("Media/used.png")).unwrap().ino();

        let mut deck = Deck::open(&pkg).unwrap();
        let mut save_state = SaveState::default();
        let stamp = deck.opened_stamp.clone().unwrap();
        save_state.reset(Some(stamp.clone()), 0.);
        assert!(!save_state.is_edited());

        // Edit 1: add a text box.
        let before_edit = deck.clone();
        save_state.remember(80);
        let text = edit::make_text(&deck, 0, None);
        let text_id = edit::insert_on_slide(&mut deck, text);
        assert!(save_state.is_edited());

        // Save 1 over the opened project.
        let mut past = vec![before_edit];
        let mut future: Vec<Deck> = vec![];
        let history_used = collect_history_ids(&deck, &past, &future);
        let outcome1 = save_over(
            &deck,
            save_state.disk_stamp.as_ref().unwrap(),
            save_state.last_updated_at,
            &history_used,
            None,
        )
        .unwrap();
        save_state.disk_stamp = Some(outcome1.stamp.clone());
        save_state.saved_state_id = Some(save_state.state_id);
        save_state.last_updated_at = outcome1.doc["updatedAt"].as_f64().unwrap();
        update_deck_after_save(&mut deck, &outcome1, true, &mut vec![]);
        for d in &mut past {
            update_deck_after_save(d, &outcome1, false, &mut vec![]);
        }
        assert!(!save_state.is_edited());

        // Verify saved JSON preserved id, incremented revision, preserved unknowns, and hard-linked media on Linux.
        let saved1: Value =
            serde_json::from_slice(&fs::read(pkg.join("project.json")).unwrap()).unwrap();
        assert_eq!(saved1["id"], json!("orig123456"));
        assert_eq!(saved1["revision"], json!(4));
        assert_eq!(saved1["unknownTop"], json!({"keep": [1, 2, 3]}));
        assert!(saved1["layers"][&text_id].is_object());
        assert_eq!(saved1["layers"]["l_hidden"]["visible"], json!(false));
        #[cfg(not(target_os = "macos"))]
        assert_eq!(
            fs::metadata(pkg.join("Media/used.png")).unwrap().ino(),
            orig_inode,
            "unchanged media should be hard-linked instead of copied"
        );
        #[cfg(target_os = "macos")]
        let _ = orig_inode;

        // Undo back to before Edit 1 -> now dirty again relative to Save 1!
        let prev = past.pop().unwrap();
        future.push(std::mem::replace(&mut deck, prev));
        save_state.step(true);
        assert!(save_state.is_edited());
        assert!(!deck.layers.iter().any(|l| l.id == text_id));

        // Save 2 over the opened project after Undo.
        let history_used = collect_history_ids(&deck, &past, &future);
        let outcome2 = save_over(
            &deck,
            save_state.disk_stamp.as_ref().unwrap(),
            save_state.last_updated_at,
            &history_used,
            None,
        )
        .unwrap();
        save_state.disk_stamp = Some(outcome2.stamp.clone());
        save_state.saved_state_id = Some(save_state.state_id);
        assert!(!save_state.is_edited());

        let saved2: Value =
            serde_json::from_slice(&fs::read(pkg.join("project.json")).unwrap()).unwrap();
        assert_eq!(saved2["id"], json!("orig123456"));
        assert_eq!(saved2["revision"], json!(5));
        assert!(saved2["updatedAt"].as_f64().unwrap() > saved1["updatedAt"].as_f64().unwrap());
        assert!(saved2["layers"][&text_id].is_null());

        // Reopen cleanly from disk.
        let reopened = Deck::open(&pkg).unwrap();
        assert_eq!(reopened.slides.len(), 2);
        assert_eq!(reopened.layers.len(), 2);
        // No leftover temp directories next to the project.
        let entries: Vec<_> = fs::read_dir(&root)
            .unwrap()
            .filter_map(|e| e.ok())
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(!entries.iter().any(|n| n.starts_with(".scrl-save-")));

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn save_over_delete_pasted_media_then_undo_and_resave_keeps_bytes() {
        let root = temp_root("undo-pasted");
        let (pkg, _) = make_project(&root, "Pasted");
        write_png(&pkg.join("Media/pasted.png"), 10, 10, 222);
        let mut doc: Value =
            serde_json::from_slice(&fs::read(pkg.join("project.json")).unwrap()).unwrap();
        doc["slides"]["s1"]["layerOrder"]
            .as_array_mut()
            .unwrap()
            .push(json!("l_pasted"));
        doc["layers"]["l_pasted"] = json!({
            "id": "l_pasted", "kind": "image", "name": "Pasted.png",
            "x": 10, "y": 10, "width": 30, "height": 30,
            "rotation": 0, "opacity": 1, "visible": true, "locked": false,
            "assetId": "a_pasted", "cornerRadius": 0, "cropOffsetX": 0,
            "cropOffsetY": 0, "cropScale": 1, "mask": "rect",
            "stroke": "#ffffff", "strokeWidth": 0
        });
        fs::write(
            pkg.join("project.json"),
            serde_json::to_vec_pretty(&doc).unwrap(),
        )
        .unwrap();

        let mut deck = Deck::open(&pkg).unwrap();
        let mut save_state = SaveState::default();
        save_state.reset(deck.opened_stamp.clone(), 0.);
        let undo_backup = root.join("undo-backup");
        fs::create_dir(&undo_backup).unwrap();

        // Delete the pasted layer, keeping the pre-delete deck in history.
        let before_delete = deck.clone();
        deck.layers.retain(|l| l.id != "l_pasted");
        let mut past = vec![before_delete];
        let history_used = collect_history_ids(&deck, &past, &[]);

        // Save 1: unused pasted media is dropped from the package, backed up for Undo.
        let outcome1 = save_over(
            &deck,
            save_state.disk_stamp.as_ref().unwrap(),
            save_state.last_updated_at,
            &history_used,
            Some(&undo_backup),
        )
        .unwrap();
        assert!(!pkg.join("Media/pasted.png").exists());
        update_deck_after_save(&mut deck, &outcome1, true, &mut vec![]);
        for d in &mut past {
            update_deck_after_save(d, &outcome1, false, &mut vec![]);
        }
        save_state.disk_stamp = Some(outcome1.stamp.clone());

        // Undo restores the deleted pasted layer whose path now points to the backup copy.
        deck = past.pop().unwrap();
        let restored = deck.layers.iter().find(|l| l.id == "l_pasted").unwrap();
        assert!(restored.path.is_file());

        // Save 2 writes the pasted photo back into Media/ and reopens cleanly.
        let outcome2 = save_over(
            &deck,
            save_state.disk_stamp.as_ref().unwrap(),
            save_state.last_updated_at,
            &HashSet::new(),
            Some(&undo_backup),
        )
        .unwrap();
        assert!(pkg.join("Media/pasted.png").is_file());
        let reopened = Deck::open(&outcome2.target).unwrap();
        assert!(reopened.layers.iter().any(|l| l.id == "l_pasted"));

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn removed_media_leaves_the_package_and_comes_back_with_undo() {
        let root = temp_root("removed").canonicalize().unwrap();
        let (pkg, _) = make_project(&root, "Removed");
        let backup = root.join("undo");
        fs::create_dir(&backup).unwrap();
        let mut deck = Deck::open(&pkg).unwrap();
        let save = |deck: &mut Deck, past: &mut [Deck]| {
            let history = collect_history_ids(deck, past, &[]);
            let stamp = deck.opened_stamp.clone().unwrap();
            let out = save_over(deck, &stamp, 0., &history, Some(&backup)).unwrap();
            update_deck_after_save(deck, &out, true, &mut vec![]);
            for d in past {
                update_deck_after_save(d, &out, false, &mut vec![]);
                d.opened_stamp = Some(out.stamp.clone());
            }
            deck.opened_stamp = Some(out.stamp);
        };
        let (photo, background) = (pkg.join("Media/used.png"), pkg.join("Media/bg.png"));
        // Unused pasted media goes with any save.
        save(&mut deck, &mut []);
        let count = assets(&pkg).len();
        let mut past = vec![deck.clone()];
        assert!(library::remove(&mut deck, "a_used") && library::remove(&mut deck, "a_bg"));
        save(&mut deck, &mut past);
        assert!(!photo.exists() && !background.exists());
        assert_eq!(assets(&pkg).len(), count - 2);
        let opened = Deck::open(&pkg).unwrap();
        assert_eq!((opened.skipped, opened.layers.len()), (0, 2));
        assert!(opened.layers[0].asset_id().is_none());

        // Undo brings both back, after the save that took their files out too.
        let mut undone = past.pop().unwrap();
        assert!(undone.layers[0].path.starts_with(&backup));
        // The original of this one is still where it was.
        assert!(undone.request(1).json.contains("external-linked.png"));
        save(&mut undone, &mut []);
        assert!(photo.is_file() && background.is_file());
        assert_eq!(assets(&pkg).len(), count);

        // Undone while a save without it was running, an unused copy is stored by the next one.
        undone.layers.clear();
        save(&mut undone, &mut []);
        let mut removed = undone.clone();
        library::remove(&mut removed, "a_used");
        let history = collect_history_ids(&removed, std::slice::from_ref(&undone), &[]);
        let stamp = undone.opened_stamp.clone().unwrap();
        let out = save_over(&removed, &stamp, 0., &history, Some(&backup)).unwrap();
        assert!(!photo.exists());
        update_deck_after_save(&mut undone, &out, false, &mut vec![]);
        undone.opened_stamp = Some(out.stamp);
        save(&mut undone, &mut []);
        assert!(photo.is_file());
        assert_eq!(assets(&pkg)["a_used"]["extraAsset"], "keep");
        // Nothing is taken away when there's no room to keep it for undo.
        let stamp = undone.opened_stamp.clone().unwrap();
        let ids = ["a_used".to_owned()].into();
        assert!(save_over(&removed, &stamp, 0., &ids, None).is_err() && photo.is_file());

        // Without undo to need them, nothing is kept.
        let kept = fs::read_dir(&backup).unwrap().count();
        library::remove(&mut undone, "a_used");
        save(&mut undone, &mut []);
        assert!(!photo.exists());
        assert_eq!(fs::read_dir(&backup).unwrap().count(), kept);
        fs::remove_dir_all(root).unwrap();
    }

    fn assets(pkg: &Path) -> HashMap<String, Value> {
        let doc: Value =
            serde_json::from_slice(&fs::read(pkg.join("project.json")).unwrap()).unwrap();
        { doc["assets"].as_array().unwrap().iter() }
            .map(|a| (a["id"].as_str().unwrap().to_owned(), a.clone()))
            .collect()
    }

    #[test]
    fn photos_links_are_stored_on_slides_and_let_go_once_photos_has_them() {
        let root = temp_root("photos").canonicalize().unwrap();
        let (pkg, _) = make_project(&root, "Photos");
        let stored = pkg.join("Media/photos.heic");
        fs::write(&stored, b"photo").unwrap();
        let mut deck = Deck::open(&pkg).unwrap();
        let save = |deck: &mut Deck, history: &[&str], photos: PhotosCheck| {
            let history = history.iter().map(|id| (*id).to_owned()).collect();
            let stamp = deck.opened_stamp.clone().unwrap();
            let dir = Some(root.as_path());
            let out =
                save_over_with_hook(deck, &stamp, 0., &history, dir, photos, |_| Ok(())).unwrap();
            update_deck_after_save(deck, &out, true, &mut vec![]);
            deck.opened_stamp = Some(out.stamp);
        };
        let at = |deck: &Deck| {
            deck.media
                .iter()
                .find(|m| m.id == "a_photos")
                .unwrap()
                .path
                .clone()
        };

        // Without access nobody can tell, so the copy stays. Nor does it go when Photos lost it.
        save(&mut deck, &[], |ids| vec![None; ids.len()]);
        assert_eq!((stored.is_file(), at(&deck)), (true, stored.clone()));
        save(&mut deck, &[], |ids| vec![Some(false); ids.len()]);
        assert_eq!((stored.is_file(), at(&deck)), (true, stored.clone()));

        // Photos has it, but undo could bring it back on a slide.
        let before = deck.clone();
        save(&mut deck, &["a_photos"], |ids| vec![Some(true); ids.len()]);
        assert!(!stored.exists() && at(&deck).is_file());
        assert_eq!(assets(&pkg)["a_photos"]["origin"]["photosID"], "PH-LOCAL-1");
        // The copy kept for undo is stored again when a slide shows it, and then let go.
        let m = deck
            .media
            .iter()
            .find(|m| m.id == "a_photos")
            .unwrap()
            .clone();
        let layer = Layer::from_media(&m, 0, 100., 100.);
        let id = edit::insert_on_slide(&mut deck, layer);
        save(&mut deck, &[], |ids| vec![Some(true); ids.len()]);
        assert_eq!((stored.is_file(), at(&deck)), (true, stored.clone()));
        deck.layers.retain(|l| l.id != id);
        save(&mut deck, &[], |ids| vec![Some(true); ids.len()]);
        assert!(!stored.exists() && at(&deck).as_os_str().is_empty());
        assert_eq!(assets(&pkg).len(), before.media.len() - 1, "pasted goes");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn unreadable_links_on_slides_are_saved_as_links() {
        let root = temp_root("unread");
        let (pkg, _) = make_project(&root, "Unread");
        let mut deck = Deck::open(&pkg).unwrap();
        let m = deck
            .media
            .iter()
            .find(|m| m.id == "a_photos")
            .unwrap()
            .clone();
        assert!(m.path.as_os_str().is_empty());
        edit::insert_on_slide(&mut deck, Layer::from_media(&m, 0, 100., 100.));
        let copy = root.join("Copy.openscrl");
        save_copy(&deck, &copy).unwrap();
        assert!(!copy.join("Media/photos.heic").exists());
        let again = Deck::open(&copy).unwrap();
        let layer = again
            .layers
            .iter()
            .find(|l| l.asset_id() == Some("a_photos"));
        assert!(layer.is_some() && again.skipped == 0);
        assert!(!again.media.iter().any(|m| m.id == "a_pasted"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn new_media_is_recorded_by_where_it_came_from() {
        let root = temp_root("origins");
        let (pkg, _) = make_project(&root, "Origins");
        let mut deck = Deck::open(&pkg).unwrap();
        let file = root.join("picked.png");
        write_png(&file, 5, 5, 77);
        let item = |id: &str, origin: Origin| Media {
            id: id.into(),
            name: "IMG_2.png".into(),
            path: file.clone(),
            size: [5., 5.],
            origin,
            ..Media::default()
        };
        let moved = root.join("moved.png");
        write_png(&moved, 6, 6, 120);
        let media = Arc::make_mut(&mut deck.media);
        media.push(item("n_photo", Origin::Photos("PH-2".into())));
        media.push(item("n_pasted", Origin::Pasted));
        media.push(item("n_shown", Origin::Pasted));
        let linked = media.iter_mut().find(|m| m.id == "a_linked").unwrap();
        (linked.origin, linked.path) = (Origin::File(moved.clone()), moved.clone());
        let shown = media.last().unwrap().clone();
        edit::insert_on_slide(&mut deck, Layer::from_media(&shown, 0, 100., 100.));

        let copy = root.join("Copy.openscrl");
        save_copy(&deck, &copy).unwrap();
        let saved = assets(&copy);
        let origin = |id: &str| saved[id]["origin"].clone();
        assert_eq!(
            origin("n_photo"),
            json!({"kind": "photos", "photosID": "PH-2"})
        );
        assert_eq!(saved["n_photo"]["hash"], sha256_file(&file).unwrap());
        assert_eq!(origin("n_shown"), json!({"kind": "pasted"}));
        let link = origin("a_linked");
        assert_eq!(
            (&link["kind"], &link["path"]),
            (&json!("file"), &json!(moved))
        );
        assert_eq!(link["bookmark"].is_string(), cfg!(target_os = "macos"));
        assert!(!saved.contains_key("n_pasted"));
        let stored = fs::read_dir(copy.join("Media")).unwrap().count();
        assert_eq!(stored, 3, "two from before and the pasted photo on a slide");
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn save_over_refuses_when_project_changed_underneath() {
        let root = temp_root("changed");
        let (pkg, _) = make_project(&root, "Conflict");
        let mut deck = Deck::open(&pkg).unwrap();
        let stamp = deck.opened_stamp.clone().unwrap();

        // Edit in memory.
        let text = edit::make_text(&deck, 0, None);
        edit::insert_on_slide(&mut deck, text);

        // External edit to project.json underneath (even within the same mtime second!).
        let mut ext: Value =
            serde_json::from_slice(&fs::read(pkg.join("project.json")).unwrap()).unwrap();
        ext["externalMarker"] = json!("from-other-app");
        let ext_bytes = serde_json::to_vec_pretty(&ext).unwrap();
        fs::write(pkg.join("project.json"), &ext_bytes).unwrap();

        let err = save_over(&deck, &stamp, 0., &HashSet::new(), None)
            .err()
            .expect("must refuse external json change");
        assert!(format!("{err:#}").contains("changed on disk"));
        assert_eq!(fs::read(pkg.join("project.json")).unwrap(), ext_bytes);

        // Now open fresh and modify Media/ underneath instead.
        let deck2 = Deck::open(&pkg).unwrap();
        let stamp2 = deck2.opened_stamp.clone().unwrap();
        write_png(&pkg.join("Media/extra.png"), 2, 2, 10);
        let err = save_over(&deck2, &stamp2, 0., &HashSet::new(), None)
            .err()
            .expect("must refuse external media change");
        assert!(format!("{err:#}").contains("changed on disk"));
        assert!(pkg.join("Media/extra.png").is_file());

        // Deleted project underneath refuses cleanly.
        let deck3 = Deck::open(&pkg).unwrap();
        let stamp3 = deck3.opened_stamp.clone().unwrap();
        fs::remove_dir_all(&pkg).unwrap();
        assert!(save_over(&deck3, &stamp3, 0., &HashSet::new(), None).is_err());

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn save_over_readonly_folder_and_failed_readback_leave_original_untouched() {
        let root = temp_root("failures");
        let ro_dir = root.join("readonly");
        fs::create_dir(&ro_dir).unwrap();
        let (pkg, _) = make_project(&ro_dir, "Protected");
        let orig_json = fs::read(pkg.join("project.json")).unwrap();
        let orig_media = fs::read(pkg.join("Media/used.png")).unwrap();

        let mut deck = Deck::open(&pkg).unwrap();
        let stamp = deck.opened_stamp.clone().unwrap();
        let text = edit::make_text(&deck, 0, None);
        edit::insert_on_slide(&mut deck, text);

        // 1. Simulated corrupt/truncated staged write caught by readback verification before swap.
        let err = save_over_with_hook(
            &deck,
            &stamp,
            0.,
            &HashSet::new(),
            None,
            |ids| vec![None; ids.len()],
            |tmp| {
                fs::write(tmp.join("project.json"), b"{corrupt json")?;
                Ok(())
            },
        )
        .err()
        .expect("corrupt staged package must fail verification");
        assert!(format!("{err:#}").contains("readback"));
        assert_eq!(fs::read(pkg.join("project.json")).unwrap(), orig_json);
        assert_eq!(fs::read(pkg.join("Media/used.png")).unwrap(), orig_media);
        assert_eq!(fs::read_dir(&ro_dir).unwrap().count(), 2);

        // 2. Missing media with no original fails before swap and leaves original untouched.
        let bad_deck = {
            let mut d = deck.clone();
            let mut m = (*d.media).clone();
            m.push(Media {
                id: "ghost".into(),
                name: "ghost.png".into(),
                path: root.join("does-not-exist.png"),
                video: false,
                size: [10., 10.],
                duration: 0.,
                origin: Origin::Copied,
                ..Media::default()
            });
            d.media = Arc::new(m);
            d
        };
        assert!(save_over(&bad_deck, &stamp, 0., &HashSet::new(), None).is_err());
        assert_eq!(fs::read(pkg.join("project.json")).unwrap(), orig_json);
        assert_eq!(fs::read_dir(&ro_dir).unwrap().count(), 2);

        // 3. Read-only parent directory fails cleanly and leaves original untouched.
        fs::set_permissions(&ro_dir, fs::Permissions::from_mode(0o555)).unwrap();
        let ro_res = save_over(&deck, &stamp, 0., &HashSet::new(), None);
        // Restore permissions before asserting so cleanup always succeeds (and skip assertion if running as root).
        fs::set_permissions(&ro_dir, fs::Permissions::from_mode(0o755)).unwrap();
        let is_root = fs::metadata("/proc/self")
            .map(|m| m.uid() == 0)
            .unwrap_or(false);
        if !is_root {
            assert!(ro_res.is_err());
            assert_eq!(fs::read(pkg.join("project.json")).unwrap(), orig_json);
            assert_eq!(fs::read(pkg.join("Media/used.png")).unwrap(), orig_media);
        }

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn edits_joined_to_the_last_step_still_need_saving() {
        let mut save = SaveState::default();
        save.remember(80);
        // A save starts, and the same slider moves again before it finishes.
        let saving = save.state_id;
        save.mark_merged_edit();
        save.saved_state_id = Some(saving);
        assert!(save.is_edited());
        save.step(true);
        assert!(save.is_edited());

        let mut save = SaveState::default();
        save.remember(80);
        save.step(true);
        assert!(!save.is_edited());
    }

    #[test]
    fn save_first_untitled_then_edit_and_save_over() {
        let root = temp_root("untitled-first");
        let img = root.join("pic.png");
        write_png(&img, 12, 12, 77);

        let mut deck = Deck::new();
        deck.media = Arc::new(vec![Media {
            id: "m1".into(),
            name: "pic.png".into(),
            path: img,
            video: false,
            size: [12., 12.],
            duration: 0.,
            ..Media::default()
        }]);
        edit::place_media(&mut deck, 0, None, "m1").unwrap();

        let dest = root.join("BrandNew.openscrl");
        let out1 = save_first(&deck, &dest, 0.).unwrap();
        update_deck_after_save(&mut deck, &out1, true, &mut vec![]);
        assert_eq!(deck.name, "BrandNew");
        assert!(dest.join("project.json").is_file());

        // Edit and save over the newly created package.
        let text = edit::make_text(&deck, 0, None);
        let text_id = edit::insert_on_slide(&mut deck, text);
        let out2 = save_over(
            &deck,
            &out1.stamp,
            out1.doc["updatedAt"].as_f64().unwrap(),
            &HashSet::new(),
            None,
        )
        .unwrap();
        let reopened = Deck::open(&out2.target).unwrap();
        assert!(reopened.layers.iter().any(|l| l.id == text_id));
        assert_eq!(reopened.layers.len(), 2);

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn project_snapshot_json_captures_live_edits_and_media_paths() {
        let root = temp_root("snapshot");
        let (pkg, _) = make_project(&root, "Snap");
        let extra = root.join("extra.png");
        write_png(&extra, 12, 8, 150);

        let mut deck = Deck::open(&pkg).unwrap();
        let mut media = (*deck.media).clone();
        media.push(Media {
            id: "new1".into(),
            name: "extra.png".into(),
            path: extra.clone(),
            video: false,
            size: [12., 8.],
            duration: 0.,
            ..Media::default()
        });
        deck.media = Arc::new(media);
        let placed = edit::place_media(&mut deck, 0, None, "new1").unwrap();

        let raw = project_snapshot_json(&deck).unwrap();
        let val: Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(val["project"]["name"], json!("Snap"));
        assert_eq!(val["project"]["slideOrder"].as_array().unwrap().len(), 2);
        assert!(val["project"]["layers"][&placed].is_object());
        assert_eq!(
            val["files"]["new1"],
            json!(extra.to_string_lossy().as_ref())
        );
        assert!(
            val["files"]["a_used"]
                .as_str()
                .is_some_and(|p| p.ends_with("used.png"))
        );

        #[cfg(target_os = "macos")]
        {
            use std::ffi::CString;
            use std::os::unix::ffi::OsStrExt;
            unsafe extern "C" {
                fn studio_export_test(
                    json: *const u8,
                    len: usize,
                    out_path: *const std::ffi::c_char,
                    format: *const std::ffi::c_char,
                    quality: f64,
                    scale: f64,
                    zip: bool,
                    range: *const std::ffi::c_char,
                ) -> bool;
            }
            let run = |out: &Path, fmt: &str, q: f64, scale: f64, zip: bool, range: &str| {
                let c_out = CString::new(out.as_os_str().as_bytes()).unwrap();
                let c_fmt = CString::new(fmt).unwrap();
                let c_range = CString::new(range).unwrap();
                unsafe {
                    studio_export_test(
                        raw.as_ptr(),
                        raw.len(),
                        c_out.as_ptr(),
                        c_fmt.as_ptr(),
                        q,
                        scale,
                        zip,
                        c_range.as_ptr(),
                    )
                }
            };
            // JPEG 2x folder export of slide 1 only.
            let jpg_dir = root.join("out-jpg");
            assert!(run(&jpg_dir, "jpeg", 0.85, 2.0, false, "1"));
            assert!(jpg_dir.join("01.jpg").is_file());
            assert!(!jpg_dir.join("02.jpg").exists());
            let (w, h) = image::image_dimensions(jpg_dir.join("01.jpg")).unwrap();
            assert_eq!((w, h), (200, 200));

            // HEIC ZIP export of all slides.
            let heic_zip = root.join("out-heic.zip");
            assert!(run(&heic_zip, "heic", 0.9, 1.0, true, ""));
            assert!(heic_zip.is_file());
            assert!(fs::metadata(&heic_zip).unwrap().len() > 100);
        }

        fs::remove_dir_all(root).unwrap();
    }
}
