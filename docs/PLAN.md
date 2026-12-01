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
│   ├── vehicoule-core/             # MediaId, SQLite library, matcher, playback actor, downloads, backup
│   ├── vehicoule-playback-desktop/ # libmpv LGPL C bridge, mpv_stream_cb, OS media controls
│   └── vehicoule-ffi/              # Thin UniFFI facade (commands, scoped snapshots, EgressStreamHandle)
├── desktop/                        # GPUI desktop application (custom tokens aligned with docs/DESIGN.md)
└── android/                        # Jetpack Compose (curated M3E) + Media3 + SAF
```

Key architectural rules:
- **Decoupled playhead clock**: playback position ticks never flow through root screen snapshots.
- **One actor, no blocking I/O**: `PlaybackCoordinator` never blocks its command loop on SQLite commits.
- **No root-wide invalidation**: desktop GPUI views and Android Compose screens subscribe only to their scoped slice.
- **Desktop & Android shells stay separate**: they share `vehicoule-core` and `docs/DESIGN.md` tokens/semantics, never a contorted cross-platform mega-shell.

## 6. Milestones

1. **M0 — Workspace, Contracts & Android FFI Proof**: clean repo bootstrap (done), extract `vehicoule-trust` in `../vehicoule-plugins`, finalize Contract `1.1` (catalog capability), and prove `vehicoule-ffi` + `wasmi` + Media3 `EgressStreamHandle` on Android emulator.
2. **M1 — Rust Engine (`egress` + `plugins-host` + `core`)**: full TUF/egress/conformance test suite passing against `../vehicoule-plugins` golden vectors & artifacts; SQLite library, matcher (matching v1 benchmark floor ≥ 97 % auto-accept / < 0.5 % false accept), playback coordinator, downloads, backup/restore.
3. **M2 — Desktop GPUI Music v1**: design tokens + 3 reference screens signed off visually → full Music v1 screens, macOS Now Playing, LGPL `.app` packaging.
4. **M3 — Android Jetpack Compose Music v1**: curated M3E design pass (3 reference screens signed off visually) → full Music v1 screens, Media3 `MediaSessionService`, SAF local import.
5. **M4 — Video**: `libmpv` hardware surface (`gpui::surface` / `PaintNativeView`) on Desktop + Media3/`libass-android` on Android; Video plugins.
6. **M5 — Books**: Readium on Android + Desktop EPUB/PDF/CBZ reader; Books plugins; "Read with music".
