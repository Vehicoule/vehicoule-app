# Vehicoule · Design Language

Vehicoule uses a **Native-First Neutral Expressive** visual identity: calm neutral surfaces, crisp platform-native window chrome, expressive typography, and surgical dynamic artwork accents — built with a **native shell per OS** and **`nsh`** for the shared central content across **Desktop, Mobile, and Web**.

Core principle: **each OS draws its own native shell (window chrome, toolbar, menus, navigation, overlays), while the shared `nsh` content layer delivers a crafted, consistent media experience without duplicating every screen per platform.**

## 1. Shared Brand & Visual Identity

- **Typography**: platform-native UI typography (**SF Pro** on Apple platforms; system / **Google Sans Flex** on Android, Linux, and Windows), crisp clear hierarchy (Large Title / Section / Body / Subhead / Caption), and tabular numerals for all durations and timestamps.
- **Neutral Expressive Color & Surgical Dynamic Accent**:
  - **Calm, near-neutral surfaces** (Light, Dark, and pure Black OLED) with minimal surface chroma so content never looks muddy. Never wash dark Album or Queue lists in colored gradients.
  - **Surgical dynamic accent** computed once in `vehicoule-core` (OkLab on a downscaled thumbnail, falling back to `#5B7CFA` on low-chroma art), WCAG-clamped to `>= 3.0:1` (Standard) / `>= 4.5:1` (High Contrast) against both Light and Dark/OLED surfaces, with play-button ink guaranteed `>= 4.5:1` (preferring crisp `#FFFFFF` ink on Light).
  - Accent lives **strictly** in primary Play/Pause, active progress track, and subtle active-track emphasis — never painting whole backgrounds, universe switchers, sidebar cards, or generic controls.
  - Modes: `System` / `Light` / `Dark` / `Black (OLED)`. Contrast: `Standard` / `High`.
- **Iconography**: Keep one canonical set of app glyphs shared by native shells and `nsh`, such as Home, Explore, and Library. Host-native formats can be generated from the same artwork; do not maintain a second set by hand. Keep system-provided symbols and controls for OS chrome. Use generic glyphs from the [OpenAI Apps SDK UI SVG sources](https://github.com/openai/apps-sdk-ui/tree/0f00143c7a639906f1621fe58e1b6be7b5bea46d/src/components/Icon/svg), with the [MIT notice](https://github.com/openai/apps-sdk-ui/blob/0f00143c7a639906f1621fe58e1b6be7b5bea46d/LICENSE) when assets are imported. For Library, use `Stack` rotated by a quarter turn so the layers read as upright spines. Check legibility at actual toolbar and tab sizes. Import only the glyphs in use, without React, the full kit, or brand marks.
- **Clean Imagery & Content First**:
  - Never put unreadable text or clutter directly over content artwork; keep imagery sharp and clean. No SaaS promo banners and no heavy dashboard-style stat cards.
- **Artwork Shapes (Semantic)**:
  - Albums: rounded square (`radius 10–14`).
  - Artists: circle.
  - User playlists / app mixes: clean rounded square (`radius 10–12`) with distinct subtle treatment.
  - Tracks: compact rounded thumbnails (`radius 6–8`) inside clean rows.
  - Video posters / book covers: `2:3` aspect ratio (`radius 10–14`); video thumbnails `16:9`.
- **Spacing Scale**: `4 · 6 · 8 · 12 · 16 · 20 · 24 · 32`. Spacing inside a group is always smaller than spacing between groups.

## 2. Shell & Content Split

- **Native Shell per OS**:
  - **Desktop**: native windowing, system titlebar/toolbar, sidebar/navigation chrome, menus, keyboard shortcuts (`⌘F`, Space, Arrows, `⌘,`, `⌘I`), OS media controls (macOS Now Playing, Linux MPRIS, Windows SMTC), collapsible right player panel/rail, and native video playback surfaces (`libmpv`).
  - **Mobile**: native system bars, navigation chrome, sheets/overlays, touch targets `>= 48 dp`, Media3 `MediaSessionService`, and native video/reader surfaces (`libass-android`, Readium).
  - **Web**: real browser DOM target via `nsh`.
- **Shared Central Content (`nsh`)**:
  - Renders Home, Explore, Library, Album/Artist/Playlist details, Downloads, and shared editorial surfaces from semantic Rust snapshots and commands.
  - Consumes cached local artwork from `vehicoule-core::ArtworkCache` with zero direct UI networking (`docs/PLAN.md` §4).

## 3. Craft & Discipline Rules

1. **Visual sign-off before plumbing breadth**: build UI in focused visual slices (**Native Shell & Player** → **1–2 screens at a time**) and get explicit user visual sign-off on real Light & Dark screenshots before expanding. Never generate procedural fake-artwork shapes; preview with real local media or signed plugin data.
2. **Native widgets where behavior matters**: use official controls for OS chrome and prefer native widgets for interactions that depend on platform behavior, such as system menus, file pickers, shortcuts, and focus. Apply shared app colors and glyphs where the platform allows it. Keep ordinary content controls and screens in `nsh`; do not maintain native copies of them.
3. **No duplicated screens**: Explore and Library reuse the exact same Album / Artist / Playlist detail view.
4. **Destructive actions**: reversible actions offer Undo; irreversible actions require confirmation; never silently wipe user data.
5. **States**: every screen handles loading (skeletons), empty, offline, and error states with one shared component per state.
6. **Animations**: purposeful, fast, never recomposing root trees on every frame; let the native shell animate its own sidebar/panels and `nsh` animate central content; pause decorative animations when paused or window-minimized.
