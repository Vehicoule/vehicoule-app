# Product and engineering plan

## 1. Product

Vehicoule organizes local files and optional remote sources into three universes. Music ships first. Video covers films, series and anime with ASS subtitles. Books covers novels, newspapers, manga and comics. The three universes share a library model. The product goal is file import and watched folders in each universe, without an account or app backend. Distribution targets include GitHub Releases, Obtainium and F-Droid.

The Android shell has a compact universe switcher with Home, Explore and Library in each universe. Downloads and Settings are shared. Sources & Plugins lives in Settings and shows a badge when an update needs consent.

| Music destination | Intended user flow |
| --- | --- |
| Home | Offer a playable choice immediately, mix familiar favorites with discovery and attribute provider shelves. |
| Explore | Browse genres, themes and charts, then search tracks, albums, artists, playlists or lyrics in one field across active sources. |
| Library | Open liked tracks, downloads, history or the personal Top 50. Browse playlists, albums, artists and local files. Find saved music through search, pins and recent additions. |
| Player | Play, seek, like, view the effective queue and read synced or plain lyrics, including full-screen lyrics. |

### Android Music Library delivery

The [compact Library design](DESIGN.md#music-library) is a target. M2 delivered the first Library slices exercising playback. M3 owns the complete Music experience.

| Slice | Acceptance boundary |
| --- | --- |
| L0 · Reference | Record three comparable [profile runs](../apps/flutter/test/bench/README.md#library-baseline) before changing runtime behavior. Preserve failed attempts and report existing gate failures. |
| L1 · Library reads | Read a bounded overview and track-only liked pages via the existing Android host. Test invalidation during a read and reattachment without interrupting playback. |
| L2 · First local track | Import one user-selected audio document through SAF on a clean installation. Play, like, restart and restore it without preview IDs. |
| L3 · Hub and liked tracks | Complete that path from the Library tab. Verify empty, sparse, populated and failed reads, including removal and undo. |
| L4 · Listening activity | Preserve repeated plays in paged history. Compare personal Top 50 ranks over adjacent windows of 30 days, six months or one year. |
| L5 · Albums and artists | Share details with Explore, including liked albums, favorite artists and multi-disc navigation. |
| L6 · Playlists | Create, rename, edit, reorder and delete playlists. Preserve duplicate occurrences and reject stale edits atomically. |
| L7 · Local files | Handle individual imports, tree grants, incremental rescans, revoked access and stopping folder tracking without deleting originals. |
| L8 · Downloads | Share transfer management across universes. Distinguish partial files from playable copies. Removing an offline copy preserves the saved item. |
| L9 · Integration | Recheck playback, lifecycle, large collections, localized layouts and performance against L0. Audit the consolidated diff. |

L1–L8 are integrated and the L9 audit covered the consolidated changes through L8.
A clean-install release APK (`5c3522b6`, zero preview tracks) on the physical
Xiaomi 25113PN0EG confirmed SAF folder import, Media3 playback, favorites, real
Rust queue/shuffle/repeat/lyrics, Zinc and Graphite themes, force-stop paused
session restoration without auto-play, incremental folder rescan and scan-failure
recovery, and the shared Downloads screen. End-to-end physical-device
offline-copy download persistence awaits M3's remote plugin installation flow
(covered today by core/Flutter tests and the M1 Android debug probe).

The [three-run comparison](../apps/flutter/test/bench/README.md#comparing-l0-and-l9-runs)
on the Xiaomi 25113PN0EG at 120 Hz covers Home, Explore and the player.
Both L0 (`207a2ab6`) and L9 (`3a3b8270`) exceeded the **1.00 ms UI p95**
target in all 11 interactions. L9 median UI p95 ranged from 1.928 ms for tab
switching to 4.339 ms for Explore scrolling. Median raster misses were three
for Home flings and four for Explore scrolling. Paused idle produced zero
frames. A follow-up 120 Hz profile run at `5c3522b6` after the shared 30 Hz
`ActiveEqualizer` clock reduced `idle_playing` CPU from 42.56% to 36.08% mean
(−15.2%) while keeping `idle_paused` at 0.96% mean (zero stray frames) and
interactive UI p95 between 1.62 ms and 3.28 ms. Keep the per-interaction
1.00 ms target and repeat the same workload after further optimization. Measure
Library separately with its own profile workload.

## 2. Sources and identity

Local files require no provider. Every remote provider is a Wasm plugin. Keep the network idle until the user chooses to install a plugin. The planned first-run setup offers Install all or Not now, so users can continue offline. Catalog browsing, metadata, lyrics and stream resolution use capabilities defined in the sibling plugin contract (v1.1).

A library item has one stable `MediaId`, universe and kind. Search ignores unknown kinds and hits outside the requested universe. Saving or restoring a conflicting identity fails atomically. Likes, playlists, history and progress attach to that ID. A `ProviderRef` identifies an item at a particular source. Remote search hits stay transient until saved. Catalog shelves keep their provider attribution.

Library pins order saved destinations on the hub. They have no effect on provider selection or playback fallback.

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

Flutter is the target UI for Android and desktop. The [Android shell](../apps/flutter/README.md) delivers `app_settings` persistence, persistent plugin management with update consent, artwork caching, unified local and remote search, live Home and Explore shelves, Player release actions (favorites, playlists, offline downloads), individual audio imports, read-only folder tracking with manual rescans and access recovery, album and artist browsing, listening history, shared Downloads, an `ExpandedShell` desktop layout foundation, English and French localization, and release APK packaging. Debug builds include preview music before the first import. macOS has a launch check only. See [architecture](ARCHITECTURE.md) for the transition from Compose and existing host contracts.

## 4. Security invariants

1. **Verify before activation.** The offline pinned root signs `keys.json`. An authorized catalog key signs `index.json`. Verify canonical JSON with strict Ed25519 verification, enforce expiry and monotonic revisions, and persist the three-step crash-safe trust state. Contract, schemas, keys and signed artifacts belong to the independent plugins repository.
2. **Bound Wasm execution.** Before instantiation, reject start sections, undeclared imports, WASI, SIMD, threads, GC, exceptions and oversized memories or tables. Enforce fuel and wall-clock deadlines.
3. **Mediate every remote request.** Plugins, players, downloads, verification audio and artwork use the same HTTP/1.1 egress policy with proxies disabled. Check each redirect against the activation's exact or wildcard host allowlist. Reject loopback, private and link-local addresses and dial the verified IP. Forward only cross-origin-safe headers when the origin changes and refuse cross-origin 307/308 body replay.
4. **Give players opaque sources.** libmpv uses the restricted `vehicoule://` stream callback. Media3 opens host-issued stream tokens through `VehicouleDataSource`. Neither opens remote URLs or sockets. Bind streams to revocable activation grants, check `ResourceIdentity` on range reopens, and zero bytes read across a revocation. Keep libmpv script loading and external references disabled. See the [backend options](ARCHITECTURE.md#desktop-playback).

## 5. Runtime behavior

- SQLite (WAL and FTS5) stores all three universes in one schema. JSON backup import is limited to 32 MiB. Downloads bind the media item, provider item and destination. Partial-file resume requires the recorded strong ETag. Media deletion records pending file cleanup in the same transaction.
- The queue exposes effective playback order and stable entry IDs. Shuffle is reversible. Preload the next item after a short debounce, cancel on rapid skips, and reuse resolved streams only within their expiry. Retry a recoverable mid-track failure once from the reached position. Revocation and policy denial stop recovery.
- Load IDs scope transport events, backend confirmation and playhead samples. SQLite progress writes run off the playback actor. Catalog requests fan out across active providers and return in deterministic order.
- Artwork requests share in-flight work per activation and use a bounded disk cache. The existing Rust palette extractor is available to the engine. UI controls follow the fixed [Zinc and Graphite tokens](DESIGN.md#flutter-color-tokens).
- Home, Library, Player and Queue have separate snapshots. `SnapshotObserver` reports the changed kind and version so the UI can read only the affected scope. The playhead has a separate 4 Hz update path.

## 6. Milestones

| Milestone | Status | Exit criteria |
| --- | --- | --- |
| M0 · Workspace and contracts | Complete | Pinned Nix shell and plugin contract, verified Wasm host, UniFFI bindings, Android stream bridge and debug APK. |
| M1 · Media engine | Complete | Shared library and playback coordinator, signed providers, catalog and matching, resumable downloads, Android Media3 and live desktop libmpv coverage. The Android debug probe exercises signed playback and offline reopening. |
| M2 · Android Shell & Player | Complete | Validate Flutter with real Rust playback on Android and a desktop startup check. Deliver Android navigation, mini-player, full player, queue and lyrics in approved slices. Debug previews do not complete the queue or lyrics milestones. Verify Media3 playback and paused session restoration across restarts. |
| M3 · Music v1 on Android | Complete | Persistent plugin storage and update consent, local import with metadata tags via SAF and `app_settings`, artwork pipeline, unified search, live Home/Explore/Player release actions, `ExpandedShell` desktop foundation, English and French localization, and release APK packaging with F-Droid metadata. |
| M4 · Desktop Music | Planned | Deliver Music with Flutter on macOS, Windows and Linux with local file import, libmpv, OS media controls and release packages (DMG, NSIS, Deb) with LGPL notices and corresponding source. |
| M5 · Video | Planned | Video plugins, native desktop video surfaces and Android Media3 with ASS subtitles. |
| M6 · Books | Planned | Book plugins, Readium on Android, desktop EPUB/PDF/CBZ reading and reading while listening to music. |

iOS, Web/PWA and FreeBSD are uncommitted options.

Update the milestone table when a milestone closes. The [contributor instructions](../AGENTS.md) specify the audit and visual approval gates.
