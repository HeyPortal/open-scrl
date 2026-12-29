//! Saving, closing and quitting, in windows that draw nowhere and with a clock the tests move.
use crate::{
    Studio, autosave, open_editor, save,
    scene::{Deck, Format, uid},
    welcome::{self, Choice, Choices},
};
use gpui::{TestAppContext, WindowHandle};
use serde_json::{Value, json};
use std::{
    fs,
    path::{Path, PathBuf},
    time::Duration,
};

struct Folder(PathBuf);
impl Drop for Folder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
impl Folder {
    fn new(cx: &mut TestAppContext) -> Self {
        let dir = std::env::temp_dir().join(format!("scrl-windows-{}", uid()));
        fs::create_dir_all(&dir).unwrap();
        let dir = dir.canonicalize().unwrap();
        autosave::TEST_ROOT.set(Some(dir.join("Autosave")));
        let (tx, rx) = async_channel::unbounded();
        cx.update(|cx| {
            cx.set_global(Choices(tx));
            welcome::listen(rx, cx);
        });
        Self(dir)
    }
    /// A saved project with one rectangle.
    fn project(&self, name: &str) -> PathBuf {
        let path = self.0.join(format!("{name}.openscrl"));
        save::save_copy(&Deck::new(), &path).unwrap();
        path
    }
    fn unsaved(&self) -> Vec<PathBuf> {
        let folders = fs::read_dir(self.0.join("Autosave"));
        { folders.into_iter().flatten().flatten() }
            .map(|e| e.path())
            .collect()
    }
}

type Editor = WindowHandle<Studio>;

fn open(path: &Path, cx: &mut TestAppContext) -> Editor {
    cx.update(|cx| welcome::open(path.into(), cx));
    cx.run_until_parked();
    cx.update(|cx| welcome::showing(path, cx)).unwrap()
}
fn blank(cx: &mut TestAppContext) -> Editor {
    cx.update(|cx| open_editor(Some(Deck::new()), cx, |_, _, _| {}));
    cx.run_until_parked();
    *cx.update(|cx| welcome::editors(cx)).last().unwrap()
}
fn send(editor: Editor, command: Value, cx: &mut TestAppContext) {
    editor
        .update(cx, |s, window, cx| s.command(&command, window, cx))
        .unwrap();
    cx.run_until_parked();
}
fn add_shape(editor: Editor, cx: &mut TestAppContext) {
    send(editor, json!({"command": "addShape", "value": "rect"}), cx);
}
fn pass(seconds: f32, cx: &mut TestAppContext) {
    cx.executor()
        .advance_clock(Duration::from_secs_f32(seconds));
    cx.run_until_parked();
}
/// How many layers the project has on disk.
fn layers(project: &Path) -> usize {
    let text = fs::read(project.join("project.json")).unwrap();
    let doc: Value = serde_json::from_slice(&text).unwrap();
    doc["layers"].as_object().unwrap().len()
}
fn state(editor: Editor, cx: &mut TestAppContext) -> (bool, String) {
    editor
        .read_with(cx, |s, _| (s.is_edited(), s.message.clone()))
        .unwrap()
}
fn is_open(editor: Editor, cx: &mut TestAppContext) -> bool {
    cx.update(|cx| welcome::editors(cx)).contains(&editor)
}

#[gpui::test]
fn a_saved_project_keeps_up_with_edits_and_undo(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    pass(60., cx);
    let untouched = fs::read(path.join("project.json")).unwrap();
    add_shape(editor, cx);
    pass(1., cx);
    assert_eq!(fs::read(path.join("project.json")).unwrap(), untouched);
    assert!(state(editor, cx).0);
    pass(1.5, cx);
    assert_eq!(layers(&path), 1);
    assert_eq!(state(editor, cx), (false, String::new()));

    send(editor, json!({"command": "undo"}), cx);
    assert!(state(editor, cx).0);
    pass(3., cx);
    assert_eq!((layers(&path), state(editor, cx).0), (0, false));
    send(editor, json!({"command": "redo"}), cx);
    pass(3., cx);
    assert_eq!(layers(&path), 1);
    // Nothing more is written while nothing changes.
    let written = fs::read(path.join("project.json")).unwrap();
    pass(120., cx);
    assert_eq!(fs::read(path.join("project.json")).unwrap(), written);
}

