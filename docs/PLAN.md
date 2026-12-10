# Product and engineering plan

## 1. Product

Vehicoule organizes local files and optional remote sources into three universes. Music ships first. Video covers films, series and anime with ASS subtitles. Books covers novels, newspapers, manga and comics. The three universes share a library model. The product goal is file import and watched folders in each universe, without an account or app backend. Distribution targets include GitHub Releases, Obtainium and F-Droid.

The planned shell has a compact universe switcher with Home, Explore and Library in each universe. Downloads and Settings are shared. Sources & Plugins lives in Settings and shows a badge when an update needs consent.

| Music destination | Intended user flow |
| --- | --- |
| Home | Resume listening, discover music on device, pick a random library item, browse artists or open a shelf attributed to its catalog plugin. |
| Explore | Browse genres, themes and charts, then search tracks, albums, artists, playlists or lyrics in one field across active sources. |
| Library | Find liked tracks and albums, favorite artists, downloads, history, personal Top 50, local files and watched folders. Create, rename, edit or delete playlists. Open the same album, artist or playlist detail view as in Explore. |
| Player | Play, seek, like, view the effective queue and read synced or plain lyrics, including full-screen lyrics. |

## 2. Sources and identity

Local files require no provider. Every remote provider is a Wasm plugin. Keep the network idle until the user chooses to install a plugin. The planned first-run setup offers Install all or Not now, so users can continue offline. Catalog browsing, metadata, lyrics and stream resolution use capabilities defined in the sibling plugin contract (v1.1).

A library item has one stable `MediaId`. Likes, playlists, history and progress attach to that ID. A `ProviderRef` identifies an item at a particular source. Remote search hits stay transient until saved. Catalog shelves keep their provider attribution.

The core tries attached playback references on active providers directly, starting with user-pinned overrides in deterministic order. When no direct reference succeeds, fallback matching tries remaining eligible providers in deterministic plugin-ID order, ranks candidates using identifiers, metadata, edition and duration, and stops at the first successful resolution. Verification-only recovery candidates require a positive acoustic match. Compare against reference audio through policy-checked egress. A missing reference or inconclusive result leaves the item for review.

## 3. Crate ownership

Allowed production dependencies within this workspace are listed below. Names omit the common `vehicoule-` prefix. The sibling crates `contract` and `trust` come from the checkout pinned in [VEHICOULE_PLUGINS_REV](../VEHICOULE_PLUGINS_REV).

| Crate | Responsibility | Workspace dependencies | Sibling crates |
| --- | --- | --- | --- |
| `egress` | HTTP, DNS/IP policy and revocable range streams | — | — |
| `plugins-host` | Signed activation, Wasm preflight, metered wasmi execution and bounded instance pooling | egress | contract, trust |
| `core` | SQLite library, matching, catalog, playback coordination, downloads, artwork and snapshots | egress | contract |
| `plugin-gateway` | Connects the core provider interface to the active plugin runtime | core, plugins-host, egress | — |
| `playback-desktop` | libmpv stream callbacks, transport events and verification audio decoding | core, egress | — |
| `desktop` | Composes the desktop Rust host and its playback backend | core, plugins-host, plugin-gateway, playback-desktop | — |
| `ffi` | UniFFI host API, scoped observations, platform callbacks, stream handles and desktop player assembly | core, plugins-host, plugin-gateway, egress, playback-desktop (desktop targets) | — |

`apps/shared` renders scoped immutable Rust playback snapshots and dispatches user intents. `apps/android` owns the Media3 session and `apps/desktop` owns the Nucleus window and libmpv host lifecycle. Music is the first available universe. The Explore and Library routes are in the Shell for M2, with their content scheduled for M3. The [UI decision record](UI-DECISION.md) describes the desktop packaging target.

## 4. Security invariants

