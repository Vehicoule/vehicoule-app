# Vehicoule

- **Single source of truth**: `docs/PLAN.md` (product, architecture, security invariants, milestones), `docs/DESIGN.md` (shared design language & tokens across Android, iOS, and Desktop), and `docs/UI-DECISION.md` (verified Compose Multiplatform + Nucleus + GraalVM CE decision record). Update them whenever a decision changes.
- **UI work**: See [UI references](docs/UI-REFERENCES.md) for official platform documentation and the upstream skills checked into `.agents/skills/`. Repository architecture, security and toolchain rules take precedence over upstream examples. Do not copy standalone sample architecture or execute upstream setup, publishing, or installer commands just because a skill mentions them.
- **Language**: Everything in the repository is written in English (docs, code, comments, commits, identifiers), and agents/sub-agents work in English. Only the conversation with the user is in French.
- **External repository separation**:
  - `../vehicoule-plugins` is an independent repository owning the plugin contract (`contract/CONTRACT.md`), JSON Schemas, shared Rust contract/trust crates, signed catalog, and Wasm plugins. Never copy plugin kernel/trust/contract code into this repo; consume it through pinned crate/contract versions only.
- **No peeking at v1**: Never inspect, open, reference, or copy code, layouts, or screenshots from `../vehicoule-v1` or any archived v1 repository. Only domain test data (already imported) is ever used.
- **Toolchain**: Nix only (`flake.nix`, pinned by `flake.lock`), never machine-global tools. Enter with `nix develop --profile .nix/dev` (GC root so `nix-collect-garbage` preserves the Android SDK/NDK, `apple-sdk_27`, and LGPL `libmpv`). New tools go into `flake.nix`.

## Anti-Slop Rules (Non-Negotiable)

1. **Strict crate DAG**:
   - `vehicoule-egress` ← standalone (no core/plugins/UI deps)
   - `vehicoule-plugins-host` → `vehicoule-egress` (+ `vehicoule-contract`, `vehicoule-trust` from `../vehicoule-plugins`)
   - `vehicoule-core` → `vehicoule-egress` (+ `vehicoule-contract`). Pure domain; zero UI, zero Wasm engine, zero platform player.
   - `vehicoule-playback-desktop` → `vehicoule-egress`, `vehicoule-core`
   - `vehicoule-plugin-gateway` → `vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-egress`
   - `vehicoule-desktop` (`crates/vehicoule-desktop`) → `vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-plugin-gateway`, `vehicoule-playback-desktop` (platform-agnostic pure-Rust desktop host lib over LGPL `libmpv 0.42`)
   - `vehicoule-ffi` → `vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-plugin-gateway`, `vehicoule-egress` (UniFFI `0.33` facade shared across Android, iOS, and CMP Desktop)
   - `apps/<platform>/` (thin UI & OS media shells with zero business logic in Kotlin/Swift — currently `apps/android/` with Jetpack Compose + Media3 `MediaSessionService` + UniFFI; shared Compose Multiplatform `1.13` UI with Nucleus `3.0.4` Tao + GraalVM CE `-Os 128m` on Desktop lands incrementally in M2)
