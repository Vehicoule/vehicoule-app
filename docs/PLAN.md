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
- **Host-owned matching**: whenever a track's catalog source differs from its playback source (or local enrichment is requested), `vehicoule-core` owns candidate ranking (ISRC, title, artists, duration, edition/live/cover/karaoke heuristics, user overrides, and 3-way `AudioVerificationOutcome`: `Matched` / `Rejected` / `Unavailable`). `PlaybackCoordinator` routes `NeedsAudioVerification` through `apply_audio_verification` and `verificationOnly` web-recovery candidates through pure-Rust 8 kHz multi-band spectral-flux acoustic fingerprinting (`vehicoule-core::fingerprint`, backed on Desktop by hardened `MpvAudioDecoder` over `vehicoule://`), requiring `AudioVerificationOutcome::Matched` before auto-play and failing closed to `Unavailable` / `CoreError::MatchNeedsReview` whenever no reference audio exists.

## 3. Stack (Validated by Spikes)

| Layer | Technology | Rationale / Measured Baseline |
|---|---|---|
| **Core & Data** | **Rust** (`vehicoule-core`, SQLite via `rusqlite`) | One shared native core across Desktop and Mobile (Android & future iOS); zero GC pauses; shares types directly with `../vehicoule-plugins`. |
| **Plugin Runtime** | **`wasmi 2.0.4`** (pure Rust interpreter + fuel metering) | Measured on `org.vehicoule.ytm-0.3.8.wasm` (304 KiB): **2.26 ms** load, **1.77 ms** `candidates`, **0.41 ms** `resolve` (**40× faster** than JVM Endive). Zero JIT / zero RWX pages (works on hardened Android & iOS). |
| **Network Egress** | **`vehicoule-egress`** (Rust HTTP/1.1 + custom DNS pinning) | Single egress client shared by plugins, desktop `libmpv`, Android Media3 stream bridge, downloads, and artwork. |
| **UI Architecture** | **Native shell per OS + `nsh`** (`longbridge/nsh`) for **Desktop, Mobile, and Web** (zero JVM on desktop) | Real native shell per OS (AppKit/SwiftUI on macOS, GTK4/libadwaita on Linux, native Windows shell, native Android/iOS shells) for windowing, toolbars, menus, and OS controls, embedding **`nsh`** for the shared custom central content across desktop, mobile, and real-DOM web. Measured on 5,000-track library with local artwork: **109.4 FPS @ 120 Hz** (`11.8%` CPU, `153 MiB` peak RAM) on macOS, **in-process GTK4/Wayland widget** on Linux (`14%` CPU, `71 MiB` PSS), and **118.6 FPS @ 120 Hz** (`116 MiB` PSS) on physical Android. |
| **Desktop Playback** | **LGPL `libmpv` 0.42** via direct C ABI + `mpv_stream_cb` | Event-driven `mpv_observe_property`, zero FFM/JVM churn; native video surface integration for 1080p60/4K60 in Video phase. |
| **Android Playback & Readers** | **Media3** (`MediaSessionService`, `VehicouleDataSource`) + **`libass-android`** + **Readium** | Proven Media3 + ASS subtitles on Android; consumes revocable streams from `vehicoule-core` / `vehicoule-ffi`. |
| **Dev Environment** | **Nix** (`flake.nix` + `flake.lock`) | Reproducible Rust (host + `wasm32` + Android targets), `bun` (TSX / `nsh` tooling), `apple-sdk_27`, Android SDK + NDK, Temurin 25 (Gradle only), LGPL `libmpv`, `ffmpeg`. |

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
│   ├── vehicoule-plugin-gateway/   # Shared ProviderGateway bridge over PluginRuntime (used by FFI & desktop)
│   ├── vehicoule-playback-desktop/ # libmpv LGPL C bridge, mpv_stream_cb, OS media controls
│   ├── vehicoule-desktop/          # Platform-agnostic pure-Rust desktop host lib (`DesktopHost`)
│   └── vehicoule-ffi/              # Thin UniFFI facade (commands, scoped snapshots, EgressStreamHandle)
├── apps/
│   └── android/                    # Native Android shell embedding `nsh` + Media3 + SAF (flat `apps/<platform>/` for macos, linux, windows, ios, web as code lands)
└── ui/                             # Shared `nsh` screens, tokens, localization, assets (created when M2 Slice 1 adds `nsh` code)
```

Key architectural rules:
- **Unified 3-universe SQLite schema (WAL + FTS5)**: lean core tables (`media_items`, `provider_refs`, `collections`, `collection_items`, `playback_progress`, `play_history`, `downloads`) serving Music, Video, and Books without parallel schemas.
- **Zero unnecessary matching**: when a plugin provides both `catalog` and `resolve-stream` (Contract `1.1`), tracks already carry a `ProviderRef(playback)` and resolve directly in one call. Host-owned matching runs only across distinct catalog/playback plugins, local enrichment, or fallback.
- **Early debounced pre-resolve + stream URL cache**: pre-resolve the next queue track right after the current track starts playing (short debounce, e.g. 1–1.5 s, cancelled on rapid skips) rather than waiting until the end of the track, so skipping is instant; reuse cached stream URLs until shortly before `expiresAt`.
- **Artwork cache & dynamic accent in `vehicoule-core`**: artwork is fetched exclusively through `vehicoule-egress` into a bounded disk LRU cache, and the dynamic accent seed is computed once in Rust (OkLab on a tiny downscaled thumbnail, fallback to brand seed on low-chroma art) so Desktop, Mobile, and Web always render identical palettes with zero direct UI networking.
- **Load-scoped playback**: a load ID follows backend confirmation, transport events, and playhead samples. The coordinator discards events for an earlier load, and flushes progress and history before acknowledging shutdown. The playhead stays on a dedicated channel.
- **One actor, no blocking I/O**: `PlaybackCoordinator` delegates SQLite commits to a worker and applies backpressure to durable writes when the queue is full. It talks to `libmpv` / Media3 behind a minimal `PlaybackBackend` boundary.
- **Android playback validation**: the Media3 service owns transport and system controls independently of the design shell. A debug-only probe activates a signed plugin for the current process, plays a search result, downloads it through Rust egress and reopens the completed download after a process restart.
- **Offline file identity**: a download ID binds one media item, provider item, and destination. Resuming a partial file requires its recorded strong ETag. Media deletion records pending file removal in the same SQLite transaction so cleanup survives a restart.
- **Read-only remote search**: search returns transient provider hits. Saving a hit explicitly creates or reuses its stable library identity.
- **No root-wide invalidation**: UI views subscribe only to scoped view snapshots (`HomeSnapshot`, `LibrarySnapshot`, `PlayerSnapshot`, `QueueSnapshot`) and a separate 4 Hz playhead resource.
- **Clean shell / content split**: each OS renders its own native shell (window chrome, toolbar, menus, navigation/player panels, OS controls, native video surfaces), while `nsh` renders the shared central content across desktop, mobile, and web directly from semantic Rust state.

## 6. Milestones & Fresh-Session Handoff

Each milestone is designed to be executed cleanly in a **fresh agent session**. At the end of a milestone, update the table below so the next session has exact ground truth from `AGENTS.md`, `docs/PLAN.md`, and `docs/DESIGN.md`.

| Milestone | Status | Scope & Exit Criteria |
|---|---|---|
| **M0 — Workspace, Contracts & Android FFI Proof** | **Done** | Fresh repo + Nix devShell (`.nix/dev`); `vehicoule-trust` & Contract `1.1` (`catalog`) + pure-Rust `vehicoule-conformance` + YTM `0.4.0` (`catalogHome/Album/Artist/Playlist` + square artwork) in `../vehicoule-plugins`; `vehicoule-egress` (7 tests) + `vehicoule-plugins-host` (`wasmi 2.0.4`, 3 tests) + `vehicoule-ffi` (UniFFI `0.33`, 1 test) + Android `VehicouleDataSource` (4 JVM tests, `:app:assembleDebug` OK, `libvehicoule_ffi.so` = 5.74 MiB stripped). |
| **M1 — Rust Engine (`core` + `playback-desktop` + `ffi`)** | **Done** | `vehicoule-core` (bundled SQLite WAL+FTS5 3-universe schema, `MediaId`/`ProviderRef`, Contract `1.1` catalog & unified search with zero-matching fast path, pure deterministic matcher benchmarked at 288/293 = 98.29% auto-accept & 0.00% false-accept, `PlaybackCoordinator` actor with early debounced pre-resolve + `StreamUrlCache` + decoupled `PlayheadSnapshot` watch channel, provider-agnostic `egress`-backed disk LRU `ArtworkCache` + OkLab dynamic accent with `#5B7CFA` fallback, resumable/verifiable `DownloadManager`, atomic JSON backup/restore, 4 scoped `SnapshotHub` channels — 28 unit tests + 306-track benchmark); `vehicoule-playback-desktop` (runtime-loaded LGPL `libmpv 0.42` + hardened `vehicoule://` `mpv_stream_cb` over `EgressRangeStream` & allowlisted local files — 8 tests incl. live `libmpv 0.42`); `vehicoule-ffi` wired over `vehicoule-core` + `PlatformPlayerBridge` callback interface (UniFFI `0.33`, 4 tests, regenerated `vehicoule_ffi.kt`, Android `:app:testDebugUnitTest :app:assembleDebug` OK); pure-Rust `vehicoule-desktop` (`DesktopHost` + live `libmpv` E2E tests). OS media controls (`macOS Now Playing` / `MPRIS`) deferred to M2. |
| **M2 — Desktop Music v1 (Native OS Shells + `nsh`)** | **Next** | Incremental visual slices with explicit visual sign-off per slice: **Slice 1 — Native OS Shell (macOS AppKit/SwiftUI, Linux GTK4/libadwaita, Windows) + Collapsible Player Panel/Rail + Embedded `nsh` Content View wired to `vehicoule-desktop` / `vehicoule-core` + `libmpv 0.42`** → **1–2 screens per PR** (Home, Library, Album/Artist, Explore, Downloads, Sources & Plugins + EN/FR localization) → macOS Now Playing / MPRIS, LGPL packaging. |
| **M3 — Mobile Music v1 (Native Shell + `nsh` + Media3)** | Pending | Native Android shell embedding shared `nsh` content + Media3 `MediaSessionService` + SAF local import (and future iOS shell). |
| **M4 — Video** | Pending | Native `libmpv` video surface on Desktop + Media3/`libass-android` on Android; Video plugins. |
| **M5 — Books** | Pending | Readium on Android + Desktop EPUB/PDF/CBZ reader; Books plugins; "Read with music". |
