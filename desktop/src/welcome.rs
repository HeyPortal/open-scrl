//! Starting and opening projects when no editor is open: the welcome window, Finder and the Dock.
use crate::{
    Studio, open_editor,
    scene::{Deck, Format},
};
use gpui::{App, Global, WindowHandle};
use std::path::{Path, PathBuf};

pub enum Choice {
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    /// A blank project, with these files in its library.
    New(Format, Vec<PathBuf>),
    Open(PathBuf),
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    Quit,
}

#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn parse_choice(text: &[u8]) -> Option<Choice> {
    let c = serde_json::from_slice::<serde_json::Value>(text).ok()?;
    let size = |key: &str| c[key].as_f64().unwrap_or_default() as u32;
    if c["kind"].as_str() == Some("quit") || c["command"].as_str() == Some("quit") {
        return Some(Choice::Quit);
    }
    match (c["command"].as_str(), c["path"].as_str()) {
        (Some("open"), Some(path)) => Some(Choice::Open(path.into())),
        (Some("new"), _) => {
            let files = c["files"].as_array().into_iter().flatten();
            Some(Choice::New(
                Format {
                    name: c["name"].as_str().unwrap_or_default().into(),
                    w: size("width"),
                    h: size("height"),
                },
                files
                    .filter_map(serde_json::Value::as_str)
                    .map(Into::into)
                    .collect(),
            ))
        }
        _ => None,
    }
}

/// Takes choices made anywhere in the app.
pub struct Choices(pub async_channel::Sender<Choice>);
impl Global for Choices {}

/// Every open project's window, oldest first.
pub fn editors(cx: &App) -> Vec<WindowHandle<Studio>> {
    let mut all: Vec<_> = { cx.windows().into_iter() }
        .filter_map(|w| w.downcast::<Studio>())
        .collect();
    all.sort_by_key(|w| w.window_id());
    all
}

/// The window a project is open in. Not for use while a window is being updated, because it reads
/// them all.
pub fn showing(project: &Path, cx: &App) -> Option<WindowHandle<Studio>> {
    let project = project.canonicalize().ok()?;
    editors(cx).into_iter().find(|w| {
        let open = w.read_with(cx, |s, _| s.deck.project.as_ref() == Some(&project));
        open.unwrap_or(false)
    })
}

/// Opens a project in a window of its own, or brings up the one it has.
pub fn open(project: PathBuf, cx: &App) {
    if let Some(choices) = cx.try_global::<Choices>() {
        choices.0.try_send(Choice::Open(project)).ok();
    }
}

/// Takes choices from `rx` for as long as the app runs.
pub fn listen(rx: async_channel::Receiver<Choice>, cx: &mut App) {
    cx.spawn(async move |cx| {
        while let Ok(choice) = rx.recv().await {
            let path = match choice {
                Choice::New(format, files) => {
                    cx.update(|cx| start(Deck::blank(format), files, cx));
                    continue;
                }
                Choice::Open(path) => path,
                Choice::Quit => {
                    cx.update(crate::save::quit);
                    continue;
                }
            };
            let shown = cx.update(|cx| {
                // It may have been open under another name.
                for editor in editors(cx) {
                    editor.update(cx, |s, _, cx| s.follow_project(cx)).ok();
                }
                let window = showing(&path, cx)?;
                native::close();
                window
                    .update(cx, |_, window, _| window.activate_window())
                    .ok()
            });
            if shown.is_some() {
                continue;
            }
            let deck = cx
                .background_executor()
                .spawn(async move { Deck::open(&path) })
                .await;
            cx.update(|cx| match deck {
                Ok(deck) => start(deck, vec![], cx),
                Err(e) => {
                    if editors(cx).is_empty() {
                        show(cx);
                    }
                    native::fail(&format!("{e:#}"));
                }
            });
        }
    })
    .detach();
}

/// Opens an editor for a project, and adds `files` to its library.
fn start(mut deck: Deck, files: Vec<PathBuf>, cx: &mut App) {
    native::close();
    if deck.project.is_none() {
        let names: Vec<_> = { editors(cx).into_iter() }
            .filter_map(|w| w.read_with(cx, |s, _| s.deck.name.clone()).ok())
            .collect();
        deck.name = free_name(&deck.name, &names);
    }
    open_editor(Some(deck), cx, |s, window, cx| {
        s.import_library_only(files, window, cx);
    });
}

/// What to call a copy of a project. Finder names copies like this too. Reads every window, as
/// `showing` does.
pub fn free_copy_name(name: &str, cx: &App) -> String {
    let names: Vec<_> = { editors(cx).into_iter() }
        .filter_map(|w| w.read_with(cx, |s, _| s.deck.name.clone()).ok())
        .collect();
    free_name(&format!("{name} copy"), &names)
}

/// `name`, with a number if there's already a project called that.
fn free_name(name: &str, taken: &[String]) -> String {
    { std::iter::once(name.to_owned()).chain((2..).map(|n| format!("{name} {n}"))) }
        .find(|name| !taken.contains(name))
        .unwrap_or_default()
}

/// Asks for projects to open.
pub fn browse(cx: &mut App) {
    if cfg!(target_os = "macos") {
        return native::browse();
    }
    let paths = cx.prompt_for_paths(gpui::PathPromptOptions {
        files: false,
        directories: true,
        multiple: true,
        prompt: Some("Open".into()),
    });
    cx.spawn(async move |cx| {
        if let Ok(Ok(Some(paths))) = paths.await {
            cx.update(|cx| paths.into_iter().for_each(|path| open(path, cx)));
        }
    })
    .detach();
}

