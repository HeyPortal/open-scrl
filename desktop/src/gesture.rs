//! Scripted checks that drive the real window: hit testing, gestures, playback and snapshots.
use crate::{
    Deck, Studio, backend,
    scene::{Layer, Part},
};
use anyhow::{Context as _, Result, ensure};
use gpui::*;
use std::{
    path::PathBuf,
    time::{Duration, Instant},
};

#[derive(Clone)]
pub enum Script {
    /// Drags then resizes the layer in the middle of a slide, one event per displayed frame.
    Gesture(usize),
    /// Counts composites for five seconds with a slide's middle layer selected, so it plays.
    Playback(usize),
    /// Measures five seconds of nothing happening.
    Idle(usize),
    /// Types in a new text box on a slide.
    Type(usize),
    /// Goes through every slide, timing when each first shows and when it has all its detail.
    Load,
    /// Saves a picture of the window showing a slide, with its middle layer selected.
    Snapshot(
        usize,
        #[cfg_attr(not(target_os = "macos"), allow(dead_code))] PathBuf,
    ),
}
impl Script {
    pub fn parse(args: &mut Vec<PathBuf>) -> Result<Option<Self>> {
        let Some(name) = args.first().and_then(|a| a.to_str()).map(str::to_owned) else {
            return Ok(None);
        };
        if !name.starts_with("--") {
            return Ok(None);
        }
        if name == "--load" {
            args.remove(0);
            ensure!(args.len() == 1, "Use --load PROJECT");
            return Ok(Some(Self::Load));
        }
        let usage = "Use --gesture|--playback|--idle|--type SLIDE PROJECT or --snapshot SLIDE OUT.png PROJECT";
        let slide: usize = args
            .get(1)
            .and_then(|a| a.to_str()?.parse().ok())
            .filter(|n| *n > 0)
            .context(usage)?;
        let (script, used) = match name.as_str() {
            "--gesture" => (Self::Gesture(slide - 1), 2),
            "--playback" => (Self::Playback(slide - 1), 2),
            "--idle" => (Self::Idle(slide - 1), 2),
            "--type" => (Self::Type(slide - 1), 2),
            "--snapshot" => (
                Self::Snapshot(slide - 1, args.get(2).context(usage)?.clone()),
                3,
            ),
            _ => anyhow::bail!(usage),
        };
        args.drain(..used);
        ensure!(args.len() == 1, usage);
        Ok(Some(script))
    }
}

unsafe extern "C" {
    fn clock() -> std::ffi::c_ulong;
    #[cfg(target_os = "macos")]
    fn proc_pid_rusage(pid: i32, flavor: i32, usage: *mut u64) -> i32;
    #[cfg(target_os = "macos")]
    fn proc_pidinfo(pid: i32, flavor: i32, arg: u64, info: *mut u64, size: i32) -> i32;
}
/// Milliseconds since the system started this process, so loading the app itself counts too.
#[cfg(target_os = "macos")]
fn running() -> f64 {
    // proc_bsdinfo is 136 bytes and ends with the start time in seconds and microseconds.
    let mut info = [0u64; 17];
    // SAFETY: The buffer is exactly the size of the structure for this flavor.
    unsafe { proc_pidinfo(std::process::id() as i32, 3, 0, info.as_mut_ptr(), 136) };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    now.map_or(0., |t| t.as_secs_f64() * 1000.) - info[15] as f64 * 1000. - info[16] as f64 / 1000.
}
#[cfg(not(target_os = "macos"))]
fn running() -> f64 {
    f64::NAN
}
/// What this app has used across all threads: processor milliseconds, and on a Mac also millions
/// of instructions and millijoules. Time alone misleads, because efficiency cores take longer
/// to do the same work with less energy.
#[derive(Clone, Copy, Default)]
struct Usage([f64; 3]);
impl Usage {
    fn now() -> Self {
        // SAFETY: clock() has no preconditions. CLOCKS_PER_SEC is a million on macOS and Linux.
        let cpu = unsafe { clock() as f64 / 1000. };
        // rusage_info_v6 is a UUID and then counters, of which these are 29 and 40.
        #[cfg_attr(not(target_os = "macos"), allow(unused_mut))]
        let mut info = [0u64; 64];
        // SAFETY: The buffer is larger than the structure for this flavor.
        #[cfg(target_os = "macos")]
        unsafe {
            proc_pid_rusage(std::process::id() as i32, 6, info.as_mut_ptr());
        }
        Self([cpu, info[2 + 29] as f64 / 1e6, info[2 + 40] as f64 / 1e6])
    }
    /// The use since then for each of `count` events or seconds.
    fn per(self, count: f64) -> String {
        let now = Self::now();
        let [cpu, work, energy] = [0, 1, 2].map(|i| (now.0[i] - self.0[i]) / count);
        format!("CPU {cpu:.2} ms, {work:.2} M instructions, {energy:.3} mJ")
    }
}
fn percentile(times: &[f64], p: f64) -> f64 {
    let mut sorted = times.to_vec();
    sorted.sort_by(f64::total_cmp);
    sorted
        .get(((sorted.len().max(1) - 1) as f64 * p) as usize)
        .copied()
        .unwrap_or(f64::NAN)
}
fn summary(times: &[f64]) -> String {
    format!(
        "median {:.3} / p95 {:.3} ms",
        percentile(times, 0.5),
        percentile(times, 0.95)
    )
}

