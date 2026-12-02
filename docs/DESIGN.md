# Vehicoule · Design Language

Vehicoule uses a **Native-First Neutral Expressive** visual identity: calm neutral surfaces, crisp platform-native chrome, expressive typography, and surgical dynamic artwork accents — shared across **Desktop (Expo Exact: native macOS 27 AppKit & Liquid Glass, Wayland, DX11)** and **Android (Expo Exact Material 3 `RenderNode`, or Jetpack Compose fallback)**.

Core principle (aligned with Expo Exact's *"write the semantics, ship the platform"*): **let each platform draw its own native controls and materials; never hand-roll a generic web dashboard inside a native shell.**

## 1. Shared Brand & Visual Identity

- **Typography**: platform-native UI typography (**SF Pro** with optical sizing on macOS/iOS; system / **Google Sans Flex** on Android, Linux, and Windows), crisp clear hierarchy (Large Title / Section / Body / Subhead / Caption), and tabular numerals (`font-variant-numeric="tabular-nums"`) for all durations and timestamps.
- **Neutral Expressive Color & Surgical Dynamic Accent**:
  - **Calm, near-neutral surfaces** (Light, Dark, and pure Black OLED) with minimal surface chroma so content never looks muddy. Never wash dark Album or Queue lists in colored gradients.
  - **Surgical dynamic accent** computed once in `vehicoule-core` (OkLab on a downscaled thumbnail, falling back to `#5B7CFA` on low-chroma art; Android also supports Wallpaper / fixed Brand seed), WCAG-clamped to `>= 3.0:1` (Standard) / `>= 4.5:1` (High Contrast) against both Light and Dark/OLED surfaces (`light-dark(#LIGHT, #DARK)`), with `on_play` guaranteed `>= 4.5:1` (preferring crisp `#FFFFFF` ink on Light).
  - Accent lives **strictly** in primary Play/Pause, active progress track, and subtle active-track emphasis — never painting whole backgrounds, universe switchers, sidebar cards, or generic controls.
  - Modes: `System` / `Light` / `Dark` / `Black (OLED)`. Contrast: `Standard` / `High` (system `when contrast=more:` + explicit high-contrast option).
- **Clean Imagery & Content First**:
  - Never put unreadable text or clutter directly over content artwork; keep imagery sharp and clean. No SaaS promo banners and no heavy dashboard-style stat cards.
- **Artwork Shapes (Semantic)**:
  - Albums: rounded square (`radius 10–14`).
  - Artists: circle.
  - User playlists / app mixes: clean rounded square (`radius 10–12`) with distinct subtle treatment.
  - Tracks: compact rounded thumbnails (`radius 6–8`) inside clean rows.
  - Video posters / book covers: `2:3` aspect ratio (`radius 10–14`); video thumbnails `16:9`.
- **Spacing Scale**: `4 · 6 · 8 · 12 · 16 · 20 · 24 · 32`. Spacing inside a group is always smaller than spacing between groups.

## 2. Platform Expression

### Desktop — Expo Exact (Native macOS 27 AppKit / Liquid Glass, Wayland, DX11)
- **Single theme source (`app.forma` + platform roles)**: rely on Exact's native platform controls and semantic roles (`-exact-label`, `-exact-secondary-label`, `-exact-separator`, `light-dark(...)`) plus our minimal `app.forma` axes (`dark-style = dim | black under scheme=dark`, `when contrast=more:`). **No parallel CSS widget kit and no outer grey frame around floating cards.**
- **Edge-to-Edge Native Split Layout (Option B)**:
  - **Left Sidebar (`~200–220 px`, collapsible)**:
    - Edge-to-edge `.sidebar` frosted glass (`NSVisualEffectView(.sidebar)` via `backgroundMaterial="sidebar"` / `navigationSplit`), flush with the left, top, and bottom window edges — zero outer grey border.
    - Native macOS 27 traffic lights integrated cleanly at the top (`window-controls-overlay` or native split sidebar), compact native segmented universe switcher (`Music | Video` via `role="radiogroup"`), clean navigation sections (*Home*, *Explore*, *Library*, *Playlists*, *Downloads*) with native SF Symbols (`symbol:sf/...` on Apple, role symbols elsewhere).
    - **Native translucent selection highlight** (subtle tinted pill over `.sidebar` blur — never an opaque white card or thick colored vertical bar).
    - **Settings opens in a native macOS Settings window (`⌘,`)** via `link href="/settings" aria-keyshortcuts="Meta+,"` (not a main-window tab with a search bar stuck on top).
  - **Center Content Canvas (`flex=1`, edge-to-edge)**:
    - Crisp full-bleed surface (`#FFFFFF` Light / `#18191D` Dark / `#0B0C0E` Black OLED) separated from the sidebar by a subtle `1px` hairline divider (`-exact-separator`).
    - Topped by a clean **native macOS 27 toolbar / `header`**: bold route title (`aria-level=1`), native pill **`input type="search"`** only on browsable screens (never auto-focused with a permanent blue focus ring on launch), and **`buttonStyle="glass"`** Liquid Glass toolbar actions (e.g., inspector toggle, sort/filter).
    - Scrollable `list` / grids cleanly clear the header with proper top/bottom insets so the first row is never clipped under the header and the last row clears the floating mini-player when collapsed.
  - **Right Edge-to-Edge Integrated Player Inspector (`~300–320 px`, collapsible — zero dead white void)**:
    - Flush with the top, right, and bottom edges of the window, separated from the center canvas by a `1px` hairline divider (no `10 px` floating margin).
    - **Upper Deck (Now Playing — compact & balanced)**: square rounded artwork (`radius=12`), track title + artist + Like button, interactive seek slider + 4 Hz `tabular-nums` timestamps, transport controls (`Prev`, surgical accent `Play/Pause`, `Next`), and compact Volume slider.
    - **Lower Deck (Immediately populated — never empty white space)**: native segmented control (`Up Next` | `Lyrics`) filling the remaining vertical height directly below the transport controls with the live clickable Queue or synced/plain Lyrics.
    - **Collapsed Inspector → Floating Liquid Glass Mini-Player**: when the right inspector is collapsed (`0 px`, or on narrow windows `< 900 px` / Video M4 / Books M5), the center canvas takes full width and a sleek **floating Liquid Glass mini-player capsule (`backgroundMaterial="glass"`)** anchors at the bottom over scrolling content (compact artwork, title/artist, `Prev / Play-Pause / Next`, thin progress track, and an expand button to re-open the right inspector).
- **Zero-network artwork via `app:/cache/`**: `vehicoule-core::ArtworkCache` writes cached artwork files into Exact's `app:/cache/artwork/` directory so `<image src="app:/cache/artwork/...">` decodes natively via ImageIO without UI networking and without base64 blobs in RAM/JSON.
- Crisp desktop density, subtle hover states, right-click context menus, and first-class keyboard shortcuts (`⌘F`, Space, Arrows, `⌘,`, `⌘I` toggle inspector).

### Android — Material 3 (Expo Exact `RenderNode` primary; Jetpack Compose fallback)
- Neutral Expressive surfaces & Monet dynamic palette (`Palette.kt`) paired with platform-native Android ergonomics (`routes` + `header` M3 TopAppBar, `row role="tablist"` M3 NavigationBar, floating mini-player above the tab bar, `filled`/`tinted`/`bordered` buttons, segmented `radiogroup`, native `EditText`, spring shared-element transitions).
- Strictly enforce **≥ 48 dp touch targets** on every interactive control.
- Avoid stacking competing custom primitives alongside M3 components; one implementation per concept.

## 3. Craft & Discipline Rules

1. **Visual sign-off before plumbing breadth**: build UI in focused visual slices (**Native Shell, Inspector & Liquid Glass Mini-Player** → **1–2 screens at a time**) and get explicit user visual sign-off on real macOS Light & Dark screenshots before expanding. Never generate procedural fake-artwork shapes; preview with real local media or signed plugin data.
2. **Native controls first (zero CSS widget slop)**: never hand-roll `appearance="none"` segmented controls, search inputs, white sidebar pills, or fake Settings tabs when Exact provides native platform equivalents.
3. **No duplicated screens**: Explore and Library reuse the exact same Album / Artist / Playlist detail view.
4. **Destructive actions**: reversible actions offer Undo; irreversible actions require confirmation; never silently wipe user data.
5. **States**: every screen handles loading (skeletons), empty, offline, and error states with one shared component per state.
6. **Animations**: purposeful, fast, never recomposing root trees on every frame; pause decorative animations when paused or window-minimized.
