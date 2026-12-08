# Vehicoule

Local-first, zero-backend media application for **Music**, **Video**, and **Books**, built on a shared Rust core (`vehicoule-core` + `vehicoule-egress` + `wasmi` plugin host + UniFFI `0.33`), **Compose Multiplatform (`1.13`, Material 3 Expressive)** across **Android, iOS, and Desktop** (packaged on Desktop with **Nucleus `3.0.4`** no-AWT Tao windowing and **GraalVM CE 25 `-Os 128m`**), **Media3** on Android, and **LGPL `libmpv 0.42`** on Desktop.

- Architecture, security invariants, and milestone roadmap: [docs/PLAN.md](docs/PLAN.md)
- Visual design language (Neutral Expressive / M3E): [docs/DESIGN.md](docs/DESIGN.md)
- Verified UI benchmark & packaging ADR: [docs/UI-DECISION.md](docs/UI-DECISION.md)
- Engineering rules, crate DAG, and PR/CI workflow: [AGENTS.md](AGENTS.md)
- Signed Wasm plugins, Contract v1.1, and `vehicoule-trust`: [Vehicoule/vehicoule-plugins](https://github.com/Vehicoule/vehicoule-plugins)

## Development Environment

All toolchains (Rust, `cargo-ndk`, `apple-sdk_27`, Android SDK/NDK, Temurin 25, Gradle 9, LGPL `libmpv`) are pinned via Nix (`flake.nix` + `flake.lock`):

```bash
nix develop --profile .nix/dev --command bash -lc '
  cargo check --workspace &&
  cargo clippy --workspace --all-targets -- -D warnings &&
  VEHICOULE_REQUIRE_LIVE_LIBMPV=1 cargo test --workspace &&
  cd apps/android && gradle :app:testDebugUnitTest :app:assembleDebug --no-daemon
'
```