async fn settle(view: &Entity<Studio>, cx: &mut AsyncWindowContext) {
    let start = Instant::now();
    loop {
        cx.background_executor()
            .timer(Duration::from_millis(50))
            .await;
        let ready = view.read_with(cx, |s, _| !s.busy && s.frames.settled());
        if ready || start.elapsed() > Duration::from_secs(60) {
            return;
        }
    }
}

/// Quits without asking about the changes a script made, and without saving them.
fn finish(cx: &App) {
    crate::save::set_quit_allowed(true);
    cx.quit();
}

pub fn run(script: Script, view: Entity<Studio>, window: &Window, cx: &mut App) {
    let opened = Instant::now();
    window
        .spawn(cx, async move |cx| {
            if matches!(script, Script::Load) {
                load(&view, opened, cx).await;
                cx.update(|_, cx| finish(cx)).ok();
                return;
            }
            settle(&view, cx).await;
            println!(
                "First slide ready in {:.0} ms",
                opened.elapsed().as_secs_f64() * 1000.
            );
            let slide = match &script {
                Script::Gesture(i)
                | Script::Playback(i)
                | Script::Idle(i)
                | Script::Type(i)
                | Script::Snapshot(i, _) => *i,
                Script::Load => unreachable!(),
            };
            let draws = view.read_with(cx, |s, _| s.frames.draws);
            view.update(cx, |s, cx| {
                assert!(slide < s.deck.slides.len(), "That slide doesn't exist");
                s.frames.times = Some(vec![]);
                s.go(slide);
                s.fit();
                let picked = middle(s)
                    .or_else(|| {
                        matches!(script, Script::Playback(_)).then(|| {
                            s.deck
                                .on_slide_indices(slide)
                                .into_iter()
                                .find(|&idx| s.deck.layers[idx].kind == crate::scene::Kind::Video)
                        })?
                    })
                    .map(|i| s.deck.layers[i].id.clone());
                s.select_one(picked);
                s.dirty = true;
                cx.notify();
            });
            // Let panels, thumbnails and neighbors finish so they don't count.
            cx.background_executor().timer(Duration::from_secs(2)).await;
            settle(&view, cx).await;
            view.read_with(cx, |s, _| {
                assert!(
                    s.frames.draws > draws,
                    "GPUI isn't drawing: something covers the window"
                );
                assert!(!s.frames.error(), "{}", s.message);
            });
            match script {
                Script::Load => {}
                Script::Type(_) => {
                    type_text(&view, cx).await;
                    cx.update(|_, cx| finish(cx)).ok();
                }
                Script::Gesture(_) => {
                    let view = view.clone();
                    cx.update(|window, cx| begin(view, window, cx, false)).ok();
                }
                Script::Idle(_) => {
                    // The same wait as in the Mac app's benchmark.
                    cx.background_executor().timer(Duration::from_secs(1)).await;
                    let draws = view.read_with(cx, |s, _| s.frames.draws);
                    let (used, start) = (Usage::now(), Instant::now());
                    cx.background_executor().timer(Duration::from_secs(5)).await;
                    let used = used.per(start.elapsed().as_secs_f64());
                    let draws = view.read_with(cx, |s, _| s.frames.draws) - draws;
                    println!(
                        "Idle on slide {}: {draws} draws; per second {used}",
                        slide + 1
                    );
                    cx.update(|_, cx| finish(cx)).ok();
                }
                Script::Playback(_) => {
                    let (from, used, start) = view.update(cx, |s, _| {
                        s.frames.times = Some(vec![]);
                        (s.frames.shown, Usage::now(), Instant::now())
                    });
                    cx.background_executor().timer(Duration::from_secs(5)).await;
                    let shown = view.read_with(cx, |s, _| s.frames.shown) - from;
                    let seconds = start.elapsed().as_secs_f64();
                    view.read_with(cx, |s, _| {
                        assert!(
                            shown > 0,
                            "Nothing played: selected {:?}, moving {:?}, {:?}, message {:?}",
                            s.selected,
                            s.moving_slides(),
                            s.frames,
                            s.message
                        )
                    });
                    println!(
                        "Playback of slide {}: {:.2} frames/s; per frame {}",
                        slide + 1,
                        shown as f64 / seconds,
                        used.per(shown as f64)
                    );
                    view.read_with(cx, |s, _| {
                        println!(
                            "Composite {}",
                            summary(s.frames.times.as_deref().unwrap_or_default())
                        );
                    });
                    cx.update(|_, cx| finish(cx)).ok();
                }
                #[cfg(target_os = "macos")]
                Script::Snapshot(_, out) => {
                    let saved =
                        view.read_with(cx, |s, _| s.panels.snapshot(&out.to_string_lossy()));
                    println!("Snapshot {}", if saved { "saved" } else { "failed" });
                    cx.update(|_, cx| finish(cx)).ok();
                }
                #[cfg(not(target_os = "macos"))]
                Script::Snapshot(..) => unimplemented!("Snapshots need a Mac"),
            }
        })
        .detach();
}

