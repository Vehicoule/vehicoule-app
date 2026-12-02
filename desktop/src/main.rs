//! Minimal desktop boot entrypoint for Vehicoule GPUI plumbing.

use gpui_kit::{AppContext, Bounds, TitlebarOptions, WindowBounds, WindowOptions, point, px, size};
use vehicoule_core::AccentSeed;
use vehicoule_desktop::BootProofView;
use vehicoule_desktop::fonts::load_app_fonts;
use vehicoule_desktop::host::{DesktopHost, default_data_dir};
use vehicoule_desktop::theme::{ContrastMode, ThemeMode, ThemeTokens};

fn main() {
    gpui_kit::application()
        .with_assets(gpui_kit::assets::Assets)
        .run(|cx| {
            gpui_kit::init(cx);
            let mode = ThemeMode::System.resolve(cx.window_appearance());
            let tokens = ThemeTokens::new(
                mode,
                ContrastMode::Standard,
                load_app_fonts(cx),
                AccentSeed::brand_fallback(),
            );
            tokens.apply_neutral_theme(cx);
            let host = DesktopHost::open(default_data_dir())
                .expect("failed to initialize Vehicoule desktop host");
            cx.set_global(host);

            let options = WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::centered(
                    None,
                    size(px(540.0), px(360.0)),
                    cx,
                ))),
                window_background: tokens.window_background_appearance(),
                titlebar: Some(TitlebarOptions {
                    title: Some("Vehicoule".into()),
                    appears_transparent: true,
                    traffic_light_position: Some(point(px(16.0), px(16.0))),
                }),
                ..Default::default()
            };
            gpui_kit::open_window(options, cx, |window, cx| {
                cx.new(|cx| BootProofView::new(window, cx))
            })
            .expect("failed to open Vehicoule window");
            cx.activate(true);
        });
}
