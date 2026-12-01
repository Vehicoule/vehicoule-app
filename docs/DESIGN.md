# Vehicoule · Design Language

Vehicoule uses a **Neutral Expressive** visual identity (inspired by modern Google apps such as Gemini: calm neutral surfaces, crisp expressive typography, surgical dynamic artwork accents, and layered floating chrome) shared across **Desktop (GPUI custom tokens)** and **Android (Neutral Expressive palette + curated Material 3 Expressive components & motion)**.

## 1. Shared Brand & Visual Identity

- **Typography**: **Google Sans Flex** on both platforms, with a small, crisp scale (Display / Title / Section / Body / Label / Caption), proper optical sizing, and tabular numerals (`tnum`) for durations and timestamps.
- **Neutral Expressive Color & Dynamic Accent**:
  - **Calm, near-neutral surfaces** (dark, light, and pure black OLED) with minimal surface chroma so content never looks muddy and feels at home on macOS, Windows, Linux, and Android alike.
  - **Surgical dynamic accent** computed once in `vehicoule-core` (OkLab on a downscaled thumbnail, falling back to the Vehicoule brand seed on low-chroma art; Android also supports Wallpaper / fixed Brand seed). Accent lives in a subtle atmospheric halo (Player / Album header), primary Play/Pause, active nav indicator, and progress bar — never painting whole backgrounds.
  - Modes: System / Light / Dark / Black (OLED). Contrast: Standard / High (WCAG AA 4.5:1 text, 3:1 icons).
- **Floating Chrome & Surface/Blur Tokens**:
  - Define 3 semantic surface tokens (`chrome`, `floating`, `scrim`) with consistent opacity, hairline `1px` border, and optional blur radius, plus a clean opaque/high-contrast fallback on every platform:
    - **Desktop (GPUI)**: shared semi-translucent `floating`/`chrome` tokens for Windows & Linux; evaluate native `WindowBackgroundAppearance::Blurred` vs. custom neutral translucent surfaces on macOS during M2 visual sign-off.
    - **Android (Compose)**: native progressive `Modifier.blur(BlurRadiusSpec.verticalGradient(...))` for soft list-edge fades and artwork halos; backdrop glass blur (e.g. `Haze`) on floating dock/bars with clean fallback for API < 31 and High Contrast / reduced transparency.
  - Never put unreadable text or clutter directly over content artwork; keep imagery sharp and clean.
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

### Desktop — GPUI (Custom Neutral Expressive Tokens)
- Custom lightweight `ThemeTokens` struct mirroring the exact semantic surface, blur/translucency, accent, spacing, radius, and typography roles above — **no mobile bloat**.
- Native integrated titlebar (`TitlebarOptions`, native traffic lights on macOS), crisp desktop density, clear hover states, right-click context menus, first-class keyboard shortcuts (`⌘F`, space, arrows, `⌘,`).
- Fluid 3-zone layout (compact rail/sidebar · main canvas · floating player bar + expandable queue & lyrics drawer).

## 3. Craft & Discipline Rules

1. **Visual sign-off gate**: build the token layer + 3 reference screens (**Home**, **Album Detail**, **Player**) and validate them visually with the user before building other screens.
2. **No duplicated screens**: Explore and Library reuse the exact same Album / Artist / Playlist detail view.
3. **Destructive actions**: reversible actions offer Undo; irreversible actions require confirmation; never silently wipe user data.
4. **States**: every screen handles loading (skeletons), empty, offline, and error states with one shared component per state.
5. **Animations**: purposeful, fast, never recomposing root trees on every frame; pause decorative animations when paused or window-minimized.