async fn type_text(view: &Entity<Studio>, cx: &mut AsyncWindowContext) {
    view.update(cx, |s, cx| s.add_text(&serde_json::Value::Null, None, cx));
    let text = "The quick brown fox jumps over the lazy dog, then naps.";
    let (mut handled, mut drawn) = (vec![], vec![]);
    let used = Usage::now();
    for c in text.chars() {
        cx.background_executor()
            .timer(Duration::from_millis(60))
            .await;
        let start = Instant::now();
        let typed = cx.update(|window, cx| {
            view.update(cx, |s, cx| {
                s.replace_text_in_range(None, &c.to_string(), window, cx);
                s.frames.draws
            })
        });
        let Ok(draws) = typed else { return };
        handled.push(start.elapsed().as_secs_f64() * 1000.);
        while view.read_with(cx, |s, _| s.frames.draws) == draws {
            assert!(start.elapsed().as_secs() < 5, "GPUI isn't drawing");
            let wait = Duration::from_micros(200);
            cx.background_executor().timer(wait).await;
        }
        drawn.push(start.elapsed().as_secs_f64() * 1000.);
    }
    println!("Typing: each letter handled in {}", summary(&handled));
    println!("Typing: each letter drawn in {}", summary(&drawn));
    println!(
        "Typing: per letter {}",
        used.per(text.chars().count() as f64)
    );
    view.update(cx, |s, _| s.stop_typing());
}

