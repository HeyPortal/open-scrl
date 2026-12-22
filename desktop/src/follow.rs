//! Keeps up with a project that's renamed or moved while it's open, such as in Finder.
use crate::{
    Studio,
    scene::{Deck, Media},
};
use gpui::Context;
use std::{
    fs::{File, OpenOptions},
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

/// How often a window that's drawing looks for its project.
const LOOK: Duration = Duration::from_millis(500);

/// A project's folder, held open. It stays the same folder wherever it goes on its disk.
#[derive(Default)]
pub struct Held {
    folder: Option<File>,
    looked: Option<Instant>,
    /// The project isn't anywhere it can be found.
    lost: bool,
}

impl Held {
    pub fn new(project: &Path) -> Self {
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(target_os = "macos")]
        {
            use std::os::unix::fs::OpenOptionsExt;
            // Lets its disk be ejected.
            const O_EVTONLY: i32 = 0x8000;
            options.custom_flags(O_EVTONLY);
        }
        Self {
            folder: options.open(project).ok(),
            ..Self::default()
        }
    }
    /// Where the folder is now.
    #[cfg(target_os = "macos")]
    fn path(&self) -> Option<PathBuf> {
        use std::{
            ffi::{CStr, OsStr, c_char, c_int},
            os::{fd::AsRawFd, unix::ffi::OsStrExt},
        };
        const F_GETPATH: c_int = 50;
        const MAXPATHLEN: usize = 1024;
        unsafe extern "C" {
            fn fcntl(file: c_int, command: c_int, ...) -> c_int;
        }
        let file = self.folder.as_ref()?.as_raw_fd();
        let mut path = [0u8; MAXPATHLEN];
        // SAFETY: The file is open, and F_GETPATH writes at most MAXPATHLEN bytes.
        let found = unsafe { fcntl(file, F_GETPATH, path.as_mut_ptr().cast::<c_char>()) };
        let path = CStr::from_bytes_until_nul(&path).ok()?;
        (found != -1).then(|| OsStr::from_bytes(path.to_bytes()).into())
    }
    #[cfg(target_os = "linux")]
    fn path(&self) -> Option<PathBuf> {
        use std::os::fd::AsRawFd;
        let file = self.folder.as_ref()?.as_raw_fd();
        std::fs::read_link(format!("/proc/self/fd/{file}")).ok()
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    fn path(&self) -> Option<PathBuf> {
        None
    }
}

fn is_project(folder: &Path) -> bool {
    folder.join("project.json").is_file()
}

type Shared = Vec<(Arc<Vec<Media>>, Arc<Vec<Media>>)>;

/// Points a document at the place its project moved to. `done` has the media lists that undo
/// steps share.
fn point(deck: &mut Deck, old: &Path, new: &Path, done: &mut Shared) {
    let moved = |path: &Path| path.strip_prefix(old).ok().map(|rest| new.join(rest));
    if deck.project.as_deref() == Some(old) {
        deck.project = Some(new.into());
        if let Some(name) = new.file_stem() {
            deck.name = name.to_string_lossy().into_owned();
        }
    }
    let shared = done.iter().find(|(from, _)| Arc::ptr_eq(from, &deck.media));
    deck.media = if let Some((_, media)) = shared {
        media.clone()
    } else {
        let mut media = (*deck.media).clone();
        for m in &mut media {
            m.path = moved(&m.path).unwrap_or(std::mem::take(&mut m.path));
        }
        let media = Arc::new(media);
        done.push((deck.media.clone(), media.clone()));
        media
    };
    for layer in &mut deck.layers {
        layer.point(moved);
    }
}

impl Studio {
    /// Looks for the project now and then. Called whenever the window draws.
    pub(crate) fn look_for_project(&mut self, cx: &mut Context<Self>) {
        let (now, held) = (cx.background_executor().now(), &mut self.save.held);
        if held.looked.is_none_or(|at| now >= at + LOOK) {
            held.looked = Some(now);
            self.follow_project(cx);
        }
    }

    /// Goes on with the project where it is now, if it isn't where it was.
    pub(crate) fn follow_project(&mut self, cx: &mut Context<Self>) {
        // What's being written still says where it was.
        if self.busy || self.save.auto.writing || !self.has_home() {
            return;
        }
        let Some(old) = self.deck.project.clone() else {
            return;
        };
        if is_project(&old) {
            if std::mem::take(&mut self.save.held.lost) {
                // It's back, so there's somewhere to write to again.
                self.save.auto.try_again();
                cx.notify();
            }
            return;
        }
        let Some(new) = { self.save.held.path() }.filter(|new| *new != old && is_project(new))
        else {
            self.save.held.lost = true;
            return;
        };
        self.moved_to(&old, &new, cx);
    }

    /// Takes in that the project went from `old` to `new`.
    pub(crate) fn moved_to(&mut self, old: &Path, new: &Path, cx: &mut Context<Self>) {
        if let Err(e) = crate::backend::register_session(new, Some(old)) {
            eprintln!("Cannot register moved session: {e:#}");
        }
        let was = self.deck.media.clone();
        let mut done = vec![];
        for deck in self.every_deck() {
            point(deck, old, new, &mut done);
        }
        for (was, m) in was.iter().zip(self.deck.media.iter()) {
            self.frames.moved(&was.path, &m.path);
        }
        crate::welcome::recent(new);
        self.save.held.lost = false;
        self.save.auto.try_again();
        self.last_set = None;
        // It's drawn from other files now, but there's nothing new to save.
        self.revision += 1;
        self.dirty = true;
        cx.notify();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn a_held_folder_is_found_wherever_it_goes() {
        let root = std::env::temp_dir().join(format!("scrl-held-{}", crate::scene::uid()));
        fs::create_dir_all(root.join("A")).unwrap();
        fs::create_dir(root.join("inside")).unwrap();
        let root = root.canonicalize().unwrap();
        let held = Held::new(&root.join("A"));
        assert_eq!(held.path(), Some(root.join("A")));
        fs::rename(root.join("A"), root.join("Ünï çode")).unwrap();
        assert_eq!(held.path(), Some(root.join("Ünï çode")));
        fs::rename(root.join("Ünï çode"), root.join("inside/B")).unwrap();
        assert_eq!(held.path(), Some(root.join("inside/B")));
        // The folder it's in can move as well.
        fs::rename(root.join("inside"), root.join("other")).unwrap();
        assert_eq!(held.path(), Some(root.join("other/B")));
        fs::remove_dir(root.join("other/B")).unwrap();
        assert!(held.path().is_none_or(|p| !p.exists()));
        fs::remove_dir_all(root).unwrap();
    }
}
