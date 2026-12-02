//! Vehicoule desktop GPUI plumbing (`docs/PLAN.md` §3, `docs/DESIGN.md` §2).

pub mod fonts;
pub mod host;
pub mod theme;

use gpui_kit::base::{h_flex, v_flex};
use gpui_kit::{
    Context, FontWeight, InteractiveElement, IntoElement, ParentElement, Render, Styled,
    Subscription, Window, WindowControlArea, div, px,
};
use vehicoule_core::AccentSeed;

use crate::fonts::tabular_numerals;
use crate::theme::{ThemeMode, ThemeTokens};

/// Minimal diagnostic boot view proving native macOS blur, traffic-light drag strip,
/// Google Sans Flex variable weights (`400/500/600/700`), and `tnum` numerals.
pub struct BootProofView {
    _appearance_sub: Subscription,
}

impl BootProofView {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let _appearance_sub = cx.observe_window_appearance(window, |_, window, cx| {
            let cur = cx.global::<ThemeTokens>().clone();
            let resolved = ThemeMode::System.resolve(window.appearance());
            if resolved != cur.mode {
                ThemeTokens::new(
                    resolved,
                    cur.contrast,
                    cur.font_family,
                    AccentSeed::brand_fallback(),
                )
                .apply_neutral_theme(cx);
                cx.notify();
            }
        });
        Self { _appearance_sub }
    }
}

impl Render for BootProofView {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let t = cx.global::<ThemeTokens>().clone();
        let rows = [
            ("400 Regular — Google Sans Flex", FontWeight::NORMAL),
            ("500 Medium — Google Sans Flex", FontWeight::MEDIUM),
            ("600 Semibold — Google Sans Flex", FontWeight::SEMIBOLD),
            ("700 Bold — Google Sans Flex", FontWeight::BOLD),
        ]
        .map(|(l, w)| div().text_size(px(14.0)).font_weight(w).child(l));

        let card = v_flex()
            .w(px(440.0))
            .p(px(24.0))
            .rounded(px(16.0))
            .bg(t.floating.bg)
            .border_1()
            .border_color(t.floating.border)
            .gap(px(14.0))
            .child(
                h_flex()
                    .gap(px(8.0))
                    .child(div().size(px(8.0)).rounded_full().bg(t.accent_indicator))
                    .child(
                        div()
                            .text_size(px(18.0))
                            .font_weight(FontWeight::SEMIBOLD)
                            .child("Vehicoule"),
                    )
                    .child(
                        div()
                            .ml_auto()
                            .text_size(px(12.0))
                            .text_color(t.text_secondary)
                            .child(t.font_family.clone()),
                    ),
            )
            .child(v_flex().gap(px(6.0)).children(rows))
            .child(
                h_flex()
                    .pt(px(12.0))
                    .border_t_1()
                    .border_color(t.floating.border)
                    .justify_between()
                    .child(
                        div()
                            .text_size(px(12.0))
                            .text_color(t.text_secondary)
                            .child("tnum"),
                    )
                    .child(
                        div()
                            .text_size(px(14.0))
                            .font_weight(FontWeight::MEDIUM)
                            .font_features(tabular_numerals())
                            .child("01:23 / 04:56"),
                    ),
            )
            .child(
                div()
                    .h(px(4.0))
                    .w_full()
                    .rounded_full()
                    .bg(t.floating.border)
                    .child(
                        div()
                            .h_full()
                            .w(px(116.0))
                            .rounded_full()
                            .bg(t.accent_progress),
                    ),
            );

        v_flex()
            .size_full()
            .bg(t.chrome.bg)
            .font_family(t.font_family)
            .text_color(t.text_primary)
            .child(
                div()
                    .h(px(44.0))
                    .w_full()
                    .window_control_area(WindowControlArea::Drag),
            )
            .child(h_flex().flex_1().p(px(24.0)).justify_center().child(card))
    }
}
