# Vehicoule

Vehicoule is a local-first media app for your own files and sources you choose to install. It requires no account or application backend. Music ships first, followed by Video and Books.

The Rust engine already supports library search, playlists, signed provider plugins, playback and resumable downloads. Android has a compact navigation shell and a Media3 playback service. The shell opens the universe menu, search field and Settings. Destination content and search results come with Music v1. Desktop has a Rust playback host backed by libmpv. The current focus is Shell & Player on Android, followed by the rest of Music v1. The Desktop UI decision comes later.

## Build the Android debug app

The development flake currently targets Apple Silicon macOS. From the app repository root, enter the pinned Nix shell. Cargo expects the independent plugins repository beside this checkout. For a fresh workspace, run:

```sh
mkdir -p .nix
nix develop --profile .nix/dev
git clone https://github.com/Vehicoule/vehicoule-plugins.git ../vehicoule-plugins
git -C ../vehicoule-plugins switch --detach "$(cat VEHICOULE_PLUGINS_REV)"
cargo check --workspace
(cd apps/android && gradle :app:assembleDebug --no-daemon)
```

With an existing sibling checkout, verify its HEAD against [the pinned revision](VEHICOULE_PLUGINS_REV) before building. Gradle builds the Rust library for `arm64-v8a` and writes the APK to `apps/android/app/build/outputs/apk/debug/app-debug.apk`. The [contributor instructions](AGENTS.md) list the full verification suite.

## Verify the Desktop native bridge (optional prototype)

On Apple Silicon, use the same pinned Nix shell and plugins checkout:

```sh
gradle -p apps/desktop -PffiProbe createGraalvmNativeDistributable --no-daemon
apps/desktop/build/compose/binaries/main/graalvm-app/VehicouleFfiProbe.app/Contents/MacOS/VehicouleFfiProbe --verify-ffi
```

The opt-in probe builds the host library and generates its Kotlin bindings together. The packaged executable opens the Desktop host with libmpv and a temporary `library.db`, then checks that a Library snapshot published by Rust reaches the Kotlin observer with the expected version.

## Project guide

| To find | Read |
| --- | --- |
| Product scope, crate ownership, security guarantees and milestone status | [Project plan](docs/PLAN.md) |
| Zinc and Graphite tokens, component states and adaptive layouts | [Design language](docs/DESIGN.md) |
| Android UI direction and Desktop prototype results | [UI decision record](docs/UI-DECISION.md) |
| Playback, persistence and FFI integration details | [Engineering notes](docs/NOTES.md) |
| Task-specific skills and verification | [Contributor instructions](AGENTS.md) |
