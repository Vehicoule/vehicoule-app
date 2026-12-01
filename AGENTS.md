# Vehicoule

- **Single source of truth**: `docs/PLAN.md` (product, architecture, security invariants, milestones) and `docs/DESIGN.md` (shared design language & tokens across Desktop GPUI and Android Jetpack Compose). Update them whenever a decision changes.
- **Language**: Everything in the repository is written in English (docs, code, comments, commits, identifiers), and agents/sub-agents work in English. Only the conversation with the user is in French.
- **Plugin repository separation**: `../vehicoule-plugins` is an independent repository owning the plugin contract (`contract/CONTRACT.md`), JSON Schemas, shared Rust contract/trust crates, signed catalog, and Wasm plugins. Never copy plugin kernel/trust/contract code into this repo; consume it through pinned crate/contract versions only.
- **No copy-paste from v1**: `../vehicoule-v1` is a read-only historical archive. Never copy code or abstractions from it. Only domain test data (e.g. matching benchmark corpora, TUF vectors) may be imported when explicitly requested by the user.
- **Toolchain**: Nix only (`flake.nix`, pinned by `flake.lock`), never machine-global tools. Enter with `nix develop --profile .nix/dev` (GC root so `nix-collect-garbage` preserves the Android SDK/NDK and LGPL `libmpv`). New tools go into `flake.nix`.

## Anti-Slop Rules (Non-Negotiable)

1. **Strict crate DAG**:
   - `vehicoule-egress` ← standalone (no core/plugins/UI deps)
   - `vehicoule-plugins-host` → `vehicoule-egress` (+ `vehicoule-contract`, `vehicoule-trust` from `../vehicoule-plugins`)
   - `vehicoule-core` → `vehicoule-egress` (+ `vehicoule-contract`). Pure domain; zero UI, zero Wasm engine, zero platform player.
   - `vehicoule-playback-desktop` → `vehicoule-egress`, `vehicoule-core`
   - `vehicoule-ffi` → `vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-egress`
   - `desktop/` (GPUI) → `vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-playback-desktop`
   - `android/` (Jetpack Compose + Media3) → `vehicoule-ffi` only (zero business logic in Kotlin)
2. **Simplicity & Rust style**:
   - Follow `rustfmt`, `cargo clippy --workspace --all-targets -- -D warnings`, and the [Google Rust Style Guide](https://google.github.io/styleguide/rustguide.html) (clear ownership, minimal `unsafe` with mandatory `// SAFETY:` comments, idiomatic typed errors).
   - No trait/interface with a single implementation unless it defines a real crate or platform boundary.
   - No micro-sharding files to game line-count metrics, and no parameter-bag functions (> 8–10 parameters means a missing domain/UI state type).
   - One canonical primitive per UI concept (one token set, one route enum, one row, one section header, one empty/error state, one duration/byte formatter).
   - No speculative abstractions, no unused feature flags, no dev/smoke/benchmark code in release builds (gate behind `#[cfg(feature = "dev-tools")]` or Android `src/debug`).
3. **GPUI upstream discipline**:
   - Desktop consumes GPUI through `gpui-kit` on the upstream `gpui-pre` backend. Never use `gpui-fast`-only APIs (even if shown in `.agents/skills/gpui-kit`) so migrating to standalone `zed-industries/gpui` stays a one-line dependency swap.
4. **Localization from day 1**:
   - Core/domain emits typed error/event enums, never user-facing English or French prose.
   - UI uses English as the default locale with full French translations; zero hardcoded user-visible strings.
5. **Visual sign-off**:
   - Every UI milestone begins with design tokens + 3 reference screens validated visually by the user before building the remaining screens.
6. **Git, PR & CI workflow (Done means)**:
   - Never commit or push directly to `main` (protected by GitHub rulesets). Always branch off `origin/main` (e.g. `feat/m1-core-...`, `fix/...`), push the branch, and open a Pull Request targeting `main`.
   - Focused deterministic tests: one invariant per test, zero fixed sleeps (use `Notify`/channels with timeouts and RAII temp-dir cleanup).
   - PR review: run parallel **Standards + Spec + Concurrency & Seams** review (`.agents/skills/code-review/SKILL.md`) before merging, excluding generated files (`Cargo.lock`, `vehicoule_ffi.kt`) from the reviewed diff.
   - Local gates: `cargo check --workspace`, `cargo check --workspace --release`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `shellcheck android/build-rust-ffi.sh`, and `cd android && gradle :app:testDebugUnitTest :app:assembleDebug --no-daemon` all pass inside `nix develop --profile .nix/dev`.
   - Remote gates: every required GitHub Actions CI check, CodeQL scan, and code-quality rule on the PR must be green and the PR must be cleanly mergeable into `main` before the work is considered done.
   - Security invariants in `docs/PLAN.md` §4 are never weakened.
