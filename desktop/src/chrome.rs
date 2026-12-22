use gpui::prelude::*;
use gpui::{
    Action, BoxShadow, Div, ElementId, FontWeight, Rgba, SharedString, Stateful, div, px, relative,
    rgb, rgba,
};

use crate::{
    CropIn, CropOut, DeletePhoto, ExportPng, Fit, GoToSlide, ImportPhoto, Next, OpenProject,
    Previous, Redo, RotateLeft, RotateRight, Undo, ZoomIn, ZoomOut,
};

// Open-SCRL Studio dark palette (mirrors src/styles/studio/tokens.css).
const BG_PANEL: u32 = 0x252528ff;
const BG_INSET: u32 = 0x232329;
const BG_HOVER: u32 = 0x2c2c33;
const BG_ACTIVE: u32 = 0x35353f;
const INK: u32 = 0xf4f4f6;
const INK_DIM: u32 = 0xa1a1ad;
const INK_FAINT: u32 = 0x8e8e9a;
const ACCENT: u32 = 0x409cff;
const ACCENT_HOVER: u32 = 0xc4b5ff;
const ACCENT_ACTIVE: u32 = 0x9b82ff;
const ACCENT_INK: u32 = 0x1b1333;
const ACCENT_SOFT: u32 = 0x409cff24;
const ACCENT_SOFT_HOVER: u32 = 0x409cff38;
const LINE: u32 = 0xffffff14;
const LINE_STRONG: u32 = 0xffffff24;
const DANGER_BG: u32 = 0x2a1618;
const DANGER_BG_HOVER: u32 = 0x3b1d20;
const DANGER_BG_ACTIVE: u32 = 0x472327;
const DANGER_INK: u32 = 0xfee2e2;
const DANGER_BORDER: u32 = 0xf8717138;
const BRAND_SWATCHES: [u32; 4] = [0xa28bff, 0x7dbbff, 0x65d6c5, 0xf29bcb];

#[derive(Clone, Copy)]
enum ButtonTone {
    Ghost,
    Inset,
    AccentSoft,
    Primary,
    Danger,
}

fn panel_shadows() -> Vec<BoxShadow> {
    vec![
        BoxShadow::new(px(0.), px(24.), rgba(0x000000cc).into())
            .blur_radius(px(60.))
            .spread_radius(px(-20.)),
    ]
}

fn glass_surface() -> Div {
    div()
        .bg(rgba(BG_PANEL))
        .border_1()
        .border_color(rgba(LINE))
        .rounded(px(14.))
        .shadow(panel_shadows())
}

fn divider(height: f32) -> Div {
    div()
        .flex_shrink_0()
        .w(px(1.))
        .h(px(height))
        .bg(rgba(LINE_STRONG))
        .mx(px(4.))
}

fn brand_mark() -> Div {
    div()
        .flex_shrink_0()
        .size(px(26.))
        .rounded(px(8.))
        .bg(rgba(ACCENT_SOFT))
        .border_1()
        .border_color(rgba(0x409cff44))
        .flex()
        .items_center()
        .justify_center()
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(2.5))
                .child(
                    div()
                        .flex()
                        .flex_row()
                        .gap(px(2.5))
                        .child(
                            div()
                                .size(px(4.5))
                                .rounded_full()
                                .bg(rgb(BRAND_SWATCHES[0])),
                        )
                        .child(
                            div()
                                .size(px(4.5))
                                .rounded_full()
                                .bg(rgb(BRAND_SWATCHES[1])),
                        ),
                )
                .child(
                    div()
                        .flex()
                        .flex_row()
                        .gap(px(2.5))
                        .child(
                            div()
                                .size(px(4.5))
                                .rounded_full()
                                .bg(rgb(BRAND_SWATCHES[2])),
                        )
                        .child(
                            div()
                                .size(px(4.5))
                                .rounded_full()
                                .bg(rgb(BRAND_SWATCHES[3])),
                        ),
                ),
        )
}

