# Vehicoule · Plan

Single source of truth for Vehicoule. Shared visual tokens and platform UI rules live in [docs/DESIGN.md](DESIGN.md); verified UI framework benchmarks and Desktop packaging decisions live in [docs/UI-DECISION.md](UI-DECISION.md). The plugin contract, schemas, and signed Wasm plugins live in the sibling repository `../vehicoule-plugins`.

## 1. Product

A local-first, zero-backend, **mobile-first** media application with **three equally important universes**: **Music** (ships first), **Video** (films, series, anime with ASS subtitles), and **Books** (novels, newspapers, manga, comics). No user accounts.

- **Global navigation**: compact universe switcher + **Home**, **Explore**, **Library** per universe, with **Downloads** and **Settings** (*Sources & plugins* lives inside Settings, showing a badge when a plugin update needs consent).
- **Local content**: file import and watched folders across all three universes.
- **Distribution**: sideload & alternative stores (F-Droid, Obtainium, GitHub Releases). Desktop releases ship GraalVM Community Edition (GPLv2+CPE) standalone bundles alongside LGPL-clean dynamic native media libraries (`libmpv` / FFmpeg) with corresponding source offer.

| Music Screen | Content |
|---|---|
| **Home** | Resume (*Reprendre*), on-device discovery (*Découvertes*), random library pick (*Ta pioche*), artist carousel, and curated/recent shelves (attributed per catalog plugin). |
| **Explore** | Single unified search box (tracks, albums, artists, playlists, and lyric-line search — no source picker). Before typing: genres, themes, charts. |
| **Library** | Liked & downloaded tracks, listening history, playlists (create/rename/delete/edit), liked albums, favorite artists, personal Top 50, local files & watched folders. |
| **Player** | Artwork + transport controls + scrub bar + effective-order queue (*Up next*) + synced/plain lyrics (full-screen lyrics supported). |

## 2. Sources & Plugins

- **Every remote provider is a Wasm plugin** (`../vehicoule-plugins`, Contract v1.x). Nothing touches the network until the user installs a plugin (one-tap setup sheet on first launch: **Install all** / Not now; fully usable offline with local files if declined).
- **Catalog as a plugin capability (Contract v1.1)**: catalog browsing/metadata (search, album, artist, charts, genres, square artwork) is exposed behind the plugin contract rather than hardcoded in the app. A full-featured plugin (such as YouTube Music) can serve both catalog and streams directly with zero matching overhead, while separate catalog plugins (such as Deezer, Navidrome, or future Video/Books sources) plug into the exact same contract.
- **Internal identity**: every item has a stable `MediaId` with attached `ProviderRef`s (catalog, playback, local file). Likes, playlists, history, and progress point exclusively to `MediaId`.
- **Host-owned matching & multi-provider fallback**: whenever a track's catalog source differs from its playback source (or local enrichment is requested), `vehicoule-core` iterates eligible active providers in deterministic `plugin_id` order and owns candidate ranking (ISRC, title, artists, duration, edition/live/cover/karaoke heuristics, user overrides, and 3-way `AudioVerificationOutcome`: `Matched` / `Rejected` / `Unavailable`). `PlaybackCoordinator` routes `NeedsAudioVerification` through `apply_audio_verification` and `verificationOnly` web-recovery candidates through pure-Rust 8 kHz multi-band spectral-flux acoustic fingerprinting (`vehicoule-core::fingerprint`, backed on Desktop by hardened `MpvAudioDecoder` over `vehicoule://`), requiring `AudioVerificationOutcome::Matched` before auto-play and failing closed to `Unavailable` / `CoreError::MatchNeedsReview` whenever no reference audio exists.

## 3. Stack (Validated by Benchmarks & Spikes)