#[gpui::test]
fn text_is_kept_while_it_is_typed(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    let words = json!({"command": "addText", "values": {"text": "One"}});
    send(editor, words, cx);
    let id = editor
        .read_with(cx, |s, _| s.selected.clone().unwrap())
        .unwrap();
    pass(3., cx);
    let text = || {
        let doc = fs::read(path.join("project.json")).unwrap();
        let doc: Value = serde_json::from_slice(&doc).unwrap();
        doc["layers"][&id]["text"].as_str().unwrap().to_owned()
    };
    send(editor, json!({"command": "editText"}), cx);
    let before = text();
    cx.simulate_input(editor.into(), "Hello there");
    pass(3., cx);
    assert!(text().contains("Hello there"), "{}", text());
    assert!(state(editor, cx).0, "it isn't an undo step yet");
    // Taking it back while typing goes back on disk too.
    // The first letter replaced the text, and the rest is undone a word at a time.
    for _ in 0..3 {
        send(editor, json!({"command": "undo"}), cx);
    }
    pass(6., cx);
    let typing = editor.read_with(cx, |s, _| s.typing.is_some()).unwrap();
    assert_eq!((typing, text()), (true, before.clone()));
    editor
        .update(cx, |s, _, cx| {
            s.stop_typing();
            cx.notify();
        })
        .unwrap();
    pass(6., cx);
    let now = editor
        .read_with(cx, |s, _| {
            let layer = s.deck.layers.iter().find(|l| l.id == id).unwrap();
            layer.data["text"].as_str().unwrap().to_owned()
        })
        .unwrap();
    assert_eq!(text(), now);
    assert_eq!(now, before);
    assert!(!state(editor, cx).0);
}

#[gpui::test]
fn closing_a_saved_project_writes_it_without_asking(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    add_shape(editor, cx);
    send(editor, json!({"command": "close"}), cx);
    assert!(!cx.has_pending_prompt());
    assert!(!is_open(editor, cx));
    assert_eq!(layers(&path), 1);
}

#[gpui::test]
fn a_project_changed_by_something_else_is_left_alone(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    let json = path.join("project.json");
    let theirs = fs::read_to_string(&json).unwrap() + "\n";
    fs::write(&json, &theirs).unwrap();
    add_shape(editor, cx);
    pass(3., cx);
    let (edited, message) = state(editor, cx);
    assert!(edited && message.contains("changed on disk"), "{message}");
    // It says so once, not after every edit.
    send(editor, json!({"command": "dismiss"}), cx);
    add_shape(editor, cx);
    pass(3., cx);
    assert_eq!(state(editor, cx), (true, String::new()));
    assert_eq!(fs::read_to_string(&json).unwrap(), theirs);
    // Closing asks, and leaves the window open unless the user lets the changes go.
    send(editor, json!({"command": "close"}), cx);
    assert!(cx.pending_prompt().unwrap().1.contains("changed on disk"));
    cx.simulate_prompt_answer("Cancel");
    cx.run_until_parked();
    assert!(is_open(editor, cx));
    send(editor, json!({"command": "close"}), cx);
    cx.simulate_prompt_answer("Don’t Save");
    cx.run_until_parked();
    assert!(!is_open(editor, cx));
    assert_eq!(fs::read_to_string(&json).unwrap(), theirs);
}

