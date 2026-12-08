# Vehicoule · Design Language

Vehicoule uses a **Neutral Expressive** visual identity grounded in **Material 3 Expressive** via **Compose Multiplatform (`1.13`)**: calm neutral surfaces, clean adaptive navigation, expressive typography, and surgical dynamic artwork accents — shared across **Android, iOS, and Desktop** (with **Nucleus `3.0.4`** no-AWT Tao window chrome & OS integrations on Desktop).

Core principle: **one shared `commonMain` Compose UI drives every screen from immutable Rust snapshots, while thin platform shells provide OS-native windowing, system bars, media controls, file pickers, and platform playback surfaces.**

## 1. Shared Brand & Visual Identity

- **Typography**: clean platform-aware UI typography (**Google Sans Flex** / system sans on Android, Linux, and Windows; **SF Pro** / system sans on Apple platforms), crisp hierarchy (Large Title / Section / Body / Subhead / Caption), and tabular numerals for all durations and timestamps.
- **Neutral Expressive Color & Surgical Dynamic Accent**:
  - **Calm, near-neutral surfaces** (Light, Dark, and pure Black OLED) with minimal surface chroma so content never looks muddy. Never wash dark Album or Queue lists in colored gradients.
  - **Surgical dynamic accent** computed once in `vehicoule-core` (OkLab on a downscaled thumbnail, falling back to `#5B7CFA` on low-chroma art), WCAG-clamped to `>= 3.0:1` (Standard) / `>= 4.5:1` (High Contrast) against both Light and Dark/OLED surfaces, with play-button ink guaranteed `>= 4.5:1` (preferring crisp `#FFFFFF` ink on Light).
  - Accent lives **strictly** in primary Play/Pause, active progress track, and subtle active-track emphasis — never painting whole backgrounds, universe switchers, sidebar cards, or generic controls.
  - Modes: `System` / `Light` / `Dark` / `Black (OLED)`. Contrast: `Standard` / `High`.
- **Iconography**: Keep one canonical vector icon set inside shared Compose resources (Home, Explore, Library, Player, Queue, Downloads, Settings) and never maintain parallel hand-drawn copies per platform. Use generic glyphs from the [OpenAI Apps SDK UI SVG sources](https://github.com/openai/apps-sdk-ui/tree/0f00143c7a639906f1621fe58e1b6be7b5bea46d/src/components/Icon/svg), with the [MIT notice](https://github.com/openai/apps-sdk-ui/blob/0f00143c7a639906f1621fe58e1b6be7b5bea46d/LICENSE) when assets are imported. For Library, use `Stack` rotated by a quarter turn so the layers read as upright spines. Check legibility at actual toolbar and navigation-bar sizes. Import only the glyphs in use, without React, the full kit, or brand marks.
- **Clean Imagery & Content First**:
  - Never put unreadable text or clutter directly over content artwork; keep imagery sharp and clean. No SaaS promo banners and no heavy dashboard-style stat cards.
- **Artwork Shapes (Semantic)**:
  - Albums: rounded square (`radius 10–14`).
  - Artists: circle.
  - User playlists / app mixes: clean rounded square (`radius 10–12`) with distinct subtle treatment.
  - Tracks: compact rounded thumbnails (`radius 6–8`) inside clean rows.
  - Video posters / book covers: `2:3` aspect ratio (`radius 10–14`); video thumbnails `16:9`.
- **Spacing Scale**: `4 · 6 · 8 · 12 · 16 · 20 · 24 · 32`. Spacing inside a group is always smaller than spacing between groups.

## 2. Adaptive Layout & Platform Shell Split

- **Shared Compose Multiplatform (`commonMain`)**:
  - Uses Material 3 Adaptive window-size classes (`Compact` → bottom navigation + mini-player + modal player sheet; `Medium` → navigation rail; `Expanded` → navigation rail/sidebar + collapsible right player/queue panel).
  - Renders Home, Explore, Library, Album/Artist/Playlist details, Downloads, Queue, Lyrics, and Settings strictly from scoped Rust snapshots (`HomeSnapshot`, `LibrarySnapshot`, `PlayerSnapshot`, `QueueSnapshot`) and the decoupled 4 Hz playhead clock.
  - Consumes cached local artwork files from `vehicoule-core::ArtworkCache` with zero direct UI networking (`docs/PLAN.md` §4).
- **Thin Platform Shells**:
  - **Android**: edge-to-edge system bars, predictive back, touch targets `>= 48 dp`, Media3 `VehicoulePlaybackService` (`MediaSessionService`), SAF file picker, widgets / Android Auto, and future `libass-android` / Readium surfaces.
  - **Desktop (macOS / Linux / Windows)**: **Nucleus `3.0.4`** no-AWT Tao window chrome, system titlebar/menus, keyboard shortcuts (`⌘F` / `Ctrl+F`, Space, Arrows, `⌘,`, `⌘I`), native file picker, OS media controls (`nucleus.media-control` — macOS Now Playing, Linux MPRIS, Windows SMTC), and native `libmpv` playback surface.
  - **iOS (M3)**: Kotlin/Native + Skiko Metal shell, `AVAudioSession` / `MPNowPlayingInfoCenter`, and system share/file pickers.

## 3. Craft & Performance Discipline Rules

1. **Visual sign-off before plumbing breadth**: build UI in focused visual slices (**Shared Shell & Player** → **1–2 screens at a time**) and get explicit user visual sign-off on real Light & Dark screenshots before expanding. Never generate procedural fake-artwork shapes; preview with real local media or signed plugin data.
2. **Keep idle CPU near 0 % and 120 Hz frame work ~1 ms**: never run `withFrameNanos` or infinite animations while idle or paused; read animated values in the draw phase (`drawWithContent` / `graphicsLayer { }`); always provide stable keys (`entry_id`, `MediaId`) and `contentType` in `LazyColumn` / `LazyRow`.
3. **Keep the Kotlin heap tiny (`~3–20 MB` live set)**: avoid duplicating large track lists, decoded bitmaps, or caches on the Kotlin side so GraalVM CE Serial GC stays fast (`0.1 %` jank on 120 Hz) and Android PSS stays lean.
4. **No duplicated screens**: Explore and Library reuse the exact same Album / Artist / Playlist detail view.
5. **Destructive actions**: reversible actions offer Undo; irreversible actions require confirmation; never silently wipe user data.
6. **States**: every screen handles loading (skeletons), empty, offline, and error states with one shared component per state.