async fn load(view: &Entity<Studio>, opened: Instant, cx: &mut AsyncWindowContext) {
    let launched = running() - opened.elapsed().as_secs_f64() * 1000.;
    let (mut shown, mut sharp) = (vec![], vec![]);
    let (mut i, mut read) = (0, None);
    loop {
        let start = if i == 0 { opened } else { Instant::now() };
        // What the slide needs is only known once the window has drawn it.
        let draws = view.read_with(cx, |s, _| s.frames.draws);
        if i > 0 {
            view.update(cx, |s, cx| {
                s.go(i);
                s.dirty = true;
                cx.notify();
            });
        }
        let mut first = None;
        let count = loop {
            let (open, (some, all)) = view.read_with(cx, |s, _| {
                let open = !s.deck.layers.is_empty() && i < s.deck.slides.len();
                let state = if open && s.frames.draws > draws {
                    s.frames.shows(&s.deck, i)
                } else {
                    (false, false)
                };
                (open.then_some(s.deck.slides.len()), state)
            });
            let time = start.elapsed().as_secs_f64() * 1000.;
            if open.is_some() {
                read.get_or_insert(time);
            }
            if some {
                first.get_or_insert(time);
            }
            if all {
                shown.push(first.unwrap_or(time));
                sharp.push(time);
                break open.unwrap_or(0);
            }
            assert!(time < 20_000., "Slide {} never finished", i + 1);
            cx.background_executor()
                .timer(Duration::from_millis(1))
                .await;
        };
        i += 1;
        if i >= count {
            break;
        }
    }
    println!(
        "Slide 1: project read in {:.0} ms, shows in {:.0} ms, sharp in {:.0} ms after the window; shows {:.0} ms after launch",
        read.unwrap_or(0.),
        shown[0],
        sharp[0],
        launched + shown[0]
    );
    println!("Other slides: show in {}", summary(&shown[1..]));
    println!("Other slides: sharp in {}", summary(&sharp[1..]));
}

fn middle(s: &Studio) -> Option<usize> {
    let (x, y) = (
        (s.active as f32 + 0.5) * s.deck.w as f32,
        s.deck.h as f32 / 2.,
    );
    let hit = |l: &Layer| l.visible && l.contains(x, y);
    s.deck.layers.iter().rposition(hit)
}

fn begin(view: Entity<Studio>, window: &mut Window, cx: &mut App, resize: bool) {
    let s = view.read(cx);
    let l = &s.deck.layers[middle(s).expect("Choose a slide with a layer in the middle")];
    let id = l.id.clone();
    let [ox, oy] = s.origin();
    let f = if resize { 1. } else { 0.5 };
    let start = point(
        px(ox + (l.x + l.w * f) * s.zoom),
        px(oy + (l.y + l.h * f) * s.zoom),
    );
    window.dispatch_event(
        PlatformInput::MouseDown(MouseDownEvent {
            position: start,
            button: MouseButton::Left,
            click_count: 1,
            ..Default::default()
        }),
        cx,
    );
    let s = view.read(cx);
    assert_eq!(s.selected.as_ref(), Some(&id));
    let drag = s.drag.as_ref().expect("The press must start a gesture");
    assert_eq!(drag.resizing(), resize);
    let run = Run {
        start,
        resize,
        composites: s.frames.times.as_ref().map_or(0, Vec::len),
        draws: 0,
        used: Usage::default(),
        last: Instant::now(),
        dispatch: vec![],
        interval: vec![],
    };
    step(view, window, run, 0);
}

struct Run {
    start: Point<Pixels>,
    resize: bool,
    composites: usize,
    draws: u64,
    used: Usage,
    last: Instant,
    dispatch: Vec<f64>,
    interval: Vec<f64>,
}

