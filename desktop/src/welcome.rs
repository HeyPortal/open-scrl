//! Starting and opening projects when no editor is open: the welcome window, Finder and the Dock.
use crate::{
    Studio, open_editor,
    save::PendingAction,
    scene::{Deck, Format},
};
use gpui::{App, WindowHandle};
use std::path::PathBuf;

pub enum Choice {
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    /// A blank project, or a carousel made from these files.
    New(Format, Vec<PathBuf>),
    Open(PathBuf),
}

fn editor(cx: &App) -> Option<WindowHandle<Studio>> {
    cx.windows()
        .into_iter()
        .find_map(|w| w.downcast::<Studio>())
}

/// Takes choices from `rx` for as long as the app runs.
pub fn listen(rx: async_channel::Receiver<Choice>, cx: &mut App) {
    cx.spawn(async move |cx| {
        while let Ok(choice) = rx.recv().await {
            let path = match choice {
                Choice::New(format, files) => {
                    cx.update(|cx| start(Start::New(format, files), cx));
                    continue;
                }
                Choice::Open(path) => path,
            };
            if cx.update(|cx| editor(cx).is_some()) {
                cx.update(|cx| start(Start::Path(path), cx));
                continue;
            }
            let deck = cx
                .background_executor()
                .spawn(async move { Deck::open(&path) })
                .await;
            cx.update(|cx| match deck {
                Ok(deck) => start(Start::Deck(Box::new(deck)), cx),
                Err(e) => {
                    show(cx);
                    native::fail(&format!("{e:#}"));
                }
            });
        }
    })
    .detach();
}

enum Start {
    New(Format, Vec<PathBuf>),
    Path(PathBuf),
    Deck(Box<Deck>),
}

/// Opens an editor, or uses the one there is once its changes are saved.
fn start(what: Start, cx: &mut App) {
    native::close();
    let Some(editor) = editor(cx) else {
        let (deck, files) = match what {
            Start::New(format, files) => (Deck::blank(format), files),
            Start::Deck(deck) => (*deck, vec![]),
            Start::Path(_) => return,
        };
        return open_editor(Some(deck), cx, |s, window, cx| {
            s.import_as_slides(files, window, cx);
        });
    };
    editor
        .update(cx, |s, window, cx| {
            window.activate_window();
            match what {
                Start::New(format, files) => {
                    s.confirm_unsaved(PendingAction::New(format, files), window, cx);
                }
                Start::Path(path) if s.deck.project == path.canonicalize().ok() => {}
                Start::Path(path) => s.request_open_path(path, window, cx),
                Start::Deck(deck) => {
                    if let Some(path) = deck.project {
                        s.request_open_path(path, window, cx);
                    }
                }
            }
        })
        .ok();
}

/// Shows the welcome window. Other platforms have none, so they start a blank project.
pub fn show(cx: &mut App) {
    if cfg!(target_os = "macos") {
        native::show();
    } else if editor(cx).is_none() {
        open_editor(Some(Deck::new()), cx, |_, _, _| {});
    }
}

pub use native::{browse, close, connect, recent, settings, shortcuts, start_with, system};

#[cfg(target_os = "macos")]
mod native {
    use super::{Choice, Format};
    use serde_json::Value;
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
        fn studio_start_with(files: *const c_char, callback: extern "C" fn(*const c_char));
        fn studio_settings();
        fn studio_shortcuts();
        fn studio_system(what: *const c_char);
    }
    thread_local! {
        static CHOICES: RefCell<Option<async_channel::Sender<Choice>>> = const { RefCell::new(None) };
    }
    extern "C" fn receive(message: *const c_char) {
        // SAFETY: Swift passes a null-terminated string that lives for this call.
        let text = unsafe { CStr::from_ptr(message) }.to_bytes();
        let Ok(c) = serde_json::from_slice::<Value>(text) else {
            return;
        };
        let size = |key: &str| c[key].as_f64().unwrap_or_default() as u32;
        let choice = match (c["command"].as_str(), c["path"].as_str()) {
            (Some("open"), Some(path)) => Choice::Open(path.into()),
            (Some("new"), _) => {
                let files = c["files"].as_array().into_iter().flatten();
                Choice::New(
                    Format {
                        name: c["name"].as_str().unwrap_or_default().into(),
                        w: size("width"),
                        h: size("height"),
                    },
                    files.filter_map(Value::as_str).map(Into::into).collect(),
                )
            }
            _ => return,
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
    pub fn start_with(_: &[std::path::PathBuf]) {}
    pub fn settings() {}
    pub fn shortcuts() {}
    pub fn system(_: &str) {}
    pub fn fail(message: &str) {
        eprintln!("{message}");
    }
    pub fn recent(_: &std::path::Path) {}
}