#[gpui::test]
fn a_new_project_is_kept_until_it_is_saved_or_let_go(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let editor = blank(cx);
    pass(60., cx);
    assert!(folder.unsaved().is_empty(), "nothing to keep");
    add_shape(editor, cx);
    pass(3., cx);
    let kept = folder.unsaved()[0].join("Untitled.openscrl");
    assert_eq!(layers(&kept), 1);
    assert_eq!(state(editor, cx), (true, String::new()));
    // It goes on in the same place.
    add_shape(editor, cx);
    pass(3., cx);
    assert_eq!((layers(&kept), folder.unsaved().len()), (2, 1));

    // The save panel, and then ordinary saving.
    send(editor, json!({"command": "save"}), cx);
    let path = folder.0.join("Mine.openscrl");
    let chosen = path.clone();
    cx.simulate_new_path_selection(move |_| Some(chosen));
    cx.run_until_parked();
    assert_eq!((layers(&path), state(editor, cx).0), (2, false));
    send(editor, json!({"command": "undo"}), cx);
    pass(3., cx);
    assert_eq!((layers(&path), state(editor, cx).0), (1, false));
    assert!(autosave::recoverable().is_empty());
    send(editor, json!({"command": "close"}), cx);
    assert!(!is_open(editor, cx));
    assert_eq!(folder.unsaved(), Vec::<PathBuf>::new());

    let editor = blank(cx);
    add_shape(editor, cx);
    pass(3., cx);
    send(editor, json!({"command": "close"}), cx);
    assert!(cx.has_pending_prompt() && is_open(editor, cx));
    cx.simulate_prompt_answer("Don’t Save");
    cx.run_until_parked();
    assert!(!is_open(editor, cx));
    assert_eq!(folder.unsaved(), Vec::<PathBuf>::new());
}

#[gpui::test]
fn a_new_project_comes_back_after_a_crash(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    // What a crash leaves: a folder nothing holds.
    let left = folder.0.join("Autosave/one");
    fs::create_dir_all(&left).unwrap();
    let mut deck = Deck::new();
    deck.slides.truncate(2);
    save::save_copy(&deck, &left.join("Untitled.openscrl")).unwrap();

    assert_eq!(cx.update(autosave::recover), 1);
    cx.run_until_parked();
    let editor = cx.update(|cx| welcome::editors(cx))[0];
    let slides = editor.read_with(cx, |s, _| s.deck.slides.len()).unwrap();
    assert_eq!((slides, state(editor, cx).0), (2, true));
    assert!(autosave::recoverable().is_empty(), "it's open now");
    // It's saved in place while it has nowhere else, and saving still asks where.
    add_shape(editor, cx);
    pass(3., cx);
    assert_eq!(layers(&left.join("Untitled.openscrl")), 1);
    send(editor, json!({"command": "save"}), cx);
    assert!(cx.did_prompt_for_new_path());
    let path = folder.0.join("Back.openscrl");
    let chosen = path.clone();
    cx.simulate_new_path_selection(move |_| Some(chosen));
    cx.run_until_parked();
    assert_eq!((layers(&path), state(editor, cx).0), (1, false));
}

#[gpui::test]
fn projects_open_side_by_side_and_only_once(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let (a, b) = (folder.project("A"), folder.project("B"));
    let (first, second) = (open(&a, cx), open(&b, cx));
    assert_ne!(first, second);
    assert_eq!(open(&a, cx), first);
    assert_eq!(cx.update(|cx| welcome::editors(cx)).len(), 2);
    add_shape(second, cx);
    pass(3., cx);
    assert_eq!((layers(&a), layers(&b)), (0, 1));
    // A project can't be saved over one that's open.
    let third = blank(cx);
    add_shape(third, cx);
    send(third, json!({"command": "save"}), cx);
    cx.simulate_new_path_selection(move |_| Some(a));
    cx.run_until_parked();
    let (edited, message) = state(third, cx);
    assert!(edited && message.contains("another window"), "{message}");
}

