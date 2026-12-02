# Technical Notes & Field Invariants

Short, high-signal engineering notes captured during implementation so future milestones (M2 Desktop Exact, M3 Android, M4 Video) do not accidentally regress subtle invariants. Keep `AGENTS.md` lean and transversal; put crate-specific gotchas here.

## Tokio & State Channels (`vehicoule-core`)

- **Always use `watch::Sender::send_replace()`, never `send()`**: `tokio::sync::watch::Sender::send()` is a silent no-op when `receiver_count() == 0`. Snapshots (`SnapshotHub`) and playhead ticks (`PlayheadSnapshot`) must use `send_replace()` so synchronous getters (`*_snapshot()`) always observe the latest state even before a UI view subscribes.
- **Double-guard `test-support` loopback bypasses**: Cargo feature unification can enable optional features across workspace crates. Any loopback/private-IP test bypass in `vehicoule-egress` must stay behind `#[cfg(any(test, all(feature = "test-support", debug_assertions)))]` so `--release` binaries can never compile it (verified by `cargo check --workspace --release`).

## Plugin Host & UniFFI Boundary (`vehicoule-plugins-host`, `vehicoule-ffi`)

- **Dedicated off-Tokio dispatcher thread for UniFFI `callback_interface`**: `PlatformPlayerBridge` callbacks (`on_load`, `on_play`, etc.) must run on a single-consumer FIFO OS thread (`crates/vehicoule-ffi/src/bridge.rs`), never on Tokio worker threads. Calling Kotlin/Swift synchronously from a Tokio worker risks immediate `Cannot start a runtime from within a runtime` panics if the callback re-enters a `tokio.block_on(...)` host method and stalls the 2-worker Tokio pool.
- **Opaque `stream_token` across FFI (`docs/PLAN.md` §4.4)**: `FfiPlaybackSource::RemoteStream` carries a host-minted UUID `stream_token` (resolved via `VehicouleHost::open_playback_stream`), never a raw resolved stream URL, enforcing §4.4 structurally at the FFI boundary.
- **Typed error enums in snapshots**: Expose `FfiPlayerError` (not `Option<String>` and not `uniffi::Error` exceptions) on `FfiPlayerSnapshot` so Exact/Compose state stays immutable and localized (`AGENTS.md` §4).
- **Atomic `(egress, grant)` lookup**: Always fetch `(EgressClient, GrantToken)` under a single lock (`PluginRuntime::egress_and_grant_for`) so concurrent plugin reactivation cannot pair an `EgressClient` from one slot with a `GrantToken` from another.
- **Pinned sibling `vehicoule-plugins` revision**: `VEHICOULE_PLUGINS_REV` at repo root records the canonical 40-character commit SHA shared by local sibling checkouts (`../vehicoule-plugins`) and every GitHub Actions job in `.github/workflows/ci.yml` (verified mechanically in `lint-and-security`), preventing silent contract/trust drift when `vehicoule-plugins/main` advances.

## LGPL `libmpv 0.42` (`vehicoule-playback-desktop`)

- **Runtime `libloading`**: `vehicoule-playback-desktop` dynamically loads `libmpv` at runtime (via `LIBMPV_LGPL_DIR` / standard library paths) so Linux CI without `libmpv-dev` builds and runs all unit tests, while `nix develop --profile .nix/dev` executes real `libmpv 0.42` integration tests.
- **`0.42` hardening options**:
  - Top-level `protocol_whitelist` does not exist in `0.42` (`-5` / `MPV_ERROR_OPTION_NOT_FOUND`). Set `stream-lavf-o=protocol_whitelist=vehicoule` and `demuxer-lavf-o=protocol_whitelist=vehicoule` (alongside `access-references=no`, `load-unsafe-playlists=no`, `sub-auto=no`, `audio-file-auto=no`, `cover-art-auto=no`, `config=no`, `load-scripts=no`).
  - `osc=no` and `ytdl=no` return `-5` on our stripped LGPL build (no Lua/OSC compiled in) and must be applied as best-effort optional options.

## Concurrency, Seams & End-to-End Checklist

- **Parallel invocations on same/different keys**: scope derived filesystem/cache resources by canonical ID (never user-supplied filename alone) and enforce mutual exclusion on both ID and derived path; test concurrent calls deterministically with `Barrier`.
- **Generation-bumped cancellation**: every `Stop`, `ClearQueue`, `Cancel`, route change, or view teardown must bump a monotonic generation counter (in addition to aborting/cancelling tasks) so already-queued async completions, stale search responses, or view fetches are rejected before mutating state or calling backends.
- **Single-lock / `BEGIN IMMEDIATE` atomic read-modify-write**: guard file persistence (`TrustStateStore`: mutex + unique temp file + `sync_all` + `rename`) and SQLite lookup-then-upsert (`BEGIN IMMEDIATE`, never silently rebinding `provider_refs.media_id`) atomically so older/concurrent writes cannot roll back revisions or split identities.
- **Full invalidation on replace and delete**: replacing or deleting a plugin, item, or account must invalidate all derived caches (`StreamUrlCache`), opaque tokens (`FfiPlaybackBackend`), grants, and active subscriptions identically to explicit deactivation.
- **Producer-to-consumer end-to-end seams**: whenever a module writes a table, file, snapshot, or event (e.g., `downloads` -> `PlaybackCoordinator::resolve_item`, or typed `last_error` -> UI), add an integration test proving the real downstream consumer reads that exact source of truth end-to-end.
- **UI task lifecycles (Exact & Compose)**: bind view-scoped async tasks to screen/controller cancellation tokens and guard every UI state write with request/route generation checks so rapid navigation or typing never flashes stale results or leaks tasks.

