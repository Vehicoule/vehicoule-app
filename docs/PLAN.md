# Vehicoule · Plan

Single source of truth for Vehicoule. Shared visual tokens and platform UI rules live in `docs/DESIGN.md`. The plugin contract, schemas, and signed Wasm plugins live in the sibling repository `../vehicoule-plugins`.

## 1. Product

A local-first, zero-backend media application with **three equally important universes**: **Music** (ships first), **Video** (films, series, anime with ASS subtitles), and **Books** (novels, newspapers, manga, comics). No user accounts.

- **Global navigation**: compact universe switcher + **Home**, **Explore**, **Library** per universe, with **Downloads** and **Settings** (*Sources & plugins* lives inside Settings, showing a badge when a plugin update needs consent).
- **Local content**: file import and watched folders across all three universes.
- **Distribution**: sideload & alternative stores (F-Droid, Obtainium, GitHub Releases). Desktop releases ship LGPL-clean dynamic native libraries with corresponding source offer.

| Music Screen | Content |
|---|---|
| **Home** | Resume (*Reprendre*), on-device discovery (*Découvertes*), random library pick (*Ta pioche*), artist carousel, and curated/recent shelves. |
| **Explore** | Single unified search box (tracks, albums, artists, playlists, and lyric-line search — no source picker). Before typing: genres, themes, charts. |
| **Library** | Liked & downloaded tracks, listening history, playlists, liked albums, favorite artists, personal Top 50, local files & watched folders. |
| **Player** | Artwork + transport controls + scrub bar + queue (*Up next*) + synced/plain lyrics (full-screen lyrics supported). |

## 2. Sources & Plugins

- **Every remote provider is a Wasm plugin** (`../vehicoule-plugins`, Contract v1.x). Nothing touches the network until the user installs a plugin (one-tap setup sheet on first launch: **Install all** / Not now; fully usable offline with local files if declined).
- **Catalog as a plugin capability (Contract v1.1)**: catalog browsing/metadata (search, album, artist, charts, genres, square artwork) is exposed behind the plugin contract rather than hardcoded in the app. A full-featured plugin (such as YouTube Music) can serve both catalog and streams directly with zero matching overhead, while separate catalog plugins (such as Deezer, Navidrome, or future Video/Books sources) plug into the exact same contract.
- **Internal identity**: every item has a stable `MediaId` with attached `ProviderRef`s (catalog, playback, local file). Likes, playlists, history, and progress point exclusively to `MediaId`.
- **Host-owned matching**: whenever a track's catalog source differs from its playback source (or local enrichment is requested), `vehicoule-core` owns candidate ranking (ISRC, title, artists, duration, edition/live/cover/karaoke heuristics, user overrides, and 3-way `AudioVerificationOutcome`: `Matched` / `Rejected` / `Unavailable`).

## 3. Stack (Validated by Spikes)

| Layer | Technology | Rationale / Measured Baseline |
|---|---|---|
| **Core & Data** | **Rust** (`vehicoule-core`, SQLite via `rusqlite`) | One shared core across Desktop, Android, and future iOS; zero GC pauses; shares types directly with `../vehicoule-plugins`. |
| **Plugin Runtime** | **`wasmi 2.0.4`** (pure Rust interpreter + fuel metering) | Measured on `org.vehicoule.ytm-0.3.8.wasm` (304 KiB): **2.26 ms** load, **1.77 ms** `candidates`, **0.41 ms** `resolve` (**40× faster** than JVM Endive). Zero JIT / zero RWX pages (works on hardened Android & iOS). |
| **Network Egress** | **`vehicoule-egress`** (Rust HTTP/1.1 + custom DNS pinning) | Single egress client shared by plugins, desktop `libmpv`, Android Media3 stream bridge, downloads, and artwork. |
| **Desktop UI** | **GPUI** (`gpui-kit` on upstream `gpui-pre`, zero `gpui-fast`-only APIs) | Measured on macOS 120 Hz: **10 MB** stripped binary, **90 ms** first frame, **61 MB** idle RAM, **122 MB** scrolling 5k tracks + audio at **120.0 Hz** (`p95 = 8.37 ms`), **1.3 s** incremental rebuild. |
| **Desktop Playback** | **LGPL `libmpv` 0.42** via direct C ABI + `mpv_stream_cb` | Event-driven `mpv_observe_property`, zero FFM/JVM churn; software `RenderImage` sustains 60 fps 720p60 at 169 MB, with zero-copy `gpui::surface(CVPixelBuffer)` / `PaintNativeView` for 1080p60/4K60 in Video phase. |
| **Android UI** | **Jetpack Compose** (curated modern M3 Expressive subset) | Native Android ergonomics, gestures, and polish; thin dumb UI over UniFFI (`uniffi 0.33`). |
| **Android Playback & Readers** | **Media3** (`MediaSessionService`) + **`libass-android`** + **Readium** | Proven Media3 + ASS subtitles on Android; consumes revocable streams from `vehicoule-ffi`. |
| **Dev Environment** | **Nix** (`flake.nix` + `flake.lock`) | Reproducible Rust (host + `wasm32` + Android targets), Android SDK `37.1` + NDK, Temurin 25 (Gradle only), LGPL `libmpv`, `ffmpeg`. |

