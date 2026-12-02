---
name: exact-craft
description: "Vehicoule Expo Exact engineering & UI craft guide. Read before creating or modifying Exact Contract UI, Rust DataSource bridges, or macOS/Android/Linux/Windows Exact hosts so you preserve native macOS 27 blur/titlebar chrome, Android Material 3 ergonomics, M1 Rust core seams, and clean architecture without bloat."
---

# Vehicoule Expo Exact Craft

Read this alongside `AGENTS.md`, `docs/PLAN.md`, `docs/DESIGN.md`, and `docs/NOTES.md` before writing or editing any Exact UI (`Contract`) or Rust `DataSource` bridge code.

## 1. Architecture & Anti-Bloat Discipline

Vehicoule's UI is a **thin declarative `Contract` presentation layer** backed directly by our **Rust M1 engine** (`vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-playback-desktop`, and Media3 `VehicouleDataSource` on Android) through `exact_runner::DataSource` — **zero JavaScript / zero Hermes in native builds**.

1. **Structural simplicity over artificial LoC golfing**: keep files readable, idiomatic, and cleanly structured. Never compress code into unreadable shorthand just to hit a line count, and never build parallel theme/widget engines next to Exact's built-in platform controls and `forma` tokens.
2. **Pinned Exact checkout**: `expo/exact` is pre-1.0 with daily upstream changes. Always build against a pinned checkout/commit (`../exact`), never vendor its 20k-file tree into `vehicoule-app`.
3. **One canonical primitive per UI concept**: reuse a single shared `Contract` component for track rows, section headers, album/artist cards, empty/loading/error states, and `mmss` / byte formatters. Explore and Library share the exact same Album / Artist / Playlist detail views.
4. **Zero throwaway scaffolding**: never write procedural fake-artwork generators or multi-hundred-line diagnostic screens; preview with real local audio/artwork or signed plugin data from `vehicoule-core`.
5. **Fast local loop, full gates once per PR**:
   - During active UI iteration, use fast targeted builds (`bun host/apple/build.mjs ...`, live reload, or Exact's agent driver `tree`/`screenshot`/`tap`/`type`).
   - Run full workspace `--release`, `clippy -D warnings`, `cargo test --workspace`, `shellcheck`, Android tests, and the 3-axis `code-review` once when the slice is visually signed off and ready to open a PR.

## 2. Verified `expo/exact` Technical Invariants

Every item below was verified directly in `expo/exact` source code and live macOS 27 / Android ARM64 builds:

| Area | Pitfall | Required Pattern |
|---|---|---|
| **macOS Borderless Titlebar** | Without `display_override`, AppKit renders a separate grey title bar above the shell. | Set `"display_override": ["window-controls-overlay"]` in `app.json` (`host/apple` inserts `.fullSizeContentView` + `titlebarAppearsTransparent = true` and exposes `env(titlebar-area-*)`). |
| **macOS Behind-Window Blur vs Liquid Glass** | In `MaterialMac.swift`, `"ultra-thin"` and `"glass"` use `.withinWindow` (blurs children inside the window, not the desktop behind it). | Use `backgroundMaterial="sidebar"` on the root shell row for real macOS `.behindWindow` frosted glass (`NSVisualEffectView(.sidebar)`), and use `"glass"` / `"glass-clear"` (`NSGlassEffectView`) + `-exact-glass-tint` for elevated Liquid Glass chrome/popovers over content. |
| **Floating Container Margins & Contrast** | `height="100%"` on children inside a padded flex row overflows the bottom padding; `-exact-background` can blend softly into `.sidebar` blur. | Use `height="100vh" box-sizing="border-box" align-items="stretch" padding=10 gap=10` on the root row, `box-sizing="border-box"` + `min-width=0` on children, and crisp `#FFFFFF` (Light) / `#18191D` (Dark) / `#0B0C0E` (Black OLED) on floating containers with a `1px` hairline border. |
| **Contract Syntax Gotchas** | Quoting numeric CSS values fails lowerer (`[lower-attr-value]`). | Write numeric attributes unquoted: `font-weight=600`, `font-size=14`, `border-radius=16`, `padding=12`. Use `font-variant-numeric="tabular-nums"` for durations and timestamps. |
| **Rust `DataSource` & `rusqlite` Seam** | `exact` links `rusqlite 0.41.1` (`libsqlite3-sys 0.39.1`), which conflicts if `vehicoule-core` pins an older `rusqlite`. Bake scripts invoke `DataSource` at compile time. | Keep workspace `rusqlite` aligned (`0.41.1`). Implement `DataSource` on a lightweight handle backed by a lazy `OnceLock` engine (`Tokio` runtime + `LibraryStore` + `PluginRuntime` + `PlaybackCoordinator` + `MpvPlaybackBackend` / Android Media3 bridge). Never open audio devices in `Default::default()`. |
| **4 Hz Decoupled Playhead** | Pulling full library snapshots on every tick causes unnecessary churn. | Keep playhead in its own tiny `Playhead` shape polled only while playing (`task playheadClock when playhead.playing` → `every(250, bumpTick)` reading `PlaybackCoordinator::playhead_watch()` in microseconds). |
| **Nix Toolchain Shim** | `exact` invokes `cargo +<pinned>` and `rustup target list`. | Inside `nix develop --profile .nix/dev`, provide a lightweight PATH shim forwarding `cargo +<pin>` / `rustc +<pin>` to Nix's pinned Rust toolchain without installing global `rustup`. Keep `pkgs.apple-sdk_27` in `flake.nix` `buildInputs` and `pkgs.bun` in `packages`. |
| **Android Material 3 & Mini-Player** | Hand-rolling raw bars breaks Android system insets, Monet colors, and predictive back. | Use `routes` + `header` (M3 TopAppBar) + `row role="tablist"` (M3 NavigationBar with Monet `Palette.kt`) + `navigationTabAccessory="mini-player"` for the floating mini-player, `buttonStyle="filled"\|"tinted"\|"bordered"\|"glass"`, `role="radiogroup"` segmented buttons, native `EditText` (`input`), and cross-platform `symbol:<role>` / `app.forma` icon tokens. Enforce `>= 48 dp` touch targets. |

## 3. Mandatory Live Visual Verification

Before opening any UI PR:
1. Launch the built app live on macOS (over a non-white wallpaper) and/or the Android emulator (`vehicoule_api37`) — or run Exact's agent driver (`tree` + `screenshot`).
2. Verify:
   - macOS: zero titlebar strip, modern SDK 27 traffic lights, `.behindWindow` frosted glass visible on the sidebar, uniform `10 px` outer margins on floating containers, crisp Light/Dark/OLED contrast, working drag, and `tabular-nums` timestamps.
   - Android: clean Material 3 TopAppBar / NavigationBar / Monet palette / floating mini-player / edge-to-edge insets, zero text truncation or clipped touch targets.
   - Real M1 wiring: real SQLite FTS5 search, real `libmpv` / Media3 playback, and live 4 Hz playhead ticks without blocking UI interactions.