fn action_button<A: Action + Clone + 'static>(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    action: A,
    tone: ButtonTone,
) -> Stateful<Div> {
    let (bg_color, hover_bg, active_bg, text_col, border_col, weight): (
        Rgba,
        Rgba,
        Rgba,
        Rgba,
        Option<Rgba>,
        FontWeight,
    ) = match tone {
        ButtonTone::Ghost => (
            rgba(0x00000000),
            rgb(BG_HOVER),
            rgb(BG_ACTIVE),
            rgb(INK_DIM),
            None,
            FontWeight::MEDIUM,
        ),
        ButtonTone::Inset => (
            rgb(BG_INSET),
            rgb(BG_HOVER),
            rgb(BG_ACTIVE),
            rgb(INK),
            Some(rgba(LINE)),
            FontWeight::MEDIUM,
        ),
        ButtonTone::AccentSoft => (
            rgba(ACCENT_SOFT),
            rgba(ACCENT_SOFT_HOVER),
            rgba(0x409cff4a),
            rgb(ACCENT),
            Some(rgba(0x409cff38)),
            FontWeight::MEDIUM,
        ),
        ButtonTone::Primary => (
            rgb(ACCENT),
            rgb(ACCENT_HOVER),
            rgb(ACCENT_ACTIVE),
            rgb(ACCENT_INK),
            None,
            FontWeight::SEMIBOLD,
        ),
        ButtonTone::Danger => (
            rgb(DANGER_BG),
            rgb(DANGER_BG_HOVER),
            rgb(DANGER_BG_ACTIVE),
            rgb(DANGER_INK),
            Some(rgba(DANGER_BORDER)),
            FontWeight::MEDIUM,
        ),
    };

    let hover_text = match tone {
        ButtonTone::Ghost => rgb(INK),
        _ => text_col,
    };

    div()
        .id(id)
        .flex()
        .flex_row()
        .items_center()
        .justify_center()
        .h(px(30.))
        .px(px(10.))
        .rounded(px(8.))
        .bg(bg_color)
        .text_color(text_col)
        .text_size(px(12.))
        .font_weight(weight)
        .whitespace_nowrap()
        .cursor_pointer()
        .when_some(border_col, |el, color| el.border_1().border_color(color))
        .hover(move |style| style.bg(hover_bg).text_color(hover_text))
        .active(move |style| style.bg(active_bg))
        .on_click(move |_, window, cx| {
            window.dispatch_action(Box::new(action.clone()), cx);
        })
        .child(label.into())
}

fn format_zoom(zoom: f32) -> String {
    let pct = if zoom.is_finite() && zoom > 0.0 {
        (zoom * 100.0).round() as i32
    } else {
        100
    };
    format!("{pct}%")
}

fn format_degrees(rotation: f32) -> String {
    if !rotation.is_finite() {
        return "0°".to_string();
    }
    let normalized = if rotation.abs() < 0.05 { 0.0 } else { rotation };
    if (normalized - normalized.round()).abs() < 0.05 {
        format!("{}°", normalized.round() as i32)
    } else {
        format!("{normalized:.1}°")
    }
}

fn format_crop(crop: f32) -> String {
    if !crop.is_finite() || crop <= 0.0 {
        "1.00×".to_string()
    } else {
        format!("{crop:.2}×")
    }
}