| Layer | Technology | Rationale / Measured Baseline |
|---|---|---|
| **Core & Data** | **Rust** (`vehicoule-core`, SQLite via `rusqlite`) | One shared native core across Android, iOS, and Desktop; zero GC pauses; shares types directly with `../vehicoule-plugins`. |
| **Plugin Runtime** | **`wasmi 2.0.4`** (pure Rust interpreter + fuel metering + bounded warm pool) | Measured on `org.vehicoule.ytm-0.3.8.wasm` (304 KiB): **2.26 ms** load, **1.77 ms** `candidates`, **0.41 ms** `resolve` (**40× faster** than JVM Endive). Zero JIT / zero RWX pages (works on hardened Android & iOS). Bounded warm pool per `PluginSlot` eliminates head-of-line blocking between slow background calls and interactive playback. |
| **Network Egress** | **`vehicoule-egress`** (Rust HTTP/1.1 + custom DNS pinning) | Single egress client shared by plugins, desktop `libmpv`, Android Media3 stream bridge, downloads, and singleflight artwork cache. |
| **UI Architecture** | **Compose Multiplatform (`1.13`, Material 3 Expressive)** across **Android, iOS, and Desktop** + **Nucleus `3.0.4`** (no-AWT **Tao** windowing) & **GraalVM CE 25 (`-Os`, `maxHeapSize = "128m"`)** on Desktop | Verified on 4-phase 120 Hz benchmark ([docs/UI-DECISION.md](UI-DECISION.md)): Android Jetpack Compose `1.11 MB` APK, `162 ms` TTFF, `120.3 FPS` (`0.0 %` jank), `103.3 MB` PSS on Xiaomi 14 with first-party Media3 / Android Auto / widgets; Desktop GraalVM CE `-Os 128m` `88.2 MB` `.app` (~`33 MB` zip), `213 ms` TTFF, `119.9 FPS` (`0.1 %` jank), `164.7 MB` phys RAM, GPLv2+CPE clean licensing. **Phase 2+ Desktop evolution**: Kotlin/Native Desktop (`compose-desktop-native` or a custom Rust `tao`/`accesskit` host) remains a clean zero-UI-rewrite swap once stabilized. |
| **Desktop Playback** | **LGPL `libmpv` 0.42** via direct C ABI + `mpv_stream_cb` | Event-driven `mpv_observe_property`, native `start_position_ms` resume, zero FFM/JVM churn; native video surface integration for 1080p60/4K60 in Video phase. |
| **Android Playback & Readers** | **Media3** (`VehicoulePlaybackService` / `MediaSessionService`, `Media3PlayerBridge`, `VehicouleDataSource`) + **`libass-android`** + **Readium** | Proven Media3 + ASS subtitles on Android; consumes opaque revocable stream tokens from `vehicoule-ffi` with `start_position_ms` support. |
| **Dev Environment** | **Nix** (`flake.nix` + `flake.lock`) | Reproducible Rust (host + `wasm32` + Android targets), `apple-sdk_27`, Android SDK + NDK, Temurin 25, Gradle 9, LGPL `libmpv`, `ffmpeg`, `shellcheck`, `ktfmt`. |

## 4. Security Invariants (Never Weaken)

1. **Signed catalog (TUF-lite)**: offline pinned root key signs `keys.json`; catalog key signs `index.json`; monotonic revisions, expiry window, `verify_strict` Ed25519 over canonical JSON (`vehicoule-trust` shared directly with `../vehicoule-plugins`), 3-step crash-safe `TrustState`.
2. **Wasm preflight**: reject start sections, undeclared imports, WASI, SIMD/threads/GC/exceptions, oversized memories/tables before instantiation; enforce deterministic fuel + wall-clock deadlines.
3. **Single policy-enforcing egress**: HTTP/1.1 only, no proxies, manual redirect hops each re-checked against per-plugin host allowlist (`exact` or `*.domain.tld`), custom DNS check blocking loopback/private/link-local IPs before dialing the verified IP, cross-origin header stripping & 307/308 body-replay refusal.
4. **No raw URLs in players**: neither `libmpv` (`protocol_whitelist=vehicoule`, `access-references=no`, `ytdl=no`, `load-scripts=no`) nor Media3 (`VehicouleDataSource` over `EgressStreamHandle`) ever opens raw sockets; streams are bound to revocable per-activation grants with `ResourceIdentity` checks and post-read zero-fill on revocation.

## 5. Architecture