fn step(view: Entity<Studio>, window: &Window, mut run: Run, i: usize) {
    window.on_next_frame(move |window, cx| {
        let delta = 35. * (i as f32 * 0.09).sin() * view.read(cx).zoom;
        let position = run.start + point(px(delta), px(delta * 0.6));
        if i == 20 {
            run.used = Usage::now();
            run.draws = view.read(cx).frames.draws;
        }
        let t = Instant::now();
        window.dispatch_event(
            PlatformInput::MouseMove(MouseMoveEvent {
                position,
                pressed_button: Some(MouseButton::Left),
                // As in the Mac app's benchmark: no snapping.
                modifiers: Modifiers::command(),
            }),
            cx,
        );
        if i > 20 {
            run.dispatch.push(t.elapsed().as_secs_f64() * 1000.);
            run.interval.push((t - run.last).as_secs_f64() * 1000.);
        }
        run.last = t;
        if i < 180 {
            step(view, window, run, i + 1);
            return;
        }
        let used = run.used.per(160.);
        let draws = view.read(cx).frames.draws - run.draws;
        window.dispatch_event(
            PlatformInput::MouseUp(MouseUpEvent {
                position,
                button: MouseButton::Left,
                click_count: 1,
                ..Default::default()
            }),
            cx,
        );
        let s = view.read(cx);
        let i = s.selection().unwrap();
        let (before, after) = (&s.past.last().unwrap().layers[i], &s.deck.layers[i]);
        assert!(if run.resize {
            after.w != before.w
        } else {
            after.x != before.x
        });
        println!(
            "{}: input {}; frame interval {}; {draws} draws for 160 events; per event {used}",
            if run.resize { "Resize" } else { "Drag" },
            summary(&run.dispatch),
            summary(&run.interval),
        );
        let composites = &s.frames.times.as_deref().unwrap_or_default()[run.composites..];
        if !composites.is_empty() {
            println!("  {} composites, {}", composites.len(), summary(composites));
        }
        if run.resize {
            finish(cx)
        } else {
            window.on_next_frame(move |window, cx| begin(view, window, cx, true));
        }
    });
}

/// Confirms every movie slide moves and every saved blend changes its slide.
pub fn verify(deck: &Deck) -> Result<()> {
    let draw = |deck: &Deck, i, time| {
        backend::draw(&deck.request(i), time, 1., &mut 0)?.context("No pixels")
    };
    let (mut moving, mut blends) = (0, 0);
    for i in 0..deck.slides.len() {
        if deck.request(i).animated {
            let (a, b) = (draw(deck, i, 0.)?, draw(deck, i, 0.37)?);
            ensure!(a != b, "No movement on slide {}", i + 1);
            moving += 1;
        }
    }
    for (n, layer) in deck.layers.iter().enumerate() {
        if layer.seam.is_some() {
            let mut plain = deck.clone();
            plain.layers[n].seam = None;
            let i = layer.slide;
            ensure!(
                draw(deck, i, 0.)? != draw(&plain, i, 0.)?,
                "A blend on slide {} has no effect",
                i + 1
            );
            blends += 1;
        }
    }
    #[cfg(target_os = "macos")]
    let mut worst = 0f32;
    for i in 0..deck.slides.len() {
        let on = deck.on_slide_indices(i);
        if !on.iter().any(|&n| deck.layers[n].seam.is_some()) {
            continue;
        }
        // Blends the canvas leaves out, because they change nothing on this slide.
        let mut grouped = vec![];
        for part in deck.plan(i) {
            if let Part::Group { layers, .. } = part {
                grouped.extend(layers);
            }
        }
        let mut without = deck.clone();
        for n in on.into_iter().filter(|n| !grouped.contains(n)) {
            without.layers[n].seam = None;
        }
        let still = draw(deck, i, 0.)?;
        ensure!(
            still == draw(&without, i, 0.)?,
            "The canvas leaves out a blend that shows on slide {}",
            i + 1
        );
        #[cfg(target_os = "macos")]
        for scale in [1., 0.4] {
            let request = deck.request(i);
            let still = backend::draw(&request, 0., scale, &mut 0)?.context("No pixels")?;
            let live = backend::surface_pixels(&request, scale)?;
            let (mean, max) = difference(&still, &live, 2);
            if let Some(dir) = std::env::var_os("SCRL_LIVE_OUT") {
                let dir = std::path::Path::new(&dir);
                still.save(dir.join(format!("{}-{scale}-still.png", i + 1)))?;
                live.save(dir.join(format!("{}-{scale}-live.png", i + 1)))?;
            }
            println!(
                "Slide {} live at {scale}: mean {mean:.2}, max {max:.0}",
                i + 1
            );
            worst = worst.max(mean);
        }
    }
    // Stills are a little softer where a photo's height isn't a whole number of pixels.
    #[cfg(target_os = "macos")]
    ensure!(worst < 2., "Live blends differ from still ones");
    #[cfg(target_os = "macos")]
    movies(deck)?;
    #[cfg(target_os = "macos")]
    verify_trimmed_video(deck)?;
    println!("Verified {moving} moving slides and {blends} blends");
    Ok(())
}

