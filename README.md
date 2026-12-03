# Vehicoule

Local-first, zero-backend media application for **Music**, **Video**, and **Books**, built on a shared Rust core (`vehicoule-core` + `vehicoule-egress` + `wasmi` plugin host), a **native shell per OS** paired with **`nsh`** (`longbridge/nsh`) for shared content across **desktop, mobile, and web** (zero JVM on desktop), **LGPL `libmpv`** on Desktop, and **Media3** on Android.

- Architecture, security invariants, and milestone roadmap: [docs/PLAN.md](docs/PLAN.md)
- Visual design language (Neutral Expressive): [docs/DESIGN.md](docs/DESIGN.md)
- Technical field notes and concurrency invariants: [docs/NOTES.md](docs/NOTES.md)
- Engineering rules, crate DAG, and PR/CI workflow: [AGENTS.md](AGENTS.md)
- Signed Wasm plugins, Contract v1.1, and `vehicoule-trust`: [Vehicoule/vehicoule-plugins](https://github.com/Vehicoule/vehicoule-plugins)

## Development Environment

All toolchains (Rust, `bun`, `cargo-ndk`, `apple-sdk_27`, Android SDK/NDK, Temurin 25, Gradle 9, LGPL `libmpv`) are pinned via Nix (`flake.nix` + `flake.lock`):

```bash
nix develop --profile .nix/dev --command bash -lc '
  cargo check --workspace &&
  cargo clippy --workspace --all-targets -- -D warnings &&
  cargo test --workspace &&
  cd android && gradle :app:testDebugUnitTest :app:assembleDebug --no-daemon
'
```
