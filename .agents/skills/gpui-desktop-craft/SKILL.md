---
name: gpui-desktop-craft
description: "Vehicoule Desktop GPUI engineering & anti-bloat craft guide. Read before creating or modifying anything in desktop/ so you avoid macOS 27 SDK/blur/drag regressions, variable-font pitfalls, parallel theme bloat, and 100k-LoC UI drift."
---

# Vehicoule GPUI Desktop Craft

Read this alongside `docs/DESIGN.md`, `docs/NOTES.md`, and `.agents/skills/gpui-kit/SKILL.md` before writing or editing any code in `desktop/`.

## 1. Anti-100k-LoC Discipline (Non-Negotiable)

Vehicoule Desktop is a **thin composition layer** over `vehicoule-core` and `gpui-kit`. Bloat starts in PR 1 if you reinvent what `gpui-kit` or `vehicoule-core` already provides.

1. **Hard PR budget**: aim for **~300–600 LoC** of hand-written Rust per PR (never exceed ~1,000 LoC). If a single file exceeds ~200–250 LoC in early plumbing/shell slices, pause and look for duplicated abstractions.
2. **One theme system (`cx.theme()`)**:
   - Do **not** build a parallel 300–400 LoC `ThemeTokens` palette next to `gpui_kit::component::Theme`.
   - Configure `cx.theme()` neutrally (`Theme::change` + minimal `Theme::update`) for text, borders, inputs, buttons, popovers, lists, tabs, and focus rings.
   - Keep Vehicoule's own global struct tiny (~80–150 LoC total including WCAG clamping + tests): mode/contrast preference, floating container surface, and the 4 surgical OkLab `AccentTokens` (`halo`, `play` + `on_play`, `progress`, `indicator`).
   - Never inject dynamic OkLab artwork accents into `gpui_kit::component::Theme`.
3. **Compose `gpui-kit` components**: use `gpui_kit::component` (`Button`, `Input`, `Popover`, `Scrollable`, `List`, `Select`, etc.) and `gpui_kit::base` (`h_flex`, `v_flex`) instead of hand-rolling bespoke raw-`div` widgets.
4. **No throwaway scaffolding**: never spend 150–500 LoC on temporary diagnostic screens, procedural fake-artwork PNG generators, or speculative unused i18n keys.
5. **No copy-pasted bridges**: never duplicate `crates/vehicoule-ffi/src/gateway.rs` or other cross-crate adapters inside `desktop/`. Extract once cleanly when live plugin wiring is in scope.
6. **Upstream `gpui-pre` only**: depend on `gpui-kit` with `default-features = false, features = ["gpui-pre", "component", "assets", "x11"]` and `test-support` in `[dev-dependencies]` only. Zero `gpui-fast`-only APIs.

## 2. Verified macOS 27 & `gpui-pre` / `gpui-kit` Invariants

Every item below was hit and root-caused in `gpui-pre-macos-0.3.15` / `gpui-component-0.12.0`:

| Area | Pitfall | Required Pattern |
|---|---|---|
| **macOS 27 Chrome & Traffic Lights** | Nixpkgs default `apple-sdk-14.4` forces pre-Tahoe legacy traffic lights & square corners. | Keep `pkgs.apple-sdk_27` in `flake.nix` `mkShell.buildInputs` (not `packages`). Verify `otool -l target/debug/vehicoule-desktop \| grep -A5 LC_BUILD_VERSION` reports `sdk 27.0` and `minos 14.0`. |
| **Native Blur (`WindowBackgroundAppearance::Blurred`)** | `gpui-component` `RootPlugin::style` paints `.bg(cx.theme().tokens.background)` (reconciled from `t.colors.background`). An opaque `alpha = 1.0` hides `NSVisualEffectView`. Meanwhile `gpui-pre-macos` strips AppKit's white tint & saturation, so `alpha = 0.20` turns Light sidebars muddy grey. | Set `t.colors.background = chrome_bg` with calibrated frosted-glass alpha: **`~0.72–0.78` on `#F7F8FA` (Light)**, **`~0.62–0.68` on `#121317` (Dark)**, **`1.0` opaque in Black OLED / High Contrast**. Do **not** double-paint `chrome_bg` in your root view on top of `Root`. Call `window.set_background_appearance(...)` when switching Blurred ↔ Opaque modes live. |
| **Native Window Drag** | Setting `app_owns_titlebar_drag: true` disables AppKit drag unless you manually call `window.start_window_move()` (as `gpui-component::TitleBar` does). | Leave `app_owns_titlebar_drag: false` (default) when using `WindowControlArea::Drag` in custom borderless layouts. Use `TitlebarOptions { title: None, appears_transparent: true, traffic_light_position: Some(point(px(14.0), px(14.0))) }`. |
| **Google Sans Flex Variable Weights (`400..700`)** | On macOS, `cx.text_system().add_fonts(Cow::Owned(bytes))` only loads font index `0` (`Regular`) via `font_kit`'s `MemSource`. | On `#[cfg(target_os = "macos")]`, register `GoogleSansFlex.ttf` via `CTFontManagerRegisterFontsForURL(..., kCTFontManagerScopeProcess = 1)` before querying `text_system()`. Keep `add_fonts()` fallback for Linux/Windows. Cache `tnum` `FontFeatures` in a `LazyLock`. |
| **Dynamic OkLab Accents** | Raw `AccentSeed.rgb` becomes unreadable on dark/pale artwork or High Contrast. | Clamp lightness against the effective floating surface (`>= 3.0:1` Standard, `>= 4.5:1` High Contrast) and select `on_play` (`>= 4.5:1` against `accent.play`). Unit-test extreme dark (`#121014`) and pale (`#FFF3A0`) seeds across all 6 `mode × contrast` pairs. |
| **Tokio ↔ GPUI Isolation** | Subscribing root views to playhead ticks re-renders the whole app at 4 Hz; blocking GPUI's foreground thread or dropping `Runtime` before `PlaybackCoordinator` hangs/crashes `libmpv`. | Own a 2-worker Tokio `Runtime` in `DesktopHost` (`Global`), shut down & drop `PlaybackCoordinator` *before* `Runtime` in `Drop`, dispatch commands via `spawn_command`, and bind 5 leaf `ScopedStore<T>` entities (`home`, `library`, `player`, `queue`, `playhead`) to independent `watch` channels. Propagate `MpvPlaybackBackend::new` errors in prod (`NullBackend` strictly headless/test-only). |
| **GPU Texture Cleanup** | Dropping decoded artwork images without releasing Metal/OpenGL textures leaks GPU memory. | Call `window.drop_image(img)` whenever artwork cache entries or views evict/replace decoded `RenderImage`s. |

## 3. Mandatory Live Visual Verification Before Opening a PR

Never rely solely on headless tests or a static screenshot over a white background. Before declaring any desktop UI PR ready:

1. Build inside `nix develop --profile .nix/dev` and confirm `otool -l target/debug/vehicoule-desktop | grep -A5 LC_BUILD_VERSION` shows `sdk 27.0`.
2. Launch `vehicoule-desktop` live over a **non-white / colorful backdrop** and verify:
   - **Traffic lights & corners**: modern macOS 27 traffic lights aligned concentrically with the window corner and floating container (`radius 16`, `10 px` margin).
   - **Window dragging**: dragging the empty top strip of both the sidebar and floating container smoothly moves the window.
   - **Frosted glass**: subtle backdrop color bleeds through Light and Dark modes without greying/muddying the sidebar; Black OLED and High Contrast switch cleanly to opaque.
   - **Typography**: `400 / 500 / 600 / 700` Google Sans Flex weights are visibly distinct and `tnum` timestamps align cleanly.
3. Run all Nix local gates (`cargo fmt --check`, `cargo check --workspace`, `cargo check --workspace --release`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `shellcheck android/build-rust-ffi.sh`, Android unit tests + debug APK) and the 3-axis `code-review` skill.