```text
vehicoule/
├── crates/
│   ├── vehicoule-egress/           # HTTP/1.1 client, DNS/IP policy, allowlist, EgressRangeStream
│   ├── vehicoule-plugins-host/     # wasmi 2.0 Extism host, warm slot pool, preflight, TrustState, grant lifecycle
│   ├── vehicoule-core/             # MediaId, SQLite library, matcher, playback actor, singleflight artwork/palette, downloads, backup
│   ├── vehicoule-plugin-gateway/   # Shared ProviderGateway bridge over PluginRuntime (used by FFI & desktop)
│   ├── vehicoule-playback-desktop/ # libmpv LGPL C bridge, mpv_stream_cb, MpvAudioDecoder
│   ├── vehicoule-desktop/          # Pure-Rust desktop host lib (`DesktopHost` + signed plugin lifecycle + libmpv)
│   └── vehicoule-ffi/              # Thin UniFFI 0.33 facade (commands, scoped snapshots, SnapshotObserver, EgressStreamHandle)
└── apps/
    └── android/                    # Android Compose + Media3 MediaSessionService + UniFFI host (shared CMP `commonMain` + Desktop Nucleus target land in M2)
```

Key architectural rules:
- **Unified 3-universe SQLite schema (WAL + FTS5)**: lean core tables (`media_items`, `provider_refs`, `collections`, `collection_items`, `playback_progress`, `play_history`, `downloads`) serving Music, Video, and Books without parallel schemas, with bounded JSON backup import (`MAX_BACKUP_JSON_BYTES = 32 MiB`).
- **Zero unnecessary matching**: when a plugin provides both `catalog` and `resolve-stream` (Contract `1.1`), tracks already carry a `ProviderRef(playback)` and resolve directly in one call. Host-owned matching and multi-provider fallback run only across distinct catalog/playback plugins, local enrichment, or failure fallback.
- **Early debounced pre-resolve + stream URL cache + position preservation**: pre-resolve the next queue track right after the current track starts playing (short debounce, cancelled on rapid skips); reuse cached stream URLs until shortly before `expiresAt`; retry mid-track stream failures once at the reached `start_position_ms` (skipping non-retryable `Revoked` / `PolicyDenied` errors) and checkpoint playback progress periodically during continuous playback.
- **Effective-order queue & non-destructive shuffle**: `PlaybackQueue` stores entries in effective playback order with stable monotonic `entry_id`s and reversible `unshuffled_order`, so `enqueue_next`, `enqueue_end`, `remove_at`, and `move_item` never reshuffle remaining tracks and `QueueSnapshot` matches playback order directly.
- **Singleflight artwork cache & dynamic accent in `vehicoule-core`**: artwork is fetched exclusively through `vehicoule-egress` with activation-scoped in-flight deduplication into a bounded disk LRU cache, and the dynamic accent seed is computed once in Rust (OkLab on a downscaled thumbnail, fallback to `#5B7CFA` on low-chroma art) so Android, iOS, and Desktop render identical palettes with zero direct UI networking.
- **Load-scoped playback & non-blocking concurrency**: a load ID follows backend confirmation, transport events, and playhead samples; `PlaybackCoordinator` delegates SQLite commits to a dedicated writer and never blocks Tokio workers; `CatalogService` queries active providers concurrently with deterministic result ordering; `PluginSlot` uses a bounded warm pool to prevent head-of-line blocking.
- **Android playback validation**: `VehicoulePlaybackService` owns transport and system controls independently of the UI shell. A debug-only probe activates a signed plugin, plays a search result over `VehicouleDataSource`, downloads it through Rust egress, and reopens the completed download offline after a process restart.
- **Offline file identity**: a download ID binds one media item, provider item, and destination. Resuming a partial file requires its recorded strong ETag. Media deletion records pending file removal in the same SQLite transaction so cleanup survives a restart.
- **Read-only remote search**: search returns transient provider hits (`RemoteSearchHit`). Saving a hit explicitly creates or reuses its stable library identity and persists optional catalog `preview_url` metadata for acoustic verification.
- **No root-wide invalidation & tiny Kotlin heap**: UI views subscribe reactively via `SnapshotObserver` (dispatched on a dedicated off-Tokio OS thread) to scoped snapshots (`HomeSnapshot`, `LibrarySnapshot`, `PlayerSnapshot`, `QueueSnapshot`) and a separate decoupled 4 Hz playhead resource. Compose renders immutable Rust state directly so the Kotlin heap stays tiny (`~3–20 MB`) under GraalVM CE Serial GC.

