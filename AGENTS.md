# Vehicoule

Speak French with the user. Write code, docs, commits and agent handoffs in English.
Work on the requested slice. Use the [Nix shell](README.md) and add tooling to `flake.nix`.

- [Plan](docs/PLAN.md) owns scope, crate boundaries and security (§4). Keep it current. Consume the pinned sibling plugin repository. Never copy its kernel, trust or contract code.
- Rust owns domain state, persistence, network access and playback. See [architecture](docs/ARCHITECTURE.md) for bridge and lifecycle changes. Follow the [Google Rust Style Guide](https://google.github.io/styleguide/rustguide.html), use typed errors and document each unsafe block with `// SAFETY:`.
- Flutter is the next UI. Keep existing hosts working during migration. For UI work read [Design](docs/DESIGN.md). Localize visible text in English and French. Show real Zinc and Graphite screenshots for approval before moving to the next slice.
- Never inspect, reference or reuse archived v1 material. Only previously imported domain test data is allowed.
- Use the relevant [project skill](.agents/skills/) for Flutter UI, profiling, Rust/Dart interop, Android JNI or PR review. Keep probes in test/debug targets or behind `dev-tools`.

## Pull requests and verification

Branch from `origin/main`. Test changed boundaries end to end and races deterministically with synchronization, timeouts and cleanup. Before opening a PR run these gates from the repository root in the default shell.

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

Use [independent review](.agents/skills/code-review/SKILL.md) before opening a PR and for subsequent changes before merging. Push the branch and open a PR against `main`. Never push directly to `main`. Require a clean merge and green CI, CodeQL and quality checks. Before a new milestone, run an independent read-only cross-model audit of the consolidated milestone diff.
