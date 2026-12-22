//! Keeps edits without being asked. A saved project is written in place shortly after each edit.
//! A new one goes to a folder of its own until it's saved somewhere, and opens again at the next
//! launch if the app stopped before that.
use crate::{
    Studio,
    save::PendingAction,
    scene::{Deck, uid},
};
use anyhow::{Context as _, Result};
use gpui::{App, Context, Window};
use std::{
    fs,
    path::{Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

/// How long edits have to stop for, and how long they can go on for, before they're written.
const QUIET: Duration = Duration::from_secs(2);
const LONGEST: Duration = Duration::from_secs(20);
/// A project that's slow to write is written less often, to use a tenth of the time at most.
const REST: u32 = 10;
/// Tries again this often while something else is going on.
const RETRY: Duration = Duration::from_millis(500);
/// How long until the project on disk is kept as a version again.
const VERSIONS: Duration = Duration::from_secs(60 * 60);
/// Marks a folder whose project has been saved elsewhere.
const DONE: &str = "saved";

static ON: AtomicBool = AtomicBool::new(true);
/// For scripts, which mustn't change the projects they open.
pub fn turn_off() {
    ON.store(false, Ordering::Relaxed);
}
pub fn on() -> bool {
    ON.load(Ordering::Relaxed)
}

#[cfg(test)]
thread_local! {
    /// Each test has its own.
    pub static TEST_ROOT: std::cell::RefCell<Option<PathBuf>> = const { std::cell::RefCell::new(None) };
}

/// Where new projects are kept. `SCRL_AUTOSAVE_DIR` replaces it, for checks.
fn root() -> Option<PathBuf> {
    #[cfg(test)]
    return TEST_ROOT.with_borrow(Clone::clone);
    #[cfg_attr(test, allow(unreachable_code))]
    if let Some(dir) = std::env::var_os("SCRL_AUTOSAVE_DIR") {
        return Some(dir.into());
    }
    let home = PathBuf::from(std::env::var_os("HOME")?);
    Some(home.join(if cfg!(target_os = "macos") {
        "Library/Application Support/Open-SCRL/Autosave"
    } else {
        ".local/share/open-scrl/autosave"
    }))
}

/// A new project's own folder. It goes away with this, and stays behind if the app crashes.
#[derive(Debug)]
pub struct Scratch {
    folder: PathBuf,
    /// Leaves the folder where it is.
    keep: bool,
    /// Held while the project is open, so another copy of the app leaves it alone.
    _lock: fs::File,
}

impl Scratch {
    fn create(root: &Path) -> Result<Self> {
        let folder = root.join(uid());
        fs::create_dir_all(&folder)
            .with_context(|| format!("Cannot write in '{}'", root.display()))?;
        Self::claim(&folder).context("Cannot keep this project")
    }
    /// Takes over a folder, unless it's in use.
    fn claim(folder: &Path) -> Option<Self> {
        let lock = fs::File::create(folder.join("lock")).ok()?;
        lock.try_lock().ok()?;
        Some(Self {
            folder: folder.into(),
            keep: false,
            _lock: lock,
        })
    }
    /// The folder a project is in, if it's one that was never saved anywhere else.
    fn around(project: &Path, root: &Path) -> Option<Self> {
        let folder = project.parent()?;
        let root = root.canonicalize().ok()?;
        (folder.parent()? == root).then(|| Self::claim(folder))?
    }
    pub fn holds(&self, project: &Path) -> bool {
        project.parent().is_some_and(|p| {
            p == self.folder || self.folder.canonicalize().is_ok_and(|folder| p == folder)
        })
    }
    /// Where a project called `name` goes in it.
    fn project(&self, name: &str) -> PathBuf {
        let name = name.replace(['/', ':'], "-");
        self.folder.join(format!("{name}.openscrl"))
    }
    fn leave(mut self) {
        self.keep = true;
    }
    /// Its media is still in use, but there's nothing to recover from it.
    pub fn retire(&self) {
        if let Err(e) = fs::File::create(self.folder.join(DONE)) {
            eprintln!("Cannot mark a project as saved: {e}");
        }
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        if self.keep || std::thread::panicking() {
            return;
        }
        // If something is still being written there, the mark keeps it from being recovered.
        self.retire();
        let _ = fs::remove_dir_all(&self.folder);
    }
}

/// Projects left in `root` when the app stopped without closing them, oldest first.
fn left_behind(root: &Path) -> Vec<PathBuf> {
    let mut found = vec![];
    for entry in fs::read_dir(root).into_iter().flatten().flatten() {
        let folder = entry.path();
        if !folder.is_dir() {
            continue;
        }
        let Some(scratch) = Scratch::claim(&folder) else {
            continue;
        };
        let project = { fs::read_dir(&folder).into_iter().flatten().flatten() }
            .map(|e| e.path())
            .find(|p| p.join("project.json").is_file() && p.extension().is_some());
        match project {
            Some(project) if !folder.join(DONE).exists() => {
                scratch.leave();
                let time = fs::metadata(project.join("project.json")).and_then(|m| m.modified());
                found.push((time.ok(), project));
            }
            _ => drop(scratch),
        }
    }
    found.sort();
    found.into_iter().map(|(_, project)| project).collect()
}

/// New projects to open again because the app stopped without closing them.
pub fn recoverable() -> Vec<PathBuf> {
    root().map(|root| left_behind(&root)).unwrap_or_default()
}

/// When to write a project.
#[derive(Debug, Default)]
pub struct Timing {
    /// The last edit seen, and when.
    seen: Option<(u64, Instant)>,
    /// When the oldest edit that isn't written was seen.
    first: Option<Instant>,
    /// Not before this, because writing takes long.
    rest: Option<Instant>,
}

impl Timing {
    fn note(&mut self, edit: u64, now: Instant) {
        if self.seen.is_none_or(|(seen, _)| seen != edit) {
            self.seen = Some((edit, now));
            self.first.get_or_insert(now);
        }
    }
    fn wait(&self, now: Instant) -> Duration {
        let paused = self.seen.map(|(_, at)| at + QUIET);
        let latest = self.first.map(|at| at + LONGEST);
        let due = paused
            .zip(latest)
            .map(|(paused, latest)| paused.min(latest));
        due.max(self.rest)
            .map_or(Duration::ZERO, |due| due.saturating_duration_since(now))
    }
    fn wrote(&mut self, edit: u64, took: Duration, now: Instant) {
        // An edit made in the meantime is still waiting.
        self.first = self.seen.filter(|(seen, _)| *seen != edit).map(|s| s.1);
        self.rest = Some(now + took * REST);
    }
}

/// What a project has been written as, and when it should be again.
#[derive(Debug, Default)]
pub struct Autosave {
    /// Where the project is until it's saved somewhere.
    pub scratch: Option<Scratch>,
    /// Folders the project was in before it was saved. Undo can still need their media.
    retired: Vec<Scratch>,
    /// The state on disk, wherever that is.
    pub kept: Option<u64>,
    /// The revision that was written while text was being typed.
    typed: Option<u64>,
    /// An autosave is being written.
    pub writing: bool,
    /// What to do once it's written.
    pub next: Option<PendingAction>,
    /// The state and revision that couldn't be written, and why.
    pub failed: Option<(u64, u64, String)>,
    /// The user knows that writing fails.
    warned: bool,
    /// A task is waiting to write.
    watching: bool,
    timing: Timing,
    /// When the project on disk was last kept as a version. None if it should be next time.
    version: Option<Instant>,
}

impl Autosave {
    /// For a project that's on disk as it is.
    pub fn opened() -> Self {
        Self {
            kept: Some(0),
            ..Self::default()
        }
    }
    /// Notes that a project was written as it was at `revision`.
    pub fn wrote(&mut self, state: u64, revision: u64, typing: bool, took: Duration, now: Instant) {
        // Text that's still being typed has no state of its own yet.
        self.kept = (!typing).then_some(state);
        self.typed = typing.then_some(revision);
        self.failed = None;
        self.warned = false;
        self.timing.wrote(revision, took, now);
    }
    /// Something the project can store turned up, such as an original from Photos. A project
    /// that hasn't been changed is left as it is.
    pub fn store_again(&mut self) {
        if self.kept != Some(0) {
            self.kept = None;
        }
    }
    /// The project has a place of its own now.
    pub fn retire(&mut self) {
        if let Some(scratch) = self.scratch.take() {
            scratch.retire();
            self.retired.push(scratch);
        }
    }
    /// Writing failed because of where the project was, which is different now.
    pub fn try_again(&mut self) {
        if self.failed.take().is_some() {
            (self.warned, self.version) = (false, None);
        }
    }
    /// Does something once what's going on is done. Closing and quitting come before the rest.
    pub fn queue(&mut self, action: PendingAction) {
        let leaving = |a: &PendingAction| matches!(a, PendingAction::Close | PendingAction::Quit);
        if leaving(&action) || !self.next.as_ref().is_some_and(leaving) {
            self.next = Some(action);
        }
    }
    /// Whether what's on disk should be kept as a version before it's written over.
    pub fn version_due(&mut self) -> bool {
        let due = self.version.is_none_or(|at| at.elapsed() > VERSIONS);
        if due {
            self.version = Some(Instant::now());
        }
        due
    }
    /// The user saved this, so it's worth keeping.
    pub fn mark_version(&mut self) {
        self.version = None;
    }
}

impl Studio {
    /// Whether the project is somewhere the user put it.
    pub(crate) fn has_home(&self) -> bool {
        self.deck.project.is_some() && self.save.auto.scratch.is_none()
    }

    /// Text that's being typed and isn't written yet.
    fn unwritten_typing(&self) -> bool {
        let Some(t) = &self.typing else { return false };
        let layer = |layers: &[crate::scene::Layer]| layers.iter().position(|l| l.id == t.id);
        let changed = match (layer(&self.deck.layers), layer(&t.before.layers)) {
            (Some(now), Some(then)) => !t.before.layers[then].same(&self.deck.layers[now]),
            _ => true,
        };
        // Going back to the text there was before still leaves what was written out of date.
        let typed = self.save.auto.typed;
        (changed || typed.is_some()) && typed != Some(self.revision)
    }

    fn wants_writing(&self) -> bool {
        let auto = &self.save.auto;
        let now = (self.save.state_id, self.revision);
        let unwritten = if self.typing.is_some() {
            self.unwritten_typing()
        } else {
            auto.kept != Some(now.0) && (self.has_home() || self.is_edited())
        };
        let failed = { auto.failed.as_ref() }.is_some_and(|f| (f.0, f.1) == now);
        on() && unwritten && !failed
    }

    /// Writes the project soon if there's something new. Called whenever the window draws.
    pub(crate) fn watch(&mut self, window: &Window, cx: &mut Context<Self>) {
        self.look_for_project(cx);
        let idle = !self.busy && !self.save.auto.writing && !self.save.prompting;
        if idle && self.save.auto.next.is_some() {
            cx.defer_in(window, |s, window, cx| {
                if let Some(action) = s.save.auto.next.take() {
                    s.finish_first(action, window, cx);
                }
            });
        }
        if !self.wants_writing() {
            return;
        }
        let edit = self.revision;
        self.save
            .auto
            .timing
            .note(edit, cx.background_executor().now());
        if self.save.auto.writing || std::mem::replace(&mut self.save.auto.watching, true) {
            return;
        }
        cx.spawn_in(window, async move |this, cx| {
            while let Ok(Some(wait)) =
                this.update_in(cx, |s, window, cx| s.write_if_due(window, cx))
            {
                cx.background_executor().timer(wait).await;
            }
        })
        .detach();
    }

    /// Writes the project, or says how long to wait first.
    pub(crate) fn write_if_due(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Option<Duration> {
        if !self.wants_writing() {
            self.save.auto.watching = false;
            return None;
        }
        if self.save.auto.writing {
            // This starts again once that's done.
            self.save.auto.watching = false;
            return None;
        }
        // Whatever is being asked decides what happens to the project.
        if self.busy || self.save.prompting || self.drag.is_some() {
            return Some(RETRY);
        }
        let now = cx.background_executor().now();
        self.save.auto.timing.note(self.revision, now);
        let wait = self.save.auto.timing.wait(now);
        if !wait.is_zero() {
            return Some(wait);
        }
        self.save.auto.watching = false;
        self.write(true, None, window, cx);
        None
    }

    /// A folder for a project that has none.
    pub(crate) fn make_scratch(&mut self) -> Result<PathBuf> {
        let scratch = Scratch::create(&root().context("There's no home folder")?)?;
        let project = scratch.project(&self.deck.name);
        self.save.auto.scratch = Some(scratch);
        Ok(project)
    }

    /// Whether a project that just opened was never saved. It belongs to this window then.
    pub(crate) fn adopt_scratch(&mut self, project: &Path) -> bool {
        let root = root();
        self.save.auto.scratch = root.and_then(|root| Scratch::around(project, &root));
        self.save.auto.scratch.is_some()
    }

    pub(crate) fn could_not_write(
        &mut self,
        [state, revision]: [u64; 2],
        why: String,
        now: Instant,
    ) {
        let auto = &mut self.save.auto;
        auto.timing.wrote(revision, Duration::ZERO, now);
        auto.failed = Some((state, revision, why.clone()));
        if !std::mem::replace(&mut auto.warned, true) {
            self.say(format!("Your changes aren't being saved. {why}"));
        }
    }
}

/// Writes a document as a new project that was never saved, for a window to open.
pub fn copy_as_new(deck: &Deck, name: &str) -> Result<PathBuf> {
    let scratch = Scratch::create(&root().context("There's no home folder")?)?;
    let project = scratch.project(name);
    crate::save::save_copy(deck, &project)?;
    scratch.leave();
    Ok(project)
}

/// Opens new projects left by a crash, and says how many there were.
pub fn recover(cx: &mut App) -> usize {
    let found = if on() { recoverable() } else { vec![] };
    for path in &found {
        crate::welcome::open(path.clone(), cx);
    }
    found.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("scrl-autosave-{name}-{}", uid()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }
    fn project(scratch: &Scratch) -> PathBuf {
        let project = scratch.folder.join("Untitled.openscrl");
        fs::create_dir(&project).unwrap();
        fs::write(project.join("project.json"), "{}").unwrap();
        project
    }

    #[test]
    fn edits_are_written_after_a_pause_but_not_put_off_forever() {
        let (start, mut t) = (Instant::now(), Timing::default());
        let at = |s: f32| start + Duration::from_secs_f32(s);
        t.note(1, at(0.));
        assert_eq!(t.wait(at(0.)), QUIET);
        t.note(1, at(1.));
        assert_eq!(t.wait(at(1.)), Duration::from_secs(1));
        // Another edit starts the pause again.
        t.note(2, at(1.));
        assert_eq!(t.wait(at(1.)), QUIET);
        assert!(t.wait(at(3.)).is_zero());
        // Edits that don't stop are written anyway.
        for i in 3..40 {
            t.note(i, at(i as f32 / 2.));
        }
        assert_eq!(t.wait(at(19.5)), Duration::from_millis(500));
        // One made while that was written gets its own pause.
        t.note(40, at(20.));
        t.wrote(39, Duration::from_millis(10), at(20.));
        assert_eq!(t.wait(at(20.)), QUIET);
    }

    #[test]
    fn a_slow_disk_gets_a_rest() {
        let (start, mut t) = (Instant::now(), Timing::default());
        t.wrote(0, Duration::from_secs(3), start);
        t.note(1, start + Duration::from_secs(1));
        assert_eq!(
            t.wait(start + Duration::from_secs(1)),
            Duration::from_secs(29)
        );
    }

    #[test]
    fn a_new_project_is_recovered_only_when_nothing_has_it_open() {
        let root = folder("recover");
        let scratch = Scratch::create(&root).unwrap();
        let path = project(&scratch);
        assert!(left_behind(&root).is_empty(), "it's open");
        scratch.leave();
        assert_eq!(left_behind(&root), std::slice::from_ref(&path));
        // Looking leaves it for the window that opens it.
        assert_eq!(left_behind(&root), std::slice::from_ref(&path));
        let path = path.canonicalize().unwrap();
        let scratch = Scratch::around(&path, &root).unwrap();
        assert!(scratch.holds(&path));
        assert!(left_behind(&root).is_empty());
        // Closing the window without saving removes it.
        drop(scratch);
        assert!(!path.exists());
        assert!(Scratch::around(Path::new("/tmp/Other.openscrl"), &root).is_none());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_project_that_was_saved_elsewhere_is_not_recovered() {
        let root = folder("saved");
        let mut auto = Autosave::opened();
        let scratch = Scratch::create(&root).unwrap();
        let path = project(&scratch);
        auto.scratch = Some(scratch);
        auto.retire();
        assert!(auto.scratch.is_none() && path.is_dir(), "undo may need it");
        // As if the app crashed.
        for scratch in auto.retired.drain(..) {
            scratch.leave();
        }
        assert!(left_behind(&root).is_empty());
        assert!(!path.exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn versions_are_kept_at_the_start_after_saving_and_every_hour() {
        let mut auto = Autosave::opened();
        assert!(auto.version_due());
        assert!(!auto.version_due());
        auto.mark_version();
        assert!(auto.version_due());
        auto.version = Instant::now().checked_sub(VERSIONS + Duration::from_secs(1));
        assert!(auto.version.is_none() || auto.version_due());
    }
}