#[gpui::test]
fn quitting_saves_every_window_and_asks_about_new_projects(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let (saved, new, other) = (open(&path, cx), blank(cx), blank(cx));
    for editor in [saved, new, other] {
        add_shape(editor, cx);
    }
    pass(3., cx);
    add_shape(saved, cx);
    cx.update(save::quit);
    cx.run_until_parked();
    assert_eq!(layers(&path), 2);
    // Letting one go and then cancelling keeps both.
    cx.simulate_prompt_answer("Don’t Save");
    cx.run_until_parked();
    cx.simulate_prompt_answer("Cancel");
    cx.run_until_parked();
    assert_eq!((save::QUIT.get(), folder.unsaved().len()), (false, 2));
    send(new, json!({"command": "close"}), cx);
    assert!(cx.has_pending_prompt(), "it's asked about again");
    cx.simulate_prompt_answer("Cancel");
    cx.run_until_parked();

    cx.update(save::quit);
    cx.run_until_parked();
    for _ in 0..2 {
        assert!(!save::QUIT.get());
        cx.simulate_prompt_answer("Don’t Save");
        cx.run_until_parked();
    }
    assert!(save::QUIT.get());
    assert!(folder.unsaved().is_empty(), "there's nothing to recover");
}

#[gpui::test]
fn edits_made_while_another_window_asks_are_not_lost(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let (saved, first, second) = (open(&path, cx), blank(cx), blank(cx));
    for editor in [saved, first, second] {
        add_shape(editor, cx);
    }
    cx.update(save::quit);
    cx.run_until_parked();
    assert_eq!(layers(&path), 1);
    add_shape(saved, cx);
    cx.simulate_prompt_answer("Don’t Save");
    cx.run_until_parked();
    // The first was let go, and then changed.
    add_shape(first, cx);
    cx.simulate_prompt_answer("Don’t Save");
    cx.run_until_parked();
    assert_eq!(layers(&path), 2);
    assert!(cx.has_pending_prompt() && !save::QUIT.get());
    cx.simulate_prompt_answer("Don’t Save");
    cx.run_until_parked();
    assert!(save::QUIT.get());
}

#[gpui::test]
fn nothing_is_written_while_the_user_is_asked(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let editor = blank(cx);
    add_shape(editor, cx);
    send(editor, json!({"command": "close"}), cx);
    pass(10., cx);
    assert!(folder.unsaved().is_empty());
    // Asking again brings up the same question.
    send(editor, json!({"command": "close"}), cx);
    cx.simulate_prompt_answer("Save");
    cx.run_until_parked();
    let path = folder.0.join("Mine.openscrl");
    let chosen = path.clone();
    cx.simulate_new_path_selection(move |_| Some(chosen));
    cx.run_until_parked();
    assert!(!is_open(editor, cx));
    assert_eq!(layers(&path), 1);
}

#[gpui::test]
fn only_one_save_runs_at_a_time(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    add_shape(editor, cx);
    pass(1.5, cx);
    editor
        .update(cx, |s, window, cx| {
            // The timer goes off while this one is being written.
            s.write(true, None, window, cx);
            assert_eq!(s.write_if_due(window, cx), None);
            assert!(s.save.auto.writing);
            // Quitting isn't forgotten when the user also saves, and neither starts another write.
            s.finish_first(save::PendingAction::Quit, window, cx);
            s.save(window, cx);
            let next = &s.save.auto.next;
            assert!(matches!(next, Some(save::PendingAction::Quit)), "{next:?}");
        })
        .unwrap();
    cx.run_until_parked();
    assert!(save::QUIT.get());
    assert_eq!(
        (layers(&path), state(editor, cx)),
        (1, (false, String::new()))
    );
}

#[gpui::test]
fn closing_waits_for_an_import(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    editor
        .update(cx, |s, window, cx| {
            s.busy = true;
            assert!(!s.request_close(window, cx));
        })
        .unwrap();
    cx.run_until_parked();
    assert!(is_open(editor, cx));
    editor
        .update(cx, |s, _, cx| {
            s.busy = false;
            cx.notify();
        })
        .unwrap();
    cx.run_until_parked();
    assert!(!is_open(editor, cx));
}