pub fn toolbar(name: String, zoom: f32) -> impl IntoElement {
    let project_title = if name.trim().is_empty() {
        "Untitled Carousel".to_string()
    } else {
        name
    };
    let zoom_label = format_zoom(zoom);

    let command_island = glass_surface()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(4.))
        .px(px(8.))
        .py(px(6.))
        .min_h(px(46.))
        .min_w_0()
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .gap(px(8.))
                .pl(px(2.))
                .pr(px(6.))
                .min_w_0()
                .child(brand_mark())
                .child(
                    div()
                        .max_w(px(220.))
                        .truncate()
                        .text_size(px(14.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(rgb(INK))
                        .child(project_title),
                ),
        )
        .child(divider(20.))
        .child(action_button(
            "tb-open",
            "Open",
            OpenProject,
            ButtonTone::Ghost,
        ))
        .child(action_button(
            "tb-import",
            "Import",
            ImportPhoto,
            ButtonTone::Inset,
        ))
        .child(divider(20.))
        .child(action_button("tb-undo", "Undo", Undo, ButtonTone::Ghost))
        .child(action_button("tb-redo", "Redo", Redo, ButtonTone::Ghost));

    let zoom_pill = div()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(2.))
        .p(px(2.))
        .rounded(px(9.))
        .bg(rgb(BG_INSET))
        .border_1()
        .border_color(rgba(LINE))
        .child(
            action_button("tb-zoom-out", "−", ZoomOut, ButtonTone::Ghost)
                .h(px(26.))
                .w(px(26.))
                .px(px(0.))
                .text_size(px(14.)),
        )
        .child(
            div()
                .id("tb-zoom-readout")
                .flex()
                .items_center()
                .justify_center()
                .h(px(26.))
                .min_w(px(50.))
                .px(px(6.))
                .rounded(px(6.))
                .text_size(px(11.5))
                .font_weight(FontWeight::MEDIUM)
                .text_color(rgb(INK))
                .cursor_pointer()
                .hover(|style| style.bg(rgb(BG_HOVER)))
                .active(|style| style.bg(rgb(BG_ACTIVE)))
                .on_click(|_, window, cx| {
                    window.dispatch_action(Box::new(Fit), cx);
                })
                .child(zoom_label),
        )
        .child(
            action_button("tb-zoom-in", "+", ZoomIn, ButtonTone::Ghost)
                .h(px(26.))
                .w(px(26.))
                .px(px(0.))
                .text_size(px(14.)),
        )
        .child(
            action_button("tb-fit", "Fit", Fit, ButtonTone::Ghost)
                .h(px(26.))
                .px(px(8.))
                .text_size(px(11.5)),
        );

    let publish_island = glass_surface()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(6.))
        .px(px(8.))
        .py(px(6.))
        .min_h(px(46.))
        .flex_shrink_0()
        .child(zoom_pill)
        .child(divider(20.))
        .child(
            action_button("tb-export", "Export PNG", ExportPng, ButtonTone::Primary).px(px(13.)),
        );

    div()
        .w_full()
        .flex_shrink_0()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .gap(px(10.))
        .px(px(10.))
        .pt(px(10.))
        .pb(px(6.))
        .child(command_island)
        .child(publish_island)
}

fn inspector_section_header(title: &'static str, readout: String) -> Div {
    div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .child(
            div()
                .text_size(px(12.))
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(rgb(INK))
                .child(title),
        )
        .child(
            div()
                .px(px(8.))
                .py(px(2.))
                .rounded(px(6.))
                .bg(rgb(BG_INSET))
                .border_1()
                .border_color(rgba(LINE))
                .text_size(px(11.))
                .font_weight(FontWeight::MEDIUM)
                .text_color(rgb(ACCENT))
                .child(readout),
        )
}

fn segmented_pair<A1, A2>(
    left_id: &'static str,
    left_label: &'static str,
    left_action: A1,
    right_id: &'static str,
    right_label: &'static str,
    right_action: A2,
) -> Div
where
    A1: Action + Clone + 'static,
    A2: Action + Clone + 'static,
{
    div()
        .w_full()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(3.))
        .p(px(3.))
        .rounded(px(9.))
        .bg(rgb(BG_INSET))
        .border_1()
        .border_color(rgba(LINE))
        .child(
            action_button(left_id, left_label, left_action, ButtonTone::Ghost)
                .flex_1()
                .h(px(28.))
                .rounded(px(6.))
                .text_color(rgb(INK)),
        )
        .child(
            action_button(right_id, right_label, right_action, ButtonTone::Ghost)
                .flex_1()
                .h(px(28.))
                .rounded(px(6.))
                .text_color(rgb(INK)),
        )
}