/// Checks that trimming a video updates standalone playback, the live canvas, two distinct trims
/// of the same file on one slide, the still first frame (matching the original Mac app), and the
/// exported MP4's length and opening frame.
#[cfg(target_os = "macos")]
fn verify_trimmed_video(deck: &Deck) -> Result<()> {
    use crate::scene::{Slide, VideoTrim};
    use std::sync::Arc;

    // Pick a real movie with enough duration and visible change between 0 and the trim start.
    let mut chosen: Option<(crate::scene::Media, VideoTrim, image::RgbaImage)> = None;
    for m in deck
        .media
        .iter()
        .filter(|m| m.is_video_clip() && !m.path.as_os_str().is_empty() && m.duration >= 2.5)
    {
        let Some(backend::Picture::Surface(f0)) =
            backend::video_frame(&m.path, None, 1080, 0., &mut 0)?
        else {
            continue;
        };
        let full0 = backend::pixels(&f0);
        for frac in [0.4, 0.6, 0.25, 0.75] {
            let start =
                ((m.duration * frac).clamp(0.5, (m.duration - 1.0).max(0.5)) * 10.).round() / 10.;
            let end = (((start + 3.4).min(m.duration - 0.1).max(start + 0.5)) * 10.).round() / 10.;
            let trim = VideoTrim { start, end };
            let Some(backend::Picture::Surface(ft)) =
                backend::video_frame(&m.path, Some(trim), 1080, 0., &mut 0)?
            else {
                continue;
            };
            let trim0 = backend::pixels(&ft);
            if difference(&full0, &trim0, 8).0 > 2.0 {
                chosen = Some((m.clone(), trim, trim0));
                break;
            }
        }
        if chosen.is_some() {
            break;
        }
    }
    let Some((m, trim, trim0)) = chosen else {
        return Ok(());
    };
    let clip_len = trim.end - trim.start;
    let name = m.path.file_name().unwrap_or_default().to_string_lossy();

    // 1. Standalone live video: matches `trim.start`, moves, and loops back at `clip_len`.
    let Some(backend::Picture::Surface(at_start)) =
        backend::video_frame(&m.path, None, 1080, trim.start, &mut 0)?
    else {
        anyhow::bail!("No frame at trim start for {name}");
    };
    let at_start = backend::pixels(&at_start);
    let (start_diff, _) = difference(&at_start, &trim0, 8);
    ensure!(
        start_diff < 1.5,
        "Standalone trimmed {name} does not match trim start (mean {start_diff:.2})"
    );

    let Some(backend::Picture::Surface(looped)) =
        backend::video_frame(&m.path, Some(trim), 1080, clip_len, &mut 0)?
    else {
        anyhow::bail!("No looped frame for {name}");
    };
    let looped = backend::pixels(&looped);
    let (loop_diff, _) = difference(&trim0, &looped, 8);
    ensure!(
        loop_diff < 1.5,
        "Standalone trimmed {name} failed to loop back to trim start (mean {loop_diff:.2})"
    );

    let step = (clip_len * 0.5).min(0.4);
    let Some(backend::Picture::Surface(moved)) =
        backend::video_frame(&m.path, Some(trim), 1080, step, &mut 0)?
    else {
        anyhow::bail!("No mid-clip frame for {name}");
    };
    let moved = backend::pixels(&moved);
    ensure!(moved != trim0, "Standalone trimmed {name} did not advance");

    // Helper to build a single-slide deck containing one video layer.
    let make_slide = |w: u32, h: u32, layers: Vec<Layer>| {
        let mut d = Deck::new();
        d.w = w;
        d.h = h;
        d.slides = vec![Slide::blank()];
        d.media = Arc::new(vec![m.clone()]);
        d.layers = layers;
        d
    };
    let make_layer = |id: &str, x: f32, w: f32, h: f32, t: Option<VideoTrim>| {
        let mut l = Layer::from_media(&m, 0, w, h);
        l.id = id.into();
        (l.x, l.y, l.w, l.h) = (x, 0., w, h);
        if let Some(t) = t {
            Arc::make_mut(&mut l.data)["trim"] = t.to_json();
        }
        l
    };

    // 2. Live canvas (`LiveMetal` / `surface_pixels`) and still first frame parity with original.
    let (fw, fh) = trim0.dimensions();
    let full_deck = make_slide(
        fw,
        fh,
        vec![make_layer("full", 0., fw as f32, fh as f32, None)],
    );
    let trim_deck = make_slide(
        fw,
        fh,
        vec![make_layer("trimmed", 0., fw as f32, fh as f32, Some(trim))],
    );
    let trim_req = trim_deck.request(0);
    let live_full = backend::surface_pixels(&full_deck.request(0), 1.)?;
    let live_trim = backend::surface_pixels(&trim_req, 1.)?;
    let (live_vs_full, _) = difference(&live_full, &live_trim, 4);
    ensure!(
        live_vs_full > 1.5,
        "Live canvas for trimmed {name} still shows start of file (mean diff {live_vs_full:.2})"
    );
    let comp_trim = backend::draw(&trim_req, 0., 1., &mut 0)?.context("No pixels")?;
    let (live_vs_comp, _) = difference(&comp_trim, &live_trim, 4);
    ensure!(
        live_vs_comp < 2.0,
        "Live canvas differs from composited trimmed {name} (mean {live_vs_comp:.2})"
    );

    // Two layers on the same slide trimming the same video differently must not collide.
    let trim2 = VideoTrim {
        start: 0.,
        end: (trim.start * 0.8).max(0.5),
    };
    let half = (fw / 2).max(2) * 2;
    let pair_deck = make_slide(
        half * 2,
        fh,
        vec![
            make_layer("left", 0., half as f32, fh as f32, Some(trim)),
            make_layer("right", half as f32, half as f32, fh as f32, Some(trim2)),
        ],
    );
    let pair_req = pair_deck.request(0);
    let pair_live = backend::surface_pixels(&pair_req, 1.)?;
    let pair_comp = backend::draw(&pair_req, 0., 1., &mut 0)?.context("No pixels")?;
    let (pair_diff, _) = difference(&pair_comp, &pair_live, 4);
    ensure!(
        pair_diff < 2.0,
        "Live canvas differs for two trims of {name} on one slide (mean {pair_diff:.2})"
    );

    // 3. Still first frame matches the original Mac app's `CarouselExporter` pixel-for-pixel.
    let gpui_still = backend::full_still(&trim_req)?;
    let orig_still = backend::original_still(&trim_req)?;
    let max_still_diff = gpui_still
        .as_raw()
        .iter()
        .zip(orig_still.as_raw())
        .map(|(&a, &b)| a.abs_diff(b))
        .max()
        .unwrap_or(0);
    ensure!(
        max_still_diff == 0,
        "Trimmed {name} still first frame differs from original (max {max_still_diff})"
    );

    // 4. Moving MP4 export honors the trimmed length and starts on the trimmed part.
    let mp4 = std::env::temp_dir().join(format!("scrl-trim-verify-{}.mp4", std::process::id()));
    let _ = std::fs::remove_file(&mp4);
    let export_result = (|| -> Result<()> {
        backend::export(&trim_deck, 0, &mp4)?;
        let (_, exported_dur) = backend::size(&mp4, true).context("Cannot read exported MP4")?;
        let expected_dur = clip_len.clamp(3.0, 60.0);
        ensure!(
            (exported_dur - expected_dur).abs() < 0.25,
            "Exported trimmed {name} duration {exported_dur:.2}s != expected {expected_dur:.2}s"
        );
        let mut exp_deck = Deck::new();
        (exp_deck.w, exp_deck.h) = (fw, fh);
        exp_deck.slides = vec![Slide::blank()];
        let mut exp_layer = Layer::new(mp4.clone());
        (exp_layer.x, exp_layer.y, exp_layer.slide) = (0., 0., 0);
        (exp_layer.w, exp_layer.h) = (fw as f32, fh as f32);
        exp_deck.layers = vec![exp_layer];
        let exp_req = exp_deck.request(0);
        let exp0 = backend::draw(&exp_req, 0., 1., &mut 0)?.context("No exported frame 0")?;
        let full_comp = backend::draw(&full_deck.request(0), 0., 1., &mut 0)?
            .context("No untrimmed frame 0")?;
        let (exp_vs_trim, _) = difference(&exp0, &comp_trim, 8);
        let (exp_vs_full, _) = difference(&exp0, &full_comp, 8);
        // VideoSlideRenderer tags H.264 exports with BT.709 transfer (~6/255 gamma shift vs sRGB).
        ensure!(
            exp_vs_trim < 10.0 && exp_vs_trim * 2.5 < exp_vs_full,
            "Exported trimmed {name} opening frame does not match clip start (vs trim {exp_vs_trim:.2}, vs full {exp_vs_full:.2})"
        );
        let exp_mid =
            backend::draw(&exp_req, step, 1., &mut 0)?.context("No exported mid frame")?;
        let trim_mid =
            backend::draw(&trim_req, step, 1., &mut 0)?.context("No trimmed mid frame")?;
        let (mid_diff, _) = difference(&exp_mid, &trim_mid, 8);
        ensure!(
            exp_mid != exp0 && mid_diff < 10.0,
            "Exported trimmed {name} mid frame diverges from clip (mean {mid_diff:.2})"
        );
        println!(
            "Verified trimmed {name} ({:.1}s..{:.1}s): live diff {live_vs_comp:.2}, still max {max_still_diff}, export {exported_dur:.2}s (start diff {exp_vs_trim:.2} vs full {exp_vs_full:.2}, mid diff {mid_diff:.2})",
            trim.start, trim.end
        );
        Ok(())
    })();
    let _ = std::fs::remove_file(&mp4);
    export_result
}