1. **Verify before activation.** The offline pinned root signs `keys.json`. An authorized catalog key signs `index.json`. Verify canonical JSON with strict Ed25519 verification, enforce expiry and monotonic revisions, and persist the three-step crash-safe trust state. Contract, schemas, keys and signed artifacts belong to the independent plugins repository.
2. **Bound Wasm execution.** Before instantiation, reject start sections, undeclared imports, WASI, SIMD, threads, GC, exceptions and oversized memories or tables. Enforce fuel and wall-clock deadlines.
3. **Mediate every remote request.** Plugins, players, downloads, verification audio and artwork use the same HTTP/1.1 egress policy with proxies disabled. Check each redirect against the activation's exact or wildcard host allowlist. Reject loopback, private and link-local addresses and dial the verified IP. Forward only cross-origin-safe headers when the origin changes and refuse cross-origin 307/308 body replay.
4. **Give players opaque sources.** libmpv uses the restricted `vehicoule://` stream callback. Media3 opens host-issued stream tokens through `VehicouleDataSource`. Neither opens remote URLs or sockets. Bind streams to revocable activation grants, check `ResourceIdentity` on range reopens, and zero bytes read across a revocation. Keep libmpv script loading and external references disabled. See the [backend options](NOTES.md#desktop-playback).

## 5. Runtime behavior

- SQLite (WAL and FTS5) stores all three universes in one schema. JSON backup import is limited to 32 MiB. Downloads bind the media item, provider item and destination. Partial-file resume requires the recorded strong ETag. Media deletion records pending file cleanup in the same transaction.
- The queue exposes effective playback order and stable entry IDs. Shuffle is reversible. Preload the next item after a short debounce, cancel on rapid skips, and reuse resolved streams only within their expiry. Retry a recoverable mid-track failure once from the reached position. Revocation and policy denial stop recovery.
- Load IDs scope transport events, backend confirmation and playhead samples. SQLite progress writes run off the playback actor. Catalog requests fan out across active providers and return in deterministic order.
- Artwork requests share in-flight work per activation and use a bounded disk cache. The existing Rust palette extractor is available to the engine. UI controls follow the fixed [Zinc and Graphite tokens](DESIGN.md#color-tokens).
- Home, Library, Player and Queue have separate snapshots. `SnapshotObserver` reports the changed kind and version so the UI can read only the affected scope. The playhead has a separate 4 Hz update path.

## 6. Milestones

| Milestone | Status | Exit criteria |
| --- | --- | --- |
| M0 · Workspace and contracts | Complete | Pinned Nix shell and plugin contract, verified Wasm host, UniFFI bindings, Android stream bridge and debug APK. |
| M1 · Media engine | Complete | Shared library and playback coordinator, signed providers, catalog and matching, resumable downloads, Android Media3 and live desktop libmpv coverage. The Android debug probe exercises signed playback and offline reopening. |
| M2 · CMP foundation, Shell & Player (Android and Desktop) | In progress | Prove generated JNA bindings and `SnapshotObserver` inside the GraalVM CE desktop native image, unify desktop libmpv wiring behind `VehicouleHost`, establish the shared `commonMain` module with Zinc and Graphite themes, ship adaptive Shell & Player (mini-player, full player, queue, lyrics) across Android Media3 and Desktop libmpv, and persist playback session/queue across restarts. |
| M3 · Complete Music v1 (Android and Desktop) | Planned | Add persistent plugin storage and update consent, local file import with metadata tags (Android SAF and desktop file picker) and `app_settings`. Deliver Home, Explore, Library, detail views, Downloads and Sources & Plugins in approved visual slices with full EN/FR localization, desktop OS media controls (`nucleus.media-control`) and release packages (APK, DMG, NSIS, Deb) with LGPL notices and corresponding source. |
| M4 · Music on iOS | Planned | Thin iOS shell (Kotlin/Native with Skiko Metal, `AVAudioSession`, `MPNowPlayingInfoCenter` and system pickers) over the stabilized `commonMain` UI. Reassess native desktop alternatives after launch. |
| M5 · Video | Planned | Video plugins, native desktop video surfaces and Android Media3 with ASS subtitles. |
| M6 · Books | Planned | Book plugins, Readium on Android, desktop EPUB/PDF/CBZ reading and reading while listening to music. |

Update the milestone table when a milestone closes. The [contributor instructions](../AGENTS.md) specify the audit and visual approval gates.