#[gpui::test]
fn a_project_renamed_while_it_is_open_is_followed(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let old = folder.0.join("Old.openscrl");
    let photo = folder.0.join("photo.png");
    image::RgbaImage::new(8, 8).save(&photo).unwrap();
    let (_, media) = crate::drop::probe_media_files(vec![photo.clone()]);
    let mut deck = Deck::new();
    let id = media[0].id.clone();
    deck.media = media.into();
    crate::edit::place_media(&mut deck, 0, None, &id).unwrap();
    save::save_copy(&deck, &old).unwrap();
    fs::remove_file(photo).unwrap();

    let editor = open(&old, cx);
    send(editor, json!({"command": "selectAll"}), cx);
    send(editor, json!({"command": "delete"}), cx);
    pass(3., cx);
    assert_eq!(layers(&old), 0);
    // Renamed with an edit that isn't written yet, and undone from a step that knew the old name.
    add_shape(editor, cx);
    let new = folder.0.join("New.openscrl");
    fs::rename(&old, &new).unwrap();
    pass(3., cx);
    assert_eq!((layers(&new), old.exists()), (1, false));
    assert_eq!(state(editor, cx), (false, String::new()));
    for _ in 0..2 {
        send(editor, json!({"command": "undo"}), cx);
    }
    pass(3., cx);
    let layer = editor
        .read_with(cx, |s, _| {
            (s.deck.name.clone(), s.deck.layers[0].path.clone())
        })
        .unwrap();
    assert_eq!(layer.0, "New");
    assert!(layer.1.is_file(), "{}", layer.1.display());
    assert_eq!(layers(&new), 1);

    // Its next place is a folder that's renamed later, and it isn't opened twice.
    let inside = folder.0.join("inside");
    fs::create_dir(&inside).unwrap();
    fs::rename(&new, inside.join("New.openscrl")).unwrap();
    fs::rename(&inside, folder.0.join("other")).unwrap();
    let new = folder.0.join("other/New.openscrl");
    assert!(open(&new, cx) == editor);
    let count = cx.update(|cx| welcome::editors(cx)).len();
    assert_eq!(count, 1);

    // A copy can be saved right after it moved.
    let last = folder.0.join("Last.openscrl");
    fs::rename(&new, &last).unwrap();
    send(editor, json!({"command": "saveCopy"}), cx);
    let copy = folder.0.join("Copy.openscrl");
    let chosen = copy.clone();
    cx.simulate_new_path_selection(move |_| Some(chosen));
    cx.run_until_parked();
    assert_eq!((layers(&copy), layers(&last)), (1, 1));
}

#[gpui::test]
fn a_deleted_project_is_written_again_once_it_is_back(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    let bytes = fs::read(path.join("project.json")).unwrap();
    fs::remove_dir_all(&path).unwrap();
    add_shape(editor, cx);
    pass(3., cx);
    let (edited, message) = state(editor, cx);
    assert!(edited && message.contains("deleted"), "{message}");
    fs::create_dir(&path).unwrap();
    fs::write(path.join("project.json"), bytes).unwrap();
    editor.update(cx, |_, _, cx| cx.notify()).unwrap();
    pass(1., cx);
    editor.update(cx, |_, _, cx| cx.notify()).unwrap();
    pass(3., cx);
    assert_eq!((layers(&path), state(editor, cx).0), (1, false));
}

#[gpui::test]
fn a_project_is_renamed_and_moved_while_it_is_open(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let other = folder.project("B");
    let editor = open(&path, cx);
    add_shape(editor, cx);
    // The edit isn't written yet, and goes along.
    send(
        editor,
        json!({"command": "renameProject", "value": "Trip"}),
        cx,
    );
    let trip = folder.0.join("Trip.openscrl");
    assert_eq!((path.exists(), trip.exists()), (false, true));
    assert_eq!(state(editor, cx).1, "Renamed to Trip");
    pass(3., cx);
    assert_eq!((layers(&trip), state(editor, cx).0), (1, false));

    // Another project keeps its name.
    send(
        editor,
        json!({"command": "renameProject", "value": "B"}),
        cx,
    );
    let (_, message) = state(editor, cx);
    assert!(
        message.contains("already something called “B”"),
        "{message}"
    );
    assert_eq!((layers(&trip), layers(&other)), (1, 0));

    let inside = folder.0.join("inside");
    fs::create_dir(&inside).unwrap();
    send(
        editor,
        json!({"command": "moveProject", "path": inside}),
        cx,
    );
    assert_eq!(state(editor, cx).1, "Moved to inside");
    let moved = inside.join("Trip.openscrl");
    add_shape(editor, cx);
    pass(3., cx);
    assert_eq!((layers(&moved), trip.exists()), (2, false));
    assert_eq!(state(editor, cx), (false, "Moved to inside".into()));
    // It's still the project this window has.
    assert!(open(&moved, cx) == editor);
}

