# Product and engineering plan

## 1. Product

Vehicoule organizes local files and optional remote sources into three universes. Music ships first. Video covers films, series and anime with ASS subtitles. Books covers novels, newspapers, manga and comics. All three share a library model, support file import and watched folders, and work without an account or app backend. Distribution targets include GitHub Releases, Obtainium and F-Droid.

Each universe has Home, Explore and Library. Downloads and Settings are shared. Settings houses Sources & Plugins, including updates that need user consent.

| Music destination | Intended user flow |
| --- | --- |
| Home | Resume listening, discover music on device, pick a random library item, browse artists or open a shelf attributed to its catalog plugin. |
| Explore | Browse genres, themes and charts, then search tracks, albums, artists, playlists or lyrics in one field across active sources. |
| Library | Find likes, downloads, history, personal Top 50 and local files. Create, rename and edit playlists. Open the same album, artist or playlist detail view as in Explore. |
| Player | Play, seek, like, view the effective queue and read synced or plain lyrics, including full-screen lyrics. |

## 2. Sources and identity

Local files require no provider. Remote access is opt-in. First-run setup offers to install the signed plugins or continue offline. Catalog browsing, metadata, lyrics and stream resolution use capabilities defined in the sibling plugin contract.

A library item has one stable `MediaId`. Likes, playlists, history and progress attach to that ID. A `ProviderRef` identifies an item at a particular source. Remote search hits stay transient until saved. Catalog shelves keep their provider attribution.

A plugin with both catalog and playback capabilities can resolve its own item directly. For cross-provider matching, local enrichment or fallback, the core ranks eligible providers deterministically using identifiers, metadata, editions, duration and user overrides. Verification-only recovery candidates require a positive acoustic match. Compare against reference audio through policy-checked egress. A missing reference or inconclusive result leaves the item for review.

## 3. Crate ownership

Allowed production dependencies within this workspace are listed below. Names omit the common `vehicoule-` prefix. The sibling crates `contract` and `trust` come from the checkout pinned in [VEHICOULE_PLUGINS_REV](../VEHICOULE_PLUGINS_REV).

| Crate | Responsibility | Workspace dependencies | Sibling crates |
| --- | --- | --- | --- |
| `egress` | HTTP, DNS/IP policy and revocable range streams | — | — |
| `plugins-host` | Signed activation, Wasm preflight, metered wasmi execution and a bounded warm instance pool | egress | contract, trust |
| `core` | SQLite library, matching, catalog, playback coordination, downloads, artwork and snapshots | egress | contract |
| `plugin-gateway` | Connects the core provider interface to the active plugin runtime | core, plugins-host, egress | — |
| `playback-desktop` | libmpv stream callbacks, transport events and verification audio decoding | core, egress | — |
| `desktop` | Composes the desktop Rust host and its playback backend | core, plugins-host, plugin-gateway, playback-desktop | — |
| `ffi` | UniFFI host API, scoped observations, platform callbacks and stream handles | core, plugins-host, plugin-gateway, egress | — |

`apps/android` contains the current Compose bootstrap activity and Media3 shell. Shared Compose screens will render immutable Rust state and dispatch user intents. Platform shells own OS integration. The [UI decision record](UI-DECISION.md) describes the desktop packaging target.

## 4. Security invariants

1. **Verify before activation.** The offline pinned root signs `keys.json`. An authorized catalog key signs `index.json`. Verify canonical JSON with strict Ed25519 verification, enforce expiry and monotonic revisions, and persist the three-step crash-safe trust state. Contract, schemas, keys and signed artifacts belong to the independent plugins repository.
2. **Bound Wasm execution.** Before instantiation, reject start sections, undeclared imports, WASI, SIMD, threads, GC, exceptions and oversized memories or tables. Enforce fuel and wall-clock deadlines.
3. **Mediate every remote request.** Plugins, players, downloads, verification audio and artwork use the same HTTP/1.1 egress policy with proxies disabled. Check each redirect against the activation's exact or wildcard host allowlist. Reject loopback, private and link-local addresses and dial the verified IP. Strip sensitive headers across origins and refuse cross-origin 307/308 body replay.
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
| M2 · Music on Android and Desktop | Next | Prove generated JNA bindings inside the desktop native image. Ship shared Shell & Player first. Add Home, Library, details, Explore, Downloads and Sources & Plugins in approved slices. Complete EN/FR, Android SAF import, desktop media controls and LGPL packaging with notices and corresponding source. |
| M3 · Music on iOS | Planned | Shared UI with Kotlin/Native and Metal, AVAudioSession and system Now Playing. Reassess native desktop alternatives after launch. |
| M4 · Video | Planned | Video plugins, native desktop video surfaces and Android Media3 with ASS subtitles. |
| M5 · Books | Planned | Book plugins, Readium on Android, desktop EPUB/PDF/CBZ reading and reading while listening to music. |

Update the milestone table when a milestone closes. The [contributor instructions](../AGENTS.md) specify the audit and visual approval gates.