/// Shows the welcome window. Other platforms have none, so they start a blank project.
pub fn show(cx: &mut App) {
    if cfg!(target_os = "macos") {
        native::show();
    } else if editors(cx).is_empty() {
        open_editor(Some(Deck::new()), cx, |_, _, _| {});
    }
}

pub use native::{
    close, connect, quit_cancelled, recent, recent_menu, settings, shortcuts, start_updater,
    start_with, system,
};

#[cfg(target_os = "macos")]
mod native {
    use super::{Choice, parse_choice};
    use std::{
        cell::RefCell,
        ffi::{CStr, CString, c_char},
        os::unix::ffi::OsStrExt,
        path::{Path, PathBuf},
    };

    unsafe extern "C" {
        fn studio_welcome(callback: extern "C" fn(*const c_char));
        fn studio_welcome_close();
        fn studio_welcome_browse(callback: extern "C" fn(*const c_char));
        fn studio_welcome_error(message: *const c_char);
        fn studio_recent(path: *const c_char);
        fn studio_recent_menu(callback: extern "C" fn(*const c_char));
        fn studio_start_with(files: *const c_char, callback: extern "C" fn(*const c_char));
        fn studio_settings();
        fn studio_shortcuts();
        fn studio_system(what: *const c_char);
        fn studio_start_updater();
        fn studio_quit_cancelled();
    }
    thread_local! {
        static CHOICES: RefCell<Option<async_channel::Sender<Choice>>> = const { RefCell::new(None) };
    }
    extern "C" fn receive(message: *const c_char) {
        // SAFETY: Swift passes a null-terminated string that lives for this call.
        let text = unsafe { CStr::from_ptr(message) }.to_bytes();
        let Some(choice) = parse_choice(text) else {
            return;
        };
        CHOICES.with_borrow(|tx| tx.as_ref().map(|tx| tx.try_send(choice)));
    }

    /// Sends what the user picks in the native windows to `tx`.
    pub fn connect(tx: async_channel::Sender<Choice>) {
        CHOICES.set(Some(tx));
    }
    // SAFETY for all of these: called on the main thread, and Swift copies strings before returning.
    pub fn show() {
        unsafe { studio_welcome(receive) }
    }
    pub fn close() {
        unsafe { studio_welcome_close() }
    }
    pub fn browse() {
        unsafe { studio_welcome_browse(receive) }
    }
    pub fn recent_menu() {
        unsafe { studio_recent_menu(receive) }
    }
    /// Chooses a new project in the format from Settings, made from the photos and videos in `files`.
    pub fn start_with(files: &[PathBuf]) {
        if let Ok(files) = CString::new(serde_json::json!(files).to_string()) {
            unsafe { studio_start_with(files.as_ptr(), receive) }
        }
    }
    pub fn settings() {
        unsafe { studio_settings() }
    }
    pub fn shortcuts() {
        unsafe { studio_shortcuts() }
    }
    pub fn system(what: &str) {
        if let Ok(what) = CString::new(what) {
            unsafe { studio_system(what.as_ptr()) }
        }
    }
    pub fn start_updater() {
        if cfg!(test) {
            return;
        }
        unsafe { studio_start_updater() }
    }
    pub fn quit_cancelled() {
        if cfg!(test) {
            return;
        }
        unsafe { studio_quit_cancelled() }
    }
    pub fn fail(message: &str) {
        if let Ok(message) = CString::new(message) {
            unsafe { studio_welcome_error(message.as_ptr()) }
        }
    }
    /// Remembers a project for the welcome window and the Dock menu.
    pub fn recent(path: &Path) {
        if cfg!(test) {
            return;
        }
        if let Ok(path) = CString::new(path.as_os_str().as_bytes()) {
            unsafe { studio_recent(path.as_ptr()) }
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod native {
    use super::Choice;
    pub fn connect(_: async_channel::Sender<Choice>) {}
    pub fn show() {}
    pub fn close() {}
    pub fn browse() {}
    pub fn recent_menu() {}
    pub fn start_with(_: &[std::path::PathBuf]) {}
    pub fn settings() {}
    pub fn shortcuts() {}
    pub fn system(_: &str) {}
    pub fn start_updater() {}
    pub fn quit_cancelled() {}
    pub fn fail(message: &str) {
        eprintln!("{message}");
    }
    pub fn recent(_: &std::path::Path) {}
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn new_projects_get_different_names() {
        let taken = ["Untitled".to_owned(), "Untitled 2".to_owned()];
        assert_eq!(free_name("Untitled", &[]), "Untitled");
        assert_eq!(free_name("Untitled", &taken), "Untitled 3");
    }

    #[test]
    fn parses_quit_and_project_choices() {
        assert!(matches!(parse_choice(br#"{"kind":"quit"}"#), Some(Choice::Quit)));
        assert!(matches!(parse_choice(br#"{"command":"quit"}"#), Some(Choice::Quit)));
        assert!(matches!(
            parse_choice(br#"{"command":"open","path":"/tmp/demo.openscrl"}"#),
            Some(Choice::Open(p)) if p == Path::new("/tmp/demo.openscrl")
        ));
        assert!(matches!(
            parse_choice(br#"{"command":"new","name":"IG Portrait","width":1080,"height":1350}"#),
            Some(Choice::New(f, files)) if f.name == "IG Portrait" && f.w == 1080 && f.h == 1350 && files.is_empty()
        ));
        assert!(parse_choice(br#"{"kind":"unknown"}"#).is_none());
    }
}