## 4. Security Invariants (Never Weaken)

1. **Signed catalog (TUF-lite)**: offline pinned root key signs `keys.json`; catalog key signs `index.json`; monotonic revisions, expiry window, `verify_strict` Ed25519 over canonical JSON (`vehicoule-trust` shared directly with `../vehicoule-plugins`), 3-step crash-safe `TrustState`.
2. **Wasm preflight**: reject start sections, undeclared imports, WASI, SIMD/threads/GC/exceptions, oversized memories/tables before instantiation; enforce deterministic fuel + wall-clock deadlines.
3. **Single policy-enforcing egress**: HTTP/1.1 only, no proxies, manual redirect hops each re-checked against per-plugin host allowlist (`exact` or `*.domain.tld`), custom DNS check blocking loopback/private/link-local IPs before dialing the verified IP, cross-origin header stripping & 307/308 body-replay refusal.
4. **No raw URLs in players**: neither `libmpv` (`protocol_whitelist=vehicoule`, `access-references=no`, `ytdl=no`, `load-scripts=no`) nor Media3 (`VehicouleDataSource` over `EgressStreamHandle`) ever opens raw sockets; streams are bound to revocable per-activation grants with `ResourceIdentity` checks and post-read zero-fill on revocation.

## 5. Architecture

```text
vehicoule/
├── crates/
│   ├── vehicoule-egress/           # HTTP/1.1 client, DNS/IP policy, allowlist, EgressSeekableStream
│   ├── vehicoule-plugins-host/     # wasmi 2.0 Extism host, preflight, TrustState, grant lifecycle
│   ├── vehicoule-core/             # MediaId, SQLite library, matcher, playback actor, artwork/palette, downloads, backup
│   ├── vehicoule-playback-desktop/ # libmpv LGPL C bridge, mpv_stream_cb, OS media controls
│   └── vehicoule-ffi/              # Thin UniFFI facade (commands, scoped snapshots, EgressStreamHandle)
├── desktop/                        # GPUI desktop application (Neutral Expressive tokens aligned with docs/DESIGN.md)
└── android/                        # Jetpack Compose (Neutral Expressive + curated M3E) + Media3 + SAF
```

Key architectural rules:
- **Unified 3-universe SQLite schema (WAL + FTS5)**: lean core tables (`media_items`, `provider_refs`, `collections`, `collection_items`, `playback_progress`, `play_history`, `downloads`) serving Music, Video, and Books without parallel schemas.
- **Zero unnecessary matching**: when a plugin provides both `catalog` and `resolve-stream` (Contract `1.1`), tracks already carry a `ProviderRef(playback)` and resolve directly in one call. Host-owned matching runs only across distinct catalog/playback plugins, local enrichment, or fallback.
- **Early debounced pre-resolve + stream URL cache**: pre-resolve the next queue track right after the current track starts playing (short debounce, e.g. 1–1.5 s, cancelled on rapid skips) rather than waiting until the end of the track, so skipping is instant; reuse cached stream URLs until shortly before `expiresAt`.
- **Artwork cache & dynamic accent in `vehicoule-core`**: artwork is fetched exclusively through `vehicoule-egress` into a bounded disk LRU cache, and the dynamic accent seed is computed once in Rust (OkLab on a tiny downscaled thumbnail, fallback to brand seed on low-chroma art) so Desktop and Android always render identical palettes with zero direct UI networking.
- **Decoupled playhead clock**: playback position ticks (`position_ms`, `buffered_ms`, `duration_ms`) flow over a dedicated `watch`/atomic channel, never through root screen snapshots.
- **One actor, no blocking I/O**: `PlaybackCoordinator` never blocks its command loop on SQLite commits, and talks to `libmpv` / Media3 behind a minimal `PlaybackBackend` boundary.
- **No root-wide invalidation**: desktop GPUI views and Android Compose screens subscribe only to scoped view snapshots (`HomeSnapshot`, `LibrarySnapshot`, `PlayerSnapshot`, `QueueSnapshot`).
- **Desktop & Android shells stay separate**: they share `vehicoule-core` and `docs/DESIGN.md` tokens/semantics, never a contorted cross-platform mega-shell.