## Expo Exact & macOS 27 (`desktop/` & Android)

- **Pinned `../exact` revision**: `11d1dd287352d7efd422e6569af4fef314a0fadf` (aligned on `rusqlite 0.41.1` / `libsqlite3-sys 0.39.1`, verified on macOS 27 and Android ARM64). Keep `desktop/` (pure Rust `vehicoule-desktop` library) in the root Cargo workspace for Linux CI, and exclude `desktop/app/` (the Expo Exact app referencing `../exact`) from the root workspace.
- **Link against `apple-sdk_27` in `flake.nix` (`buildInputs`, not `packages`)**: Nixpkgs' default `aarch64-darwin` shell links with `apple-sdk-14.4`, which forces macOS 26/27 AppKit into pre-Tahoe compatibility chrome. Putting `pkgs.apple-sdk_27` in `mkShell.buildInputs` sets host `SDKROOT` to SDK `27.0` while keeping `minos 14.0`, and wrapping `swift`/`xcrun` in the local shim toward `/Applications/Xcode.app/Contents/Developer` ensures Exact's Swift host links cleanly at `sdk 27.x / minos 14.0`. Verify with `otool -l <binary> | grep -A5 LC_BUILD_VERSION`.
- **`rusqlite` version alignment (`0.41.1`)**: `expo/exact`'s workspace depends on `rusqlite 0.41.1` (`libsqlite3-sys 0.39.1`). Keeping `Cargo.toml` on `rusqlite = "0.41.1"` prevents Cargo `links = "sqlite3"` build failures when linking `vehicoule-core` into Exact `data/` crates.
- **Native macOS 27 controls first (never hand-roll CSS chrome)**:
  - Use edge-to-edge split layout (flush `.sidebar` frosted glass via `backgroundMaterial="sidebar"` / `navigationSplit`, crisp `1px` `-exact-separator` dividers, full-bleed content canvas and integrated right inspector — **zero `10 px` outer grey frame and zero floating white card boxes**).
  - Use native Exact controls: `header` (toolbar with large title + native pill `input type="search"` + `buttonStyle="glass"` Liquid Glass controls), `role="radiogroup"` / `role="tablist"` (`NSSegmentedControl`), native `list` rows, SF Symbols (`symbol:sf/...` on Apple), native `⌘,` Settings window (`link href="/settings" aria-keyshortcuts="Meta+,"`), and `backgroundMaterial="glass"` for the floating Liquid Glass mini-player capsule when the right inspector is collapsed.
- **Zero-network artwork via `app:/cache/` (not `file://`, not `https://`, not base64 lists)**: Exact's `RasterInput.swift` refuses `file://`, and §4 forbids `https://` in `<image>`. Write cached artwork from `vehicoule-core::ArtworkCache` into Exact's `app:/cache/artwork/` directory and render `<image src="app:/cache/artwork/...">` so ImageIO decodes directly from disk without stuffing 100 base64 strings into JSON snapshots or inflating `phys_footprint`.
- **Exact `Contract` & `forma` compiler invariants**:
  - The **first component** in `app.contract` is the root (only it may declare `persist` state).
  - `nav`, `main`, `aside`, and `box` default to `display: block` — add `display="flex" flex-direction="column"` explicitly when using flex alignment. `<button>` centers text by default; set `text-align="left" align-items="flex-start"` on clickable row labels.
  - Keep numeric attributes unquoted (`font-weight=600`), write borders as `border-width=1 border-color="..."`, and pass **only string literals** to `t("key")` (dispatch from a typed Rust error code inside `app.contract`).
  - `contrast` is a reserved system trait in `app.forma` (`when contrast=more:`); multi-axis guards are space-separated (`when a=1 b=2:`); an axis `under scheme=dark` activates when `color-scheme="dark"` is set.
  - Exact natively resolves dynamic `light-dark(#LIGHT, #DARK)` strings on `background-color`, `color`, and `accent-color` — emit WCAG-clamped pairs directly from `vehicoule-core` so Light/Dark switches are instant with zero polling.
- **Playhead & event sync**: keep the 4 Hz playhead resource tiny (`task every(250, tick)` only while playing, reading `PlaybackCoordinator::playhead_watch()`). Always read mutable state (`liked`, playlists, downloads) from SQLite or fresh snapshots, never stale queue clones.
- **No silent `NullBackend` in production & no duplicated gateways**: `DesktopHost::open` must propagate `MpvPlaybackBackend::new` errors rather than silently muting audio via `NullBackend`; share `PluginRuntimeGateway` via `crates/vehicoule-plugin-gateway`.
- **Full checklist**: read `.agents/skills/exact-craft/SKILL.md` (and `../exact/docs/start-here.md` + `../exact/apps/ui-gallery/app.contract` + `../exact/apps/shelf/app.contract`) before creating or modifying Exact screens, `app.contract`, `data/` bridges, or host bundles.
