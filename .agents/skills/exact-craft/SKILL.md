---
name: exact-craft
description: "Vehicoule Expo Exact engineering & UI craft guide. Read before creating or modifying Exact Contract UI, Rust DataSource bridges, or macOS/Android/Linux/Windows Exact hosts so you build authentic native macOS 27 AppKit/Liquid Glass and Android Material 3 apps backed by our M1 Rust core without webapp CSS slop."
---

# Vehicoule Expo Exact Craft

Read this alongside `AGENTS.md`, `docs/PLAN.md`, `docs/DESIGN.md`, and `docs/NOTES.md` before writing or editing any Exact UI (`Contract`), `app.forma`, or Rust `DataSource` bridge code.

Before designing a new screen or control, inspect Exact's own references in `../exact`:
- `../exact/docs/start-here.md` (primary agent guide)
- `../exact/apps/ui-gallery/app.contract` (native macOS 27 `navigationSplit` sidebar + SF Symbols `symbol:sf/...` + `header`)
- `../exact/apps/shelf/app.contract` ("write the semantics, ship the platform" — `header`, `input type="search"`, `role="tablist"`, `list`, native buttons)
- `../exact/docs/recipes/{settings-window,mini-player,list-rows,forma}.md`
- `bun ../exact/scripts/exact.mjs contract vocab <name>` (fast single-symbol lookup — never read `contract-grammar.md` front-to-back)

## 1. Golden Rule: Native Platform Controls First (Zero Webapp Slop)

Vehicoule's UI is a **thin declarative `Contract` presentation layer** backed directly by our **Rust M1 engine** (`vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-plugin-gateway`, `vehicoule-playback-desktop`, and Media3 `VehicouleDataSource` on Android) through `exact_runner::DataSource` — **zero JavaScript / zero Hermes in native builds**.

**Never fight Exact by hand-rolling CSS boxes and `appearance="none"` widgets when Exact projects real native controls:**

| Anti-Pattern (REJECTED — Webapp Slop) | Required Native Exact Pattern |
|---|---|
| Muddy grey `10 px` outer frame wrapping floating white cards | **Edge-to-edge native split layout**: flush `.sidebar` frosted glass on the left, full-bleed center canvas, and flush integrated right inspector separated by crisp `1px` `-exact-separator` hairlines. |
| Opaque white pill + thick colored left vertical bar in the sidebar | **Native translucent macOS sidebar selection** (subtle tinted selection over `.sidebar` blur) + SF Symbols (`symbol:sf/...` on Apple, role symbols elsewhere). |
| Rectangular `<input>` with a permanent blue focus ring (even on Settings) | Native pill **`input type="search"`** placed inside the route's **`header`** toolbar (only on browsable views, never auto-focused on launch). |
| Hand-rolled `row` + `button appearance="none"` segmented tabs (`Music\|Video`, `System\|Light\|Dark`) | Native **`role="radiogroup"`** / **`role="tablist"`** (`NSSegmentedControl` on macOS, M3 segmented buttons on Android). |
| Settings rendered as a main-window tab under the search bar | Native macOS **Settings window (`⌘,`)** via `link href="/settings" aria-keyshortcuts="Meta+,"` (`../exact/docs/recipes/settings-window.md`). |
| Right player rail with 40% dead white void between title and seek bar | **Option B Integrated Inspector**: compact Now Playing upper deck (artwork + title/artist/like + seek + transport + volume) + **immediately filled lower deck** (`Up Next` queue \| `Lyrics` via native segmented toggle). When collapsed → **floating Liquid Glass mini-player capsule (`backgroundMaterial="glass"`)** at the bottom over scrolling content. |
| Stuffing 100 `data:image/...;base64,...` strings into JSON snapshots (bloating RAM to ~90 MB) | Write cached artwork via `vehicoule-core::ArtworkCache` into Exact's **`app:/cache/artwork/`** directory and render `<image src="app:/cache/artwork/...">` (ImageIO decodes straight from disk, zero UI networking, ~35–50 MB RAM). |
| `syncingTransport` magic-delay timers | Clean snapshot-driven state & `PlayheadData` decoupled at 4 Hz only while actively playing. |

## 2. Architecture & Anti-Bloat Discipline

1. **Workspace split for Linux CI**: keep pure Rust desktop host orchestration in `desktop/` (`vehicoule-desktop`, root Cargo workspace member tested in Linux CI without `../exact`), and place the Expo Exact app in `desktop/app/` (excluded from the root workspace, pinned to `../exact` commit `11d1dd287352d7efd422e6569af4fef314a0fadf`).
2. **One canonical primitive per UI concept**: one track row component, one section header, one album/artist card, one empty/loading/error state, one `mm:ss` / byte formatter. Explore and Library share the exact same Album / Artist / Playlist detail views.
3. **Zero throwaway scaffolding**: never write procedural fake-artwork generators or diagnostic bloat; preview with real local audio/artwork or signed plugin data from `../vehicoule-plugins/catalog/`.
4. **Fast local loop, full gates once per PR**:
   - During visual iteration, use fast targeted builds (`./desktop/scripts/exact-mac.sh build` / `run` / `agent`) and inspect real macOS Light & Dark screenshots over a non-white wallpaper before plumbing more screens.
   - Run full workspace `--release`, `clippy -D warnings`, `cargo test --workspace`, `shellcheck`, Android tests, and 3-axis `code-review` once the visual slice is signed off.

