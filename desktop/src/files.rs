//! What the File menu does with a whole project: renaming, moving and duplicating it.
use crate::{
    Studio, autosave, links,
    save::{DiskStamp, PendingAction},
    welcome,
};
use anyhow::{Context as _, Result, ensure};
use gpui::{AppContext as _, Context, Window};
use std::{
    io::ErrorKind,
    path::{Path, PathBuf},
};

/// The file a project called `name` is kept in, beside `project`.
fn renamed(project: &Path, name: &str) -> Result<PathBuf> {
    let name = name.trim();
    let name = name.strip_suffix(".openscrl").unwrap_or(name).trim_end();
    ensure!(!name.is_empty(), "A project needs a name.");
    ensure!(!name.starts_with('.'), "A name can’t start with a period.");
    // Finder shows a slash in a name as one too, and keeps it as a colon.
    let file = format!("{}.openscrl", name.replace('/', ":"));
    Ok(project.with_file_name(file))
}

/// Moves a project to a place where there's nothing yet.
fn relocate(from: &Path, to: &Path) -> Result<()> {
    let name = to.file_stem().unwrap_or_default().to_string_lossy();
    // Changing only the case of a name finds the project itself there.
    let itself = to.canonicalize().ok() == from.canonicalize().ok();
    ensure!(
        itself || to.symlink_metadata().is_err(),
        "There’s already something called “{name}” there."
    );
    match std::fs::rename(from, to) {
        Err(e) if e.kind() == ErrorKind::CrossesDevices => crate::backend::move_item(from, to),
        done => done.context("The project couldn’t be moved."),
    }
}

impl Studio {
    /// Asks for another name or folder. A project that was never saved is saved first, which asks
    /// for both.
    pub(crate) fn ask_where(&mut self, rename: bool, window: &mut Window, cx: &mut Context<Self>) {
        self.settle(cx);
        self.follow_project(cx);
        if !self.has_home() {
            return self.save(window, cx);
        }
        #[cfg(target_os = "macos")]
        if let Some(project) = &self.deck.project {
            self.panels.ask_where(rename, project);
        }
        let _ = rename;
    }

    pub(crate) fn rename_project(
        &mut self,
        name: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.follow_project(cx);
        let Some(project) = self.deck.project.as_ref().filter(|_| self.has_home()) else {
            return;
        };
        match renamed(project, name) {
            Ok(to) => self.finish_first(PendingAction::MoveTo(to), window, cx),
            Err(e) => {
                self.say(format!("Couldn’t rename. {e:#}"));
                cx.notify();
            }
        }
    }

    pub(crate) fn move_project(
        &mut self,
        folder: &Path,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.follow_project(cx);
        let project = self.deck.project.as_ref().filter(|_| self.has_home());
        if let Some(file) = project.and_then(|p| p.file_name()) {
            let to = folder.join(file);
            self.finish_first(PendingAction::MoveTo(to), window, cx);
        }
    }

    /// Moves the project once nothing else is using its files.
    pub(crate) fn move_to(&mut self, to: PathBuf, window: &mut Window, cx: &mut Context<Self>) {
        let Some(from) = self.deck.project.clone().filter(|p| *p != to) else {
            return;
        };
        let stamp = self.save.disk_stamp.clone();
        self.busy = true;
        self.say("Moving…");
        cx.notify();
        let renames = from.parent() == to.parent();
        let job = cx.background_spawn({
            let from = from.clone();
            async move {
                // Another disk can keep times less exactly, which would look like someone else's change.
                let known = DiskStamp::capture(&from).ok() == stamp;
                relocate(&from, &to)?;
                let to = to.canonicalize().unwrap_or(to);
                let stamp = known.then(|| DiskStamp::capture(&to).ok()).flatten();
                anyhow::Ok((to, stamp))
            }
        });
        cx.spawn_in(window, async move |this, cx| {
            let result = job.await;
            this.update_in(cx, |s, window, cx| {
                s.busy = false;
                match result {
                    Ok((to, stamp)) => {
                        s.save.disk_stamp = stamp.or(s.save.disk_stamp.take());
                        s.save.held = crate::follow::Held::new(&to);
                        s.moved_to(&from, &to, cx);
                        let folder = to.parent().and_then(Path::file_name);
                        s.say(match folder {
                            Some(folder) if !renames => {
                                format!("Moved to {}", folder.to_string_lossy())
                            }
                            _ => format!("Renamed to {}", s.deck.name),
                        });
                    }
                    Err(e) if renames => s.say(format!("Couldn’t rename. {e:#}")),
                    Err(e) => s.say(format!("Couldn’t move. {e:#}")),
                }
                s.watch(window, cx);
                cx.notify();
            })
            .ok();
        })
        .detach();
    }

    /// Opens a copy in a window of its own, as a project that isn't saved anywhere yet.
    pub(crate) fn duplicate_project(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.settle(cx);
        self.finish_first(PendingAction::Duplicate, window, cx);
    }

    pub(crate) fn open_duplicate(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let (mut deck, folder) = (self.deck.clone(), self.save.undo_dir().ok());
        self.busy = true;
        self.say("Duplicating…");
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let app: &gpui::AsyncApp = cx;
            let name = app.update(|cx| welcome::free_copy_name(&deck.name, cx));
            let result = cx
                .background_spawn(async move {
                    links::fetch_for_save(&mut deck, folder.as_deref());
                    autosave::copy_as_new(&deck, &name)
                })
                .await;
            this.update_in(cx, |s, window, cx| {
                s.busy = false;
                match result {
                    Ok(copy) => {
                        s.say("");
                        welcome::open(copy, cx);
                    }
                    Err(e) => s.say(format!("Couldn’t duplicate. {e:#}")),
                }
                s.watch(window, cx);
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

    #[test]
    fn names_become_files_beside_the_project() {
        let file =
            |name: &str| renamed(Path::new("/a/Old.openscrl"), name).map_err(|e| e.to_string());
        assert_eq!(file(" New "), Ok("/a/New.openscrl".into()));
        assert_eq!(file("New.openscrl"), Ok("/a/New.openscrl".into()));
        assert_eq!(file("Miami 1/2"), Ok("/a/Miami 1:2.openscrl".into()));
        assert_eq!(
            file("../up"),
            Err("A name can’t start with a period.".into())
        );
        assert_eq!(file(" "), Err("A project needs a name.".into()));
    }
}
