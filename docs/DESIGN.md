# Vehicoule · Design Language

Vehicoule uses **one coherent visual identity** across **Android (curated Material 3 Expressive)** and **Desktop (GPUI custom tokens)** — sharing the same palette philosophy, typography family, artwork semantics, spacing rhythm, and modern floating chrome without forcing mobile widgets onto desktop.

## 1. Shared Brand & Visual Identity

- **Typography**: **Google Sans Flex** on both platforms, with a small, crisp scale (Display / Title / Section / Body / Label / Caption) and proper optical sizing.
- **Color & Dynamic Palette**:
  - Neutral dark/light/OLED surfaces (very low surface chroma so the page never turns muddy).
  - Accent color derived from **Playing artwork** (default, debounced on track change, low-chroma art falls back to the Vehicoule brand seed), **Wallpaper** (Android 12+), or fixed **Brand seed**.
  - Modes: System / Light / Dark / Black (OLED). Contrast: Standard / High (WCAG AA 4.5:1 text, 3:1 icons).
- **Floating & Translucent Chrome**:
  - Modern layered feel: floating player bar / pill toolbars and subtle frosted/blurred glass where the platform supports it natively (macOS `WindowBackgroundAppearance::Blurred` + translucent surfaces on GPUI; subtle scrims / floating bars on Android).
  - Never put unreadable text or clutter directly over content artwork; keep imagery sharp and clean.
- **Artwork Shapes (Semantic)**:
  - Albums: rounded square (`radius 12–16`).
  - Artists: circle.
  - User playlists / app mixes: distinct subtle treatment (curated M3E shapes on Android; clean badges/frames on Desktop).
  - Tracks: rows only, with compact rounded thumbnails (`radius 6–8`).
  - Video posters / book covers: `2:3` aspect ratio (`radius 12–16`); video thumbnails `16:9`.
- **Spacing Scale**: `4 · 6 · 8 · 12 · 16 · 20 · 24 · 32 · 48`. Spacing inside a group is always smaller than spacing between groups.

## 2. Platform Expression

### Android — Jetpack Compose (Curated M3 Expressive)
- Use a **small, disciplined set of M3E components** (floating toolbar / navigation chrome, expressive play/pause morph, clean bottom sheets for Up Next & Lyrics, tonal active states, subtle blur/floating layers where clean and fast).
- Strictly enforce **≥ 48 dp touch targets** on every interactive control.
- Avoid stacking competing custom primitives alongside M3 components; one implementation per concept.

### Desktop — GPUI (Custom Tokens)
- Custom lightweight `ThemeTokens` struct mirroring the exact semantic color, spacing, radius, and typography roles above — **no M3E bloat** (no oversized 45 sp hero titles crammed into small cards, no mobile-sized paddings).
- Native integrated titlebar (`TitlebarOptions`, native traffic lights on macOS), crisp desktop density, hover states, right-click context menus, first-class keyboard shortcuts (`⌘F`, space, arrows, `⌘,`).
- Fluid 3-zone layout (compact rail/sidebar · main canvas · contextual player bar / expandable queue & lyrics pane).

## 3. Craft & Discipline Rules

1. **Visual sign-off gate**: build the token layer + 3 reference screens (**Home**, **Album Detail**, **Player**) and validate them visually with the user before building other screens.
2. **No duplicated screens**: Explore and Library reuse the exact same Album / Artist / Playlist detail view.
3. **Destructive actions**: reversible actions offer Undo; irreversible actions require confirmation; never silently wipe user data.
4. **States**: every screen handles loading (skeletons), empty, offline, and error states with one shared component per state.
5. **Animations**: purposeful, fast, never recomposing root trees on every frame; pause decorative animations when paused or window-minimized.