pub fn inspector(selected: Option<String>, rotation: f32, crop: f32) -> impl IntoElement {
    let has_selection = selected.is_some();
    let rotation_label = format_degrees(rotation);
    let crop_label = format_crop(crop);
    let crop_ratio = if crop.is_finite() {
        ((crop - 1.0) / 2.0).clamp(0.06, 1.0)
    } else {
        0.06
    };

    let header = div()
        .h(px(44.))
        .px(px(12.))
        .border_b_1()
        .border_color(rgba(LINE))
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .flex_shrink_0()
        .child(
            div()
                .h(px(28.))
                .px(px(12.))
                .rounded(px(8.))
                .bg(rgb(BG_INSET))
                .border_1()
                .border_color(rgba(LINE))
                .flex()
                .items_center()
                .text_size(px(12.))
                .font_weight(FontWeight::MEDIUM)
                .text_color(rgb(INK))
                .child("Properties"),
        )
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .gap(px(6.))
                .child(div().size(px(6.)).rounded_full().bg(if has_selection {
                    rgb(ACCENT)
                } else {
                    rgb(INK_FAINT)
                }))
                .child(
                    div()
                        .text_size(px(11.))
                        .font_weight(FontWeight::MEDIUM)
                        .text_color(if has_selection {
                            rgb(INK)
                        } else {
                            rgb(INK_DIM)
                        })
                        .child(if has_selection { "Media" } else { "Stage" }),
                ),
        );

    let selection_card = match selected {
        Some(layer_name) => {
            let display_name = if layer_name.trim().is_empty() {
                "Selected Photo".to_string()
            } else {
                layer_name
            };
            div()
                .p(px(12.))
                .rounded(px(10.))
                .bg(rgb(BG_INSET))
                .border_1()
                .border_color(rgba(LINE_STRONG))
                .flex()
                .flex_col()
                .gap(px(4.))
                .child(
                    div()
                        .text_size(px(10.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(rgb(INK_FAINT))
                        .child("SELECTED LAYER"),
                )
                .child(
                    div()
                        .truncate()
                        .text_size(px(14.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(rgb(INK))
                        .child(display_name),
                )
        }
        None => div()
            .p(px(12.))
            .rounded(px(10.))
            .bg(rgb(BG_INSET))
            .border_1()
            .border_color(rgba(LINE))
            .flex()
            .flex_col()
            .gap(px(8.))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(3.))
                    .child(
                        div()
                            .text_size(px(13.))
                            .font_weight(FontWeight::SEMIBOLD)
                            .text_color(rgb(INK))
                            .child("No photo selected"),
                    )
                    .child(div().text_size(px(11.5)).text_color(rgb(INK_DIM)).child(
                        "Click a photo on the stage or import one to adjust transform and crop.",
                    )),
            )
            .child(
                action_button(
                    "insp-import-empty",
                    "Import Media",
                    ImportPhoto,
                    ButtonTone::AccentSoft,
                )
                .w_full()
                .h(px(30.)),
            ),
    };

    let transform_controls = div()
        .flex()
        .flex_col()
        .gap(px(14.))
        .when(!has_selection, |el| el.opacity(0.65))
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(8.))
                .child(inspector_section_header("Rotation", rotation_label))
                .child(segmented_pair(
                    "insp-rotate-left",
                    "↺ Left",
                    RotateLeft,
                    "insp-rotate-right",
                    "Right ↻",
                    RotateRight,
                )),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(8.))
                .child(inspector_section_header("Crop", crop_label))
                .child(
                    div()
                        .w_full()
                        .h(px(4.))
                        .rounded_full()
                        .bg(rgb(BG_INSET))
                        .overflow_hidden()
                        .child(
                            div()
                                .h_full()
                                .w(relative(crop_ratio))
                                .rounded_full()
                                .bg(rgb(ACCENT)),
                        ),
                )
                .child(segmented_pair(
                    "insp-crop-out",
                    "− Out",
                    CropOut,
                    "insp-crop-in",
                    "In +",
                    CropIn,
                )),
        );

    let footer = div()
        .pt(px(12.))
        .border_t_1()
        .border_color(rgba(LINE))
        .when(!has_selection, |el| el.opacity(0.55))
        .child(
            action_button(
                "insp-delete-photo",
                "Delete Layer",
                DeletePhoto,
                ButtonTone::Danger,
            )
            .w_full()
            .h(px(34.)),
        );

    div()
        .w(px(280.))
        .h_full()
        .flex_shrink_0()
        .pr(px(10.))
        .py(px(4.))
        .child(
            glass_surface()
                .size_full()
                .flex()
                .flex_col()
                .overflow_hidden()
                .child(header)
                .child(
                    div()
                        .flex_1()
                        .min_h_0()
                        .p(px(14.))
                        .flex()
                        .flex_col()
                        .gap(px(16.))
                        .child(selection_card)
                        .child(transform_controls)
                        .child(div().flex_1())
                        .child(footer),
                ),
        )
}