#[gpui::test]
fn a_duplicate_is_a_new_project_until_it_is_saved(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let path = folder.project("A");
    let editor = open(&path, cx);
    add_shape(editor, cx);
    send(editor, json!({"command": "duplicateProject"}), cx);
    send(editor, json!({"command": "duplicateProject"}), cx);
    let copies = cx.update(|cx| welcome::editors(cx)).split_off(1);
    let name = |copy: &Editor, cx: &mut TestAppContext| {
        copy.read_with(cx, |s, _| {
            (s.deck.name.clone(), s.is_edited(), s.has_home())
        })
        .unwrap()
    };
    assert_eq!(name(&copies[0], cx), ("A copy".into(), true, false));
    assert_eq!(name(&copies[1], cx), ("A copy 2".into(), true, false));
    add_shape(copies[0], cx);
    pass(3., cx);
    // The original only got its own edit.
    assert_eq!((layers(&path), folder.unsaved().len()), (1, 2));
    // Saving the copy asks where, which leaves nothing to recover.
    send(copies[0], json!({"command": "renameProject"}), cx);
    let saved = folder.0.join("Mine.openscrl");
    let chosen = saved.clone();
    cx.simulate_new_path_selection(move |_| Some(chosen));
    cx.run_until_parked();
    assert_eq!(
        (layers(&saved), name(&copies[0], cx)),
        (2, ("Mine".into(), false, true))
    );
}

#[gpui::test]
fn a_new_project_can_take_the_place_of_another(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    let (old, busy) = (folder.project("A"), folder.project("B"));
    let other = open(&busy, cx);
    let editor = blank(cx);
    add_shape(editor, cx);
    let save_at = |path: &Path, cx: &mut TestAppContext| {
        send(editor, json!({"command": "save"}), cx);
        let chosen = path.to_path_buf();
        cx.simulate_new_path_selection(move |_| Some(chosen));
        cx.run_until_parked();
        state(editor, cx).1
    };
    let message = save_at(&busy, cx);
    assert!(message.contains("open in another window"), "{message}");
    assert_eq!(layers(&busy), 0);
    assert!(is_open(other, cx));
    assert_eq!(save_at(&old, cx), "Saved A");
    assert_eq!((layers(&old), state(editor, cx).0), (1, false));
}

#[gpui::test]
fn opened_photos_wait_in_the_library(cx: &mut TestAppContext) {
    let folder = Folder::new(cx);
    // The last one is a panorama.
    let photos: Vec<PathBuf> = { [(8, 8), (8, 10), (80, 10)].iter().enumerate() }
        .map(|(n, &(w, h))| {
            let path = folder.0.join(format!("{n}.png"));
            image::RgbaImage::new(w, h).save(&path).unwrap();
            path
        })
        .collect();
    let format = Format {
        name: "IG Portrait".into(),
        w: 1080,
        h: 1350,
    };
    cx.update(|cx| {
        let choices = &cx.global::<Choices>().0;
        choices.try_send(Choice::New(format, photos)).unwrap();
    });
    cx.run_until_parked();
    let editor = cx.update(|cx| welcome::editors(cx))[0];
    let counts = editor
        .read_with(cx, |s, _| {
            (s.deck.media.len(), s.deck.slides.len(), s.deck.layers.len())
        })
        .unwrap();
    assert_eq!(counts, (3, 1, 0));
    assert_eq!(state(editor, cx).1, "Added 3 items to Media");
}