## 6. Milestones & Fresh-Session Handoff

Each milestone is designed to be executed cleanly in a **fresh agent session**. At the end of a milestone, update the table below so the next session has exact ground truth from `AGENTS.md`, `docs/PLAN.md`, `docs/DESIGN.md`, and `docs/UI-DECISION.md`.

| Milestone | Status | Scope & Exit Criteria |
|---|---|---|
| **M0 — Workspace, Contracts & Android FFI Proof** | **Done** | Fresh repo + Nix devShell (`.nix/dev`); `vehicoule-trust` & Contract `1.1` (`catalog`) + pure-Rust `vehicoule-conformance` + YTM `0.4.0` in `../vehicoule-plugins`; `vehicoule-egress` + `vehicoule-plugins-host` (`wasmi 2.0.4`) + `vehicoule-ffi` (UniFFI `0.33`) + Android `VehicouleDataSource` JVM tests & APK. |
| **M1 — Rust Engine, Android Media3 Playback & Hardening** | **Done** | Full `vehicoule-core` (WAL+FTS5 3-universe schema, bounded backup import, collections CRUD + `top_played`, Contract `1.1` concurrent catalog/search/lyrics, deterministic matcher benchmarked at 98.29% auto-accept & 0.00% false-accept, pure-Rust 8 kHz acoustic fingerprinting + preview metadata ingestion, modular `PlaybackCoordinator` with error recovery, `start_position_ms`, mid-track retry position preservation, periodic progress checkpoints, non-destructive shuffle + stable `entry_id`s, deterministic multi-provider fallback, `HomeCatalogShelf` `plugin_id` attribution, singleflight `ArtworkCache` + OkLab WCAG accent, resumable/verifiable `DownloadManager`, 4 scoped `SnapshotHub` channels); `vehicoule-plugins-host` (`BTreeMap` deterministic ordering + non-blocking warm `PluginSlot` pool); `vehicoule-playback-desktop` (runtime-loaded LGPL `libmpv 0.42` + `start_position_ms` + `MpvAudioDecoder`); `vehicoule-desktop` (`DesktopHost` + signed plugin lifecycle + lyrics + live `libmpv` E2E); `vehicoule-ffi` (LRU stream token registry, `CatalogService`-backed `refresh_home`, reactive off-Tokio `SnapshotObserver`, regenerated `vehicoule_ffi.kt`); Android Media3 `VehicoulePlaybackService` + `Media3PlayerBridge` + `VehicouleDataSource` + debug playback probe. |
| **M2 — Shared CMP Music v1 (Android + Desktop via Nucleus & GraalVM CE)** | **Next** | Early UniFFI JNA smoke test inside GraalVM Native Image (`-Os 128m`), followed by incremental visual slices with explicit user visual sign-off: **Slice 1 — Shared CMP `1.13` M3E Shell & Player** (Android Media3 + Desktop Nucleus `3.0.4` Tao + `libmpv 0.42`, reactive `SnapshotObserver`, dynamic WCAG accent) → **1–2 screens per PR** (Home, Library, Album/Artist/Playlist detail, Explore, Downloads, Sources & Plugins + EN/FR localization) → SAF local import, OS media controls (`nucleus.media-control` / macOS Now Playing / MPRIS / SMTC), LGPL desktop packaging. |
| **M3 — iOS Music v1 & Desktop Native Evaluation** | Pending | Compose Multiplatform iOS target (Kotlin/Native + Skiko Metal + `AVAudioSession` / `MPNowPlayingInfoCenter`); Phase 2+ evaluation of Kotlin/Native Desktop (`compose-desktop-native` or custom Rust `tao`/`accesskit` host) once v2 is stabilized without rewriting `commonMain` UI. |
| **M4 — Video** | Pending | Native `libmpv` video surface on Desktop + Media3/`libass-android` on Android; Video plugins. |
| **M5 — Books** | Pending | Readium on Android + Desktop EPUB/PDF/CBZ reader; Books plugins; "Read with music". |