fn slide_tile(index: usize, is_active: bool, content: impl IntoElement) -> Stateful<Div> {
    let slide_number = format!("{}", index + 1);

    let preview = div()
        .w(px(50.))
        .h(px(62.))
        .rounded(px(7.))
        .overflow_hidden()
        .flex()
        .flex_col()
        .justify_between()
        .p(px(2.))
        .when_else(
            is_active,
            |el| el.bg(rgb(BG_HOVER)).border_2().border_color(rgb(ACCENT)),
            |el| {
                el.bg(rgb(BG_INSET))
                    .border_1()
                    .border_color(rgba(LINE_STRONG))
                    .hover(|style| style.bg(rgb(BG_HOVER)).border_color(rgba(0xffffff55)))
            },
        )
        .child(content);

    div()
        .id(ElementId::named_usize("studio-slide", index))
        .flex_shrink_0()
        .flex()
        .flex_col()
        .items_center()
        .gap(px(4.))
        .cursor_pointer()
        .on_click(move |_, window, cx| {
            window.dispatch_action(Box::new(GoToSlide(index)), cx);
        })
        .child(preview)
        .child(
            div()
                .text_size(px(10.))
                .font_weight(if is_active {
                    FontWeight::SEMIBOLD
                } else {
                    FontWeight::NORMAL
                })
                .text_color(if is_active {
                    rgb(ACCENT)
                } else {
                    rgb(INK_FAINT)
                })
                .child(slide_number),
        )
}

pub fn strip(active: usize, tiles: Vec<impl IntoElement>) -> impl IntoElement {
    let count = tiles.len();
    let summary = if count == 0 {
        "No slides".to_string()
    } else {
        format!("Slide {} of {}", (active + 1).min(count), count)
    };

    let heading_controls = div()
        .flex_shrink_0()
        .w(px(152.))
        .flex()
        .flex_col()
        .gap(px(8.))
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(2.))
                .child(
                    div()
                        .text_size(px(12.))
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(rgb(INK))
                        .child("Slides"),
                )
                .child(
                    div()
                        .text_size(px(11.))
                        .text_color(rgb(INK_DIM))
                        .child(summary),
                ),
        )
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .gap(px(4.))
                .child(
                    action_button("strip-prev", "‹ Prev", Previous, ButtonTone::Inset)
                        .h(px(26.))
                        .px(px(9.))
                        .text_size(px(11.5)),
                )
                .child(
                    action_button("strip-next", "Next ›", Next, ButtonTone::Inset)
                        .h(px(26.))
                        .px(px(9.))
                        .text_size(px(11.5)),
                ),
        );

    let slides_row = div()
        .id("studio-slide-strip")
        .flex_1()
        .min_w_0()
        .overflow_x_scroll()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(10.))
        .py(px(2.))
        .when(count == 0, |el| {
            el.child(
                div()
                    .px(px(12.))
                    .py(px(10.))
                    .rounded(px(8.))
                    .bg(rgb(BG_INSET))
                    .border_1()
                    .border_color(rgba(LINE))
                    .text_size(px(12.))
                    .text_color(rgb(INK_DIM))
                    .child("Open a project or import photos to populate slides."),
            )
        })
        .children(
            tiles
                .into_iter()
                .enumerate()
                .map(|(index, content)| slide_tile(index, index == active, content)),
        );

    div()
        .w_full()
        .flex_shrink_0()
        .px(px(10.))
        .pt(px(6.))
        .pb(px(10.))
        .child(
            glass_surface()
                .w_full()
                .min_h(px(98.))
                .px(px(14.))
                .py(px(10.))
                .flex()
                .flex_row()
                .items_center()
                .gap(px(14.))
                .child(heading_controls)
                .child(divider(56.))
                .child(slides_row),
        )
}
