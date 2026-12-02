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

- **Link against `apple-sdk_27` in `flake.nix` (`buildInputs`, not `packages`)**: Nixpkgs' default `aarch64-darwin` shell links with `apple-sdk-14.4`, which forces macOS 26/27 AppKit into pre-Tahoe compatibility chrome (legacy flat traffic lights and tighter window corners). Putting `pkgs.apple-sdk_27` in `mkShell.buildInputs` sets host `SDKROOT` to SDK `27.0` while keeping `minos 14.0`. Verify with `otool -l <binary> | grep -A5 LC_BUILD_VERSION`.
- **`rusqlite` version alignment (`0.41.1`)**: `expo/exact`'s workspace depends on `rusqlite 0.41.1` (`libsqlite3-sys 0.39.1`). Keeping `Cargo.toml` on `rusqlite = "0.41.1"` prevents Cargo `links = "sqlite3"` build failures when linking `vehicoule-core` into Exact `data/` crates.
- **Borderless macOS 27 window & real `.behindWindow` blur**: set `"display_override": ["window-controls-overlay"]` in the app manifest (`app.json`) so AppKit drops the standard title bar and draws native macOS 27 traffic lights over the sidebar; use `backgroundMaterial="sidebar"` on the root shell for real `.behindWindow` `NSVisualEffectView(.sidebar)` frosted glass (`"ultra-thin"` and `"glass"` use `.withinWindow` and will not blur behind the window).
- **Exact `Contract` syntax invariants**: keep numeric attributes unquoted (`font-weight=600`), use only valid `buttonStyle` tokens (`plain`, `gray`, `tinted`, `filled`, `borderless`, `bordered`, `bordered-tinted`, `bordered-prominent`, `glass`, `prominent-glass`, `clear-glass`, `prominent-clear-glass`), use valid `symbol:<role>` names or `app.forma` icon tokens, and put `box-sizing="border-box"` + `align-items="stretch"` on full-height shells so floating containers stay inset from all four window edges.
- **Playhead & background tasks**: use `task every(250, tick)` (~4 Hz) only while actively playing to poll `vehicoule-core`'s `PlayheadSnapshot` (`watch::Receiver` via `send_replace()`), keeping idle CPU at ~0%.
- **Surgical accent contrast clamping**: always clamp `accent_play`, `accent_progress`, and `accent_indicator` luminance against the effective floating surface (`>= 3.0:1` Standard, `>= 4.5:1` High Contrast) and pick `accent_on_play` (`>= 4.5:1` against `accent_play`). Test extreme dark (`#121014`) and pale yellow (`#FFF3A0`) seeds across Light, Dark, Black OLED, and High Contrast — never test only the `#5B7CFA` fallback.
- **No silent `NullBackend` in production & no duplicated gateways**: `DesktopHost::open` must propagate `MpvPlaybackBackend::new` errors rather than silently muting audio via `NullBackend`; restrict `NullBackend` to headless tests. Never copy-paste `crates/vehicoule-ffi/src/gateway.rs` into `desktop/`; extract a shared gateway once when wiring live plugins.
- **Full checklist**: read `.agents/skills/exact-craft/SKILL.md` before creating or modifying Exact screens, `app.contract`, `data/` bridges, or host bundles.
