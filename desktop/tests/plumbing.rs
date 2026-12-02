//! Headless GPUI plumbing tests verifying scoped store isolation and neutral theming.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use gpui_kit::component::Theme;
use gpui_kit::{
    AppContext, Bounds, Context, Entity, IntoElement, ParentElement, Render, StyleRefinement,
    Styled, Subscription, TestAppContext, Window, WindowAppearance, WindowBounds, WindowOptions,
    div, px, size,
};
use vehicoule_core::{AccentSeed, HomeSnapshot, PlayheadSnapshot};
use vehicoule_desktop::fonts::load_app_fonts;
use vehicoule_desktop::host::{DesktopHost, ScopedStore};
use vehicoule_desktop::theme::{ContrastMode, ThemeMode, ThemeTokens};

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

struct TempDir(PathBuf);
impl TempDir {
    fn new() -> Self {
        let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("vehicoule-gpui-{}-{seq}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }
}
impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct Probe<T: 'static> {
    store: Entity<ScopedStore<T>>,
    renders: Arc<AtomicUsize>,
    _sub: Subscription,
}
impl<T: Clone + Send + Sync + 'static> Render for Probe<T> {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.fetch_add(1, Ordering::SeqCst);
        let _ = self.store.read(cx).snapshot();
        div()
    }
}

struct SplitRoot {
    home: Entity<Probe<HomeSnapshot>>,
    playhead: Entity<Probe<PlayheadSnapshot>>,
}
impl Render for SplitRoot {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let pane = StyleRefinement::default().w(px(200.0)).h(px(40.0));
        div()
            .size_full()
            .child(self.home.clone().cached(pane.clone()))
            .child(self.playhead.clone().cached(pane))
    }
}

#[gpui_kit::test]
fn playhead_updates_do_not_rerender_sibling_home_view(cx: &mut TestAppContext) {
    cx.executor().allow_parking();
    let temp = TempDir::new();
    cx.update(gpui_kit::init);

    let (home_renders, home_notifies, playhead_renders) = (
        Arc::new(AtomicUsize::new(0)),
        Arc::new(AtomicUsize::new(0)),
        Arc::new(AtomicUsize::new(0)),
    );

    let (handle, stores, _obs) = cx.update(|cx| {
        let tokens = ThemeTokens::new(
            ThemeMode::System,
            WindowAppearance::Dark,
            ContrastMode::Standard,
            load_app_fonts(cx),
            AccentSeed::brand_fallback(),
        );
        tokens.apply_neutral_theme(cx);
        let neutral_primary = Theme::global(cx).colors.primary;
        let custom = AccentSeed {
            rgb: [0xE0, 0x4F, 0x3A],
            is_fallback: false,
        };
        cx.global_mut::<ThemeTokens>().set_accent(custom);
        assert_eq!(Theme::global(cx).colors.primary, neutral_primary);
        assert!(ThemeTokens::sync_appearance(WindowAppearance::Light, cx));
        assert_eq!(cx.global::<ThemeTokens>().mode, ThemeMode::Light);
        assert_eq!(cx.global::<ThemeTokens>().accent_seed, custom);

        let host = DesktopHost::open_headless(&temp.0).unwrap();
        let stores = host.create_stores(cx);
        cx.set_global(host);

        let hn = Arc::clone(&home_notifies);
        let obs = cx.observe(&stores.home, move |_, _| {
            hn.fetch_add(1, Ordering::SeqCst);
        });
        let (hr, pr) = (Arc::clone(&home_renders), Arc::clone(&playhead_renders));
        let (hs, ps) = (stores.home.clone(), stores.playhead.clone());
        let opts = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(Bounds::new(
                Default::default(),
                size(px(480.0), px(320.0)),
            ))),
            ..Default::default()
        };
        let (handle, _) = gpui_kit::open_window(opts, cx, move |_, cx| {
            let home = cx.new(|cx| Probe {
                _sub: cx.observe(&hs, |_, _, cx| cx.notify()),
                store: hs,
                renders: hr,
            });
            let playhead = cx.new(|cx| Probe {
                _sub: cx.observe(&ps, |_, _, cx| cx.notify()),
                store: ps,
                renders: pr,
            });
            cx.new(|_| SplitRoot { home, playhead })
        })
        .unwrap();
        (handle, stores, obs)
    });

    cx.update_window(handle, |_, w, cx| w.draw(cx).clear(cx))
        .unwrap();
    let (h0, p0) = (
        home_renders.load(Ordering::SeqCst),
        playhead_renders.load(Ordering::SeqCst),
    );
    assert!(h0 >= 1 && p0 >= 1);

    let deadline = Instant::now() + Duration::from_secs(2);
    for ms in [15_000_u64, 42_000, 83_000] {
        cx.update(|cx| {
            let host = cx.global::<DesktopHost>();
            let coord = host.coordinator().clone();
            host.spawn_command(async move {
                let _ = coord.seek(ms).await;
            });
        });
        while cx.read_entity(&stores.playhead, |s, _| s.snapshot().position_ms) != ms {
            assert!(Instant::now() < deadline, "playhead did not reach {ms}ms");
            cx.run_until_parked();
            std::thread::yield_now();
        }
        cx.update_window(handle, |_, w, cx| w.draw(cx).clear(cx))
            .unwrap();
    }

    assert_eq!(home_notifies.load(Ordering::SeqCst), 0);
    assert_eq!(home_renders.load(Ordering::SeqCst), h0);
    assert!(playhead_renders.load(Ordering::SeqCst) >= p0 + 3);
}