## 6. Milestones & Fresh-Session Handoff

Each milestone is designed to be executed cleanly in a **fresh agent session**. At the end of a milestone, update the table below so the next session has exact ground truth from `AGENTS.md`, `docs/PLAN.md`, and `docs/DESIGN.md`.

| Milestone | Status | Scope & Exit Criteria |
|---|---|---|
| **M0 — Workspace, Contracts & Android FFI Proof** | **Done** | Fresh repo + Nix devShell (`.nix/dev`); `vehicoule-trust` & Contract `1.1` (`catalog`) + pure-Rust `vehicoule-conformance` + YTM `0.4.0` (`catalogHome/Album/Artist/Playlist` + square artwork) in `../vehicoule-plugins`; `vehicoule-egress` (7 tests) + `vehicoule-plugins-host` (`wasmi 2.0.4`, 3 tests) + `vehicoule-ffi` (UniFFI `0.33`, 1 test) + Android `VehicouleDataSource` (4 JVM tests, `:app:assembleDebug` OK, `libvehicoule_ffi.so` = 5.74 MiB stripped). |
| **M1 — Rust Engine (`core` + `playback-desktop` + `ffi`)** | **Done** | `vehicoule-core` (bundled SQLite WAL+FTS5 3-universe schema, `MediaId`/`ProviderRef`, Contract `1.1` catalog & unified search with zero-matching fast path, pure deterministic matcher benchmarked at 288/293 = 98.29% auto-accept & 0.00% false-accept, `PlaybackCoordinator` actor with early debounced pre-resolve + `StreamUrlCache` + decoupled `PlayheadSnapshot` watch channel, provider-agnostic `egress`-backed disk LRU `ArtworkCache` + OkLab dynamic accent with `#5B7CFA` fallback, resumable/verifiable `DownloadManager`, atomic JSON backup/restore, 4 scoped `SnapshotHub` channels — 28 unit tests + 306-track benchmark); `vehicoule-playback-desktop` (runtime-loaded LGPL `libmpv 0.42` + hardened `vehicoule://` `mpv_stream_cb` over `EgressRangeStream` & allowlisted local files — 8 tests incl. live `libmpv 0.42`); `vehicoule-ffi` wired over `vehicoule-core` + `PlatformPlayerBridge` callback interface (UniFFI `0.33`, 4 tests, regenerated `vehicoule_ffi.kt`, Android `:app:testDebugUnitTest :app:assembleDebug` OK). OS media controls (`macOS Now Playing` / `MPRIS`) deferred to M2. |
| **M2 — Desktop GPUI Music v1** | **Next** | Incremental visual slices (~300–600 LoC/PR, explicit visual sign-off per slice): **Plumbing** (`gpui-pre`, `cx.theme()` + surgical `AccentTokens`, Google Sans Flex, Tokio↔GPUI `ScopedStore`) → **Spatial Shell & Right Player** → **1–2 screens per PR** (Home/Library/Album, Explore, Downloads, Settings) → macOS Now Playing / MPRIS, LGPL `.app` packaging. |
| **M3 — Android Jetpack Compose Music v1** | Pending | Neutral Expressive + curated M3E pass + **visual sign-off on 3 reference screens** → full Music v1 screens, Media3 `MediaSessionService`, SAF local import. |
| **M4 — Video** | Pending | `libmpv` hardware surface (`gpui::surface` / `PaintNativeView`) on Desktop + Media3/`libass-android` on Android; Video plugins. |
| **M5 — Books** | Pending | Readium on Android + Desktop EPUB/PDF/CBZ reader; Books plugins; "Read with music". |
