# Working on Vehicoule

Write repository content, identifiers, commits and agent-to-agent work in English. Speak French with the user.

## Sources and boundaries

- Follow the [plan](docs/PLAN.md) for product scope, crate dependency directions, security invariants (§4) and milestone order. Keep it current and never weaken the security invariants. The [design guide](docs/DESIGN.md) owns UI tokens and behavior. The [UI decision record](docs/UI-DECISION.md) separates current targets from experiments. Milestones describe scope across tasks. Implement only the requested change.
- Use only the development shell in the [README](README.md). Keep `.nix/dev` as its GC root and add toolchain dependencies in `flake.nix`.
- `../vehicoule-plugins` owns the contract, schemas, trust crates, signed catalog and Wasm plugins. Consume the pinned revision. Never copy its kernel, trust or contract code into this repository.
- Never inspect, open, reference or copy archived v1 code, layouts or screenshots. Only the domain test data already imported here may be used.

## Implementation

- Follow the [Google Rust Style Guide](https://google.github.io/styleguide/rustguide.html). Use typed errors and clear ownership. Minimize `unsafe` and document each use with `// SAFETY:`. Keep related code together. A single-implementation trait needs a real crate or platform boundary. Group large parameter lists into meaningful domain or UI types. Omit unused abstractions and flags. Isolate probes and benchmarks behind `dev-tools`, test targets or Android `src/debug`.
- Compose screens render scoped immutable Rust snapshots and dispatch intents to Rust. Database, plugin execution, downloads, artwork cache and playback state belong in Rust. Keep OS integrations in thin shells and desktop packaging details outside `commonMain`. Use the [engineering notes](docs/NOTES.md) for concurrency and FFI invariants.
- Reuse existing themes, routes, components and formatters. Extract shared code when a second use needs it. The domain emits typed events and errors. Localize every visible string in English (default) and French. Add keys when a screen uses them.
- For Android UI, use stock Material 3 Expressive components and their defaults. Check the resolved API before assuming a component is missing. If the requested behavior needs a custom replacement, explain the limitation and get approval first. A visual fix does not authorize new gestures, transitions or changes on other platforms.
- Deliver Android Shell & Player first, then one or two screens per slice. Get explicit user approval of real Zinc and Graphite screenshots before starting the next slice. Use local media or signed plugin artwork in previews. Upstream samples do not authorize installers, publishing or architecture changes.

## Project skills

Use the relevant skill in `.agents/skills/` when its task applies. Open supporting references only as needed.

- [adaptive](.agents/skills/adaptive/SKILL.md) — Handle a requested window-size, posture or input change.
- [jetpack-compose-performance](.agents/skills/jetpack-compose-performance/SKILL.md) — Diagnose observed recomposition, missed frames or idle CPU.
- [android-jni-security](.agents/skills/android-jni-security/SKILL.md) — Review Android native interop, buffer ownership and callback lifetimes.
- [code-review](.agents/skills/code-review/SKILL.md) — Review a branch or PR against a fixed base using independent reviewers.

## Pull requests and verification

Branch from `origin/main`, keep each change focused on an end-to-end flow, push the branch and open a PR against `main`. Never commit or push directly to `main`. Test each invariant deterministically with channels, timeouts and RAII cleanup. Cover each changed cross-module seam with an end-to-end test. Avoid fixed sleeps.

Run the full gates once before opening the PR, from the repository root inside `nix develop --profile .nix/dev`:

```sh
cargo fmt --all -- --check
cargo check --workspace
cargo check --workspace --release
cargo clippy --workspace --all-targets --locked -- -D warnings
VEHICOULE_REQUIRE_LIVE_LIBMPV=1 cargo test --workspace --locked
cargo test --workspace --doc --locked
shellcheck apps/android/build-rust-ffi.sh
(cd apps/android && gradle :app:testDebugUnitTest :app:assembleDebug --no-daemon)
apps/android/build-rust-ffi.sh verify
```

Use the [parallel review skill](.agents/skills/code-review/SKILL.md) before opening the PR and on changes since review before merging. Exclude generated `Cargo.lock` and `vehicoule_ffi.kt` from the reviewed diff. A PR is ready when it merges cleanly and all required CI, CodeQL and code-quality checks pass. Before starting a new milestone, run an independent read-only cross-model audit of the consolidated milestone diff.
