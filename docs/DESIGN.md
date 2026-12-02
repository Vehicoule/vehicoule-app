# Vehicoule · Design Language

Vehicoule uses a **Neutral Expressive** visual identity (inspired by modern Google apps such as Gemini: calm neutral surfaces, crisp expressive typography, surgical dynamic artwork accents, and layered floating chrome) shared across **Desktop (GPUI custom tokens)** and **Android (Neutral Expressive palette + curated Material 3 Expressive components & motion)**.

## 1. Shared Brand & Visual Identity

- **Typography**: **Google Sans Flex** on both platforms, with a small, crisp scale (Display / Title / Section / Body / Label / Caption), proper optical sizing, and tabular numerals (`tnum`) for durations and timestamps.
- **Neutral Expressive Color & Dynamic Accent**:
  - **Calm, near-neutral surfaces** (dark, light, and pure black OLED) with minimal surface chroma so content never looks muddy and feels at home on macOS, Windows, Linux, and Android alike. Never wash dark Album or Queue lists in muddy colored gradients.
  - **Surgical dynamic accent** computed once in `vehicoule-core` (OkLab on a downscaled thumbnail, falling back to the Vehicoule brand seed on low-chroma art; Android also supports Wallpaper / fixed Brand seed). Accent lives strictly in primary Play/Pause, progress bar/ring, subtle active indicator, and a tightly restrained header glow — never painting whole backgrounds, universe switchers, or generic controls.
  - Modes: System / Light / Dark / Black (OLED). Contrast: Standard / High (WCAG AA 4.5:1 text, 3:1 icons).
- **Floating Chrome & Surface/Blur Tokens**:
  - Define 3 semantic surface tokens (`chrome`, `floating`, `scrim`) with consistent opacity, hairline `1px` border, and optional blur radius, plus a clean opaque/high-contrast fallback on every platform:
    - **Desktop (GPUI)**: native `WindowBackgroundAppearance::Blurred` as the macOS window backdrop, with shared semi-translucent `floating`/`chrome` tokens on Windows & Linux and opaque fallback in Black OLED / High Contrast.
    - **Android (Compose)**: native progressive `Modifier.blur(BlurRadiusSpec.verticalGradient(...))` for soft list-edge fades and artwork halos; backdrop glass blur (e.g. `Haze`) on floating dock/bars with clean fallback for API < 31 and High Contrast / reduced transparency.
  - Never put unreadable text or clutter directly over content artwork; keep imagery sharp and clean. No SaaS promo banners (e.g., full-width pastel-gradient "Your pick" hero cards) and no heavy dashboard-style progress cards.
- **Artwork Shapes (Semantic)**:
  - Albums: rounded square (`radius 12–16`).
  - Artists: circle.
  - User playlists / app mixes: distinct subtle treatment (curated M3E shapes on Android; clean badges/frames on Desktop).
  - Tracks: rows only, with compact rounded thumbnails (`radius 6–8`).
  - Video posters / book covers: `2:3` aspect ratio (`radius 12–16`); video thumbnails `16:9`.
- **Spacing Scale**: `4 · 6 · 8 · 12 · 16 · 20 · 24 · 32 · 48`. Spacing inside a group is always smaller than spacing between groups.

## 2. Platform Expression

### Android — Jetpack Compose (Neutral Expressive + Curated M3 Expressive)
- Neutral Expressive surfaces & palette paired with a **focused, tasteful set of M3E components and motion** (`MotionScheme.expressive()`): floating bottom toolbar/dock, smooth Play/Pause shape morph, fluid bottom sheets for Up Next & Lyrics, subtle expressive shapes on mixes/playlists, tonal active indicators, and tactile feedback — without loud multi-color blocks or oversized typography.
- Strictly enforce **≥ 48 dp touch targets** on every interactive control.
- Avoid stacking competing custom primitives alongside M3 components; one implementation per concept.

### Desktop — GPUI (Neutral Expressive over `gpui-kit`)
- **One theme source of truth**: configure `gpui_kit::component::Theme` (`cx.theme()`) neutrally on theme/contrast mode changes (never injecting dynamic OkLab accents, and keeping `colors.background` translucent on macOS `Blurred` at `~0.72–0.78` Light / `~0.62–0.68` Dark for soft frosted glass, `1.0` opaque in Black OLED / High Contrast). Keep Vehicoule's own theme global minimal (floating container surface + 4 WCAG-clamped surgical OkLab `AccentTokens` + `on_play`) — **no parallel theme engine and no mobile bloat**.
- **Unified backdrop + full-height floating containers**:
  - The blurred window backdrop carries the borderless left sidebar (`~196 px` expanded ↔ `~56–60 px` icon rail; traffic lights + drag region at top-left, neutral `Music ▾` universe dropdown, `Home / Explore / Library`, optional collapsible `Playlists`, bottom-anchored `Downloads` and `Settings`).
  - **No separate full-width top titlebar strip above the containers**: both floating containers (`radius 16`, uniform `8–10 px` outer window margin, `1px` subtle hairline border) span the full window height. Empty regions in the top `44 px` of the sidebar, center header, and right panel act as native window drag areas (`WindowControlArea::Drag`).
  - **Center workspace container**: sticky top header inside the container holds `← →` navigation + unified search (`⌘F`). Library overview uses compact 2×2 shortcut tiles (*Liked tracks*, *Offline & local*, *Top 50*, *History*), *Playlists* (`+` create), *Albums*, and *Artists*.
  - **Right full-height collapsible Player container** (zero bottom player bar, zero cramped titlebar mini-pill, zero duplicate panel toggle icons):
    - **Expanded (`~300–320 px`)**: `Player | Queue | Lyrics` tabs + focus expand (`⤢`) + collapse (`>`), with balanced vertical rhythm.
    - **Collapsed (`~64 px` vertical Player rail)**: expand (`<`), mini artwork with progress ring, vertical title/artist, compact `Prev / Play / Next`, Like, Lyrics, and Volume button with vertical popover slider — keeping 100% of playback controls 1 click away.
    - **Hidden (`0 px`)**: optional when idle, on narrow windows (`< 840 px`), or in Video (M4) / Books (M5).
- Crisp desktop density, clear hover states, right-click context menus, first-class keyboard shortcuts (`⌘F`, space, arrows, `⌘,`).

## 3. Craft & Discipline Rules

1. **Incremental visual sign-off**: build UI in small slices (**Plumbing** → **Shell & Player** → **1–2 screens at a time**, ~300–600 LoC per PR) and get explicit visual sign-off on each slice before starting the next. Never generate procedural fake-artwork circles/shapes; preview with real local media or signed plugin data.
2. **No duplicated screens**: Explore and Library reuse the exact same Album / Artist / Playlist detail view.
3. **Destructive actions**: reversible actions offer Undo; irreversible actions require confirmation; never silently wipe user data.
4. **States**: every screen handles loading (skeletons), empty, offline, and error states with one shared component per state.
5. **Animations**: purposeful, fast, never recomposing root trees on every frame; pause decorative animations when paused or window-minimized.