/// Movies the canvas places by itself must look as they do in a slide.
#[cfg(target_os = "macos")]
fn movies(deck: &Deck) -> Result<()> {
    let movies = deck
        .media
        .iter()
        .filter(|m| crate::scene::is_movie(&m.path));
    for m in movies.take(24) {
        let name = m.path.file_name().unwrap_or_default().to_string_lossy();
        let Some(backend::Picture::Surface(frame)) =
            backend::video_frame(&m.path, None, 1080, 0., &mut 0)?
        else {
            println!("{name}: no picture");
            continue;
        };
        let frame = backend::pixels(&frame);
        let mut alone = deck.clone();
        (alone.w, alone.h) = frame.dimensions();
        let mut layer = Layer::new(m.path.clone());
        (layer.x, layer.y, layer.slide) = (0., 0., 0);
        (layer.w, layer.h) = (alone.w as f32, alone.h as f32);
        alone.layers = vec![layer];
        let still = backend::draw(&alone.request(0), 0., 1., &mut 0)?.context("No pixels")?;
        // The decoder rounds sizes to even numbers, which moves detail by part of a pixel.
        let (mean, max) = difference(&still, &frame, 8);
        println!("{name} {:?}: mean {mean:.2}, max {max:.0}", m.size);
        ensure!(mean < 1.5, "{name} looks different on its own");
    }
    Ok(())
}

/// The mean and largest difference between two pictures, after averaging squares of `n` pixels.
/// Live slides hold color at half size, so `n` is at least 2.
#[cfg(target_os = "macos")]
pub fn difference(a: &image::RgbaImage, b: &image::RgbaImage, n: u32) -> (f32, f32) {
    assert_eq!(a.dimensions(), b.dimensions());
    let (mut sum, mut max, mut count) = (0f64, 0f32, 0u32);
    for y in 0..a.height() / n {
        for x in 0..a.width() / n {
            for c in 0..3 {
                let of = |i: &image::RgbaImage| {
                    let at = |k| f32::from(i.get_pixel(x * n + k % n, y * n + k / n)[c]);
                    (0..n * n).map(at).sum::<f32>() / (n * n) as f32
                };
                let d = (of(a) - of(b)).abs();
                sum += f64::from(d);
                max = max.max(d);
                count += 1;
            }
        }
    }
    ((sum / f64::from(count.max(1))) as f32, max)
}