## 3. Verified `expo/exact` Technical Invariants

Every item below was verified directly in `../exact` (`11d1dd28`) and live macOS 27 / Android ARM64 builds:

| Area | Pitfall | Required Pattern |
|---|---|---|
| **macOS Window Chrome & Blur** | Without `display_override` (or native split chrome), AppKit draws a legacy grey titlebar; `"ultra-thin"` / `"glass"` use `.withinWindow`. | Use `"display_override": ["window-controls-overlay"]` in `app.json` (or `navigationSplit`), `backgroundMaterial="sidebar"` for real `.behindWindow` `NSVisualEffectView(.sidebar)` blur on the sidebar, and `backgroundMaterial="glass"` / `buttonStyle="glass"` (`NSGlassEffectView` Liquid Glass) for floating mini-player capsules and elevated toolbar pills. |
| **Container Layout Defaults** | `nav`, `main`, `aside`, and `box` default to `display: block`; `<button>` centers text by default; scroll headers clip top rows without proper insets. | Add `display="flex" flex-direction="column"` explicitly when using flex alignment; put `text-align="left" align-items="flex-start"` on row labels inside clickable buttons; give `list`/`scroll` clean top/bottom clearance so rows never clip under toolbars or behind the collapsed Liquid Glass mini-player. |
| **Contract Compiler Rules** | Non-root `persist`, quoted numbers, dynamic `t(var)`, `attr: val` in `style`, or `color` on `buttonStyle="plain"` children fail compilation. | Keep the root component **first** in `app.contract`; write numeric attributes unquoted (`font-weight=600`, `border-radius=12`); write borders as `border-width=1 border-color="..."`; pass **literal keys only** to `t("key")` (dispatching from typed Rust error codes in a Contract helper `fn`); use `font-variant-numeric="tabular-nums"` for timestamps. |
| **`app.forma` & Dynamic Accents** | `contrast` is a reserved system trait; `under scheme=dark` needs `color-scheme="dark"`. | Use `when contrast=more:` for high contrast, space-separated multi-axis guards (`when a=1 b=2:`), and emit WCAG-clamped **`light-dark(#LIGHT, #DARK)`** pairs directly from `vehicoule-core` so Light/Dark switches instantly without polling. |
| **Artwork (`app:/cache/`)** | `RasterInput.swift` refuses `file://`, §4 forbids `https://` in `<image>`, and base64 lists bloat memory. | Store cached artwork in Exact's `app:/cache/artwork/` dir and bind `<image src="app:/cache/artwork/<hash>.jpg">`. |
| **Rust `DataSource` & Bake Safety** | Exact's `bake` instantiates `DataSource::default()` at compile time; `rusqlite` must stay aligned (`0.41.1`). | Back `DataSource` with a lazy `OnceLock` engine (`Tokio` + `LibraryStore` + `PluginRuntime` + `PluginRuntimeGateway` + `PlaybackCoordinator` + `MpvPlaybackBackend`). Never open audio devices, SQLite, or threads inside `Default::default()`. |
| **Nix SDK 27 Shim** | `exact` invokes `cargo +<pin>`, `rustup`, `swift`, and `xcrun`. | Inside `nix develop --profile .nix/dev`, generate ephemeral PATH shims under `desktop/app/.exact/nix-shim/` forwarding `cargo`/`rustc`/`rustup` to Nix's pinned Rust `1.100.0` and `swift`/`xcrun` to `/Applications/Xcode.app/Contents/Developer`. Verify `otool -l <bin> \| grep -A5 LC_BUILD_VERSION` reports `sdk 27.x / minos 14.0`. |
| **Android Material 3** | Hand-rolling bars breaks insets, Monet, and predictive back. | Use `routes` + `header` (M3 TopAppBar) + `row role="tablist"` (M3 NavigationBar with Monet `Palette.kt`) + floating mini-player directly above the tablist, `buttonStyle="filled"\|"tinted"\|"bordered"`, `role="radiogroup"`, native `EditText`, and `>= 48 dp` touch targets. |

## 4. Mandatory Live Visual Verification

Before opening any UI PR:
1. Build and launch the real `.app` live on macOS over a **non-white wallpaper** (and capture via `exact.mjs agent macos --chrome platform --size 1240x780` + live window screenshots in **Light**, **Dark**, **Black OLED**, **Expanded Inspector**, **Collapsed Liquid Glass Mini-Player**, and **Native `⌘,` Settings Window**).
2. Inspect every screenshot with `read_file` and verify:
   - Zero outer grey frame / zero floating card boxes; crisp edge-to-edge macOS 27 split layout.
   - Real `.behindWindow` frosted glass on the sidebar with native translucent selection (no opaque white pill / no vertical accent bar).
   - Native search pill (no permanent blue focus ring on launch), clean Liquid Glass pills (`buttonStyle="glass"` / `backgroundMaterial="glass"`), zero clipped top rows.
   - Zero dead white void in the right inspector (Now Playing upper deck + live Up Next/Lyrics lower deck), and smooth collapse to the floating Liquid Glass mini-player capsule.
   - Resident `phys_footprint` stays lean (`< 55 MB` target with real artwork via `app:/cache/`), `otool -l` confirms `sdk 27.x / minos 14.0`, and real `vehicoule-core` FTS5 + `libmpv 0.42` + 4 Hz playhead work live.
3. Get explicit user visual sign-off before opening/merging the PR or starting the next slice.