2. **Simplicity & Rust style**:
   - Follow `rustfmt`, `cargo clippy --workspace --all-targets -- -D warnings`, and the [Google Rust Style Guide](https://google.github.io/styleguide/rustguide.html) (clear ownership, minimal `unsafe` with mandatory `// SAFETY:` comments, idiomatic typed errors).
   - Prioritize **structural simplicity and readability** over artificial line-count golfing (never compress code into unreadable shorthand just to hit a number).
   - No trait/interface with a single implementation unless it defines a real crate or platform boundary.
   - No micro-sharding files, and no parameter-bag functions (> 8–10 parameters means a missing domain/UI state type).
   - One canonical primitive per UI concept (one theme/token source, one route set, one row, one section header, one empty/error state, one duration/byte formatter).
   - No speculative abstractions, no unused feature flags, no dev/smoke/benchmark code in release builds (gate behind `#[cfg(feature = "dev-tools")]` or Android `src/debug`).
3. **UI architecture boundary (Compose Multiplatform `1.13` M3E + Thin Platform Shells)**:
   - **Shared Compose Multiplatform (`commonMain`)** renders screens, adaptive navigation, player views, and Material 3 Expressive tokens from immutable Rust snapshots (`vehicoule-ffi` / reactive `SnapshotObserver`) and dispatches intents back to Rust (strict UDF/MVI). Keep the Kotlin heap tiny (`~3–20 MB` live set); all database, Wasm plugins, egress streams, downloads, artwork cache, and playback state stay in Rust.
   - **Thin platform shells** own only OS-specific integrations: Media3 `MediaSessionService` / Android Auto / SAF / widgets on Android; `AVAudioSession` / `MPNowPlayingInfoCenter` on iOS; **Nucleus `3.0.4`** (no-AWT Tao windowing + native OS integrations + `nucleus.media-control`) compiled with **GraalVM CE 25 (`-Os`, `maxHeapSize = "128m"`)** + LGPL `libmpv 0.42` on Desktop. Never leak platform-specific UI fields into `vehicoule-core`.
   - Keep `commonMain` decoupled from desktop packaging details so Desktop can cleanly adopt Kotlin/Native Desktop (`compose-desktop-native` or a custom Rust `tao`/`accesskit` host) in Phase 2+ once stabilized without rewriting UI screens.
4. **Localization from day 1**:
   - Core/domain emits typed error/event enums, never user-facing English or French prose.
   - UI uses English as the default locale with full French translations; zero hardcoded user-visible strings. Only add translation keys actually used in the current PR (no speculative tables for unbuilt screens).
5. **Incremental UI slices & visual sign-off**:
   - Never dump an entire UI phase or multiple screens in one PR. Build UI in focused, reviewable visual slices with explicit user visual sign-off before starting the next slice: **Shell & Player** → **1–2 screens at a time**.
   - **Zero procedural fake-artwork / demo bloat**: never write procedural PNG/shape generators to preview UI; use real local media/artwork or signed plugin data.
6. **Git, PR & CI workflow (Done means)**:
   - Never commit or push directly to `main` (protected by GitHub rulesets). Always branch off `origin/main` (e.g. `feat/m2-...`, `fix/...`), push the branch, and open a Pull Request targeting `main`.
   - Keep PRs focused and sliced by **end-to-end user flow** rather than isolated modules.
   - Fast local iteration during UI work; run the full workspace verification gates once when ready to open the PR.
   - Focused deterministic tests: one invariant per test, zero fixed sleeps (use `Notify`/channels with timeouts and RAII temp-dir cleanup), plus at least one end-to-end integration test per cross-module seam (e.g., download → offline playback, plugin replace → cache eviction, rapid navigation → stale async response discarded).
   - PR review: run parallel **Standards + Spec + Concurrency & Seams** review (`.agents/skills/code-review/SKILL.md`) before merging, excluding generated files (`Cargo.lock`, `vehicoule_ffi.kt`) from the reviewed diff.
   - Milestone-end audit: before starting the next milestone, run an independent read-only cross-model audit on the consolidated milestone diff.
   - Local gates: `cargo fmt --all -- --check`, `cargo check --workspace`, `cargo check --workspace --release`, `cargo clippy --workspace --all-targets --locked -- -D warnings`, `VEHICOULE_REQUIRE_LIVE_LIBMPV=1 cargo test --workspace --locked`, `cargo test --workspace --doc --locked`, `shellcheck apps/android/build-rust-ffi.sh`, `cd apps/android && gradle :app:testDebugUnitTest :app:assembleDebug --no-daemon`, and `apps/android/build-rust-ffi.sh verify` all pass inside `nix develop --profile .nix/dev`.
   - Remote gates: every required GitHub Actions CI check, CodeQL scan, and code-quality rule on the PR must be green and the PR must be cleanly mergeable into `main` before the work is considered done.
   - Security invariants in `docs/PLAN.md` §4 are never weakened.
