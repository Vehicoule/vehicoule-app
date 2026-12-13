# Vehicoule

Vehicoule is a local-first media app for your own files and sources you choose to install. It requires no account or application backend. Music ships first, followed by Video and Books.

The Rust engine already supports library search, playlists, signed provider plugins, playback and resumable downloads. Android has a compact navigation shell and a Media3 playback service. The shell opens the universe menu, search field and Settings. A restored selection opens in the mini-player. Tap it to view upcoming tracks or read available lyrics. Resume playback to enable seeking. Destination content and search results come with Music v1. Desktop has a Rust playback host backed by libmpv. The current focus is Shell & Player on Android, followed by the rest of Music v1. Compose Multiplatform is the UI framework for Android and Desktop. Desktop Music follows in M4.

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

## Check shared UI and playback

Both apps compile the same playback adapter and its tests against their own UniFFI bindings. Run the common tests on both targets and the adapter suite in both apps.

```sh
gradle -p apps/android :shared:testAndroidHostTest :app:testDebugUnitTest --no-daemon
gradle -p apps/desktop :shared:desktopTest :test --no-daemon
```

## Verify the Desktop native bridge (optional prototype)

On Apple Silicon, use the same pinned Nix shell and plugins checkout:

```sh
gradle -p apps/desktop -PffiProbe createGraalvmNativeDistributable --no-daemon
apps/desktop/build/compose/binaries/main/graalvm-app/VehicouleFfiProbe.app/Contents/MacOS/VehicouleFfiProbe --verify-ffi
```

The opt-in probe builds the host library and generates its Kotlin bindings together. The packaged executable opens the Desktop host with libmpv and a temporary `library.db`, toggles shuffle through the shared player adapter and verifies the Rust snapshot. After the adapter closes, a separate observer checks the version of a Library update.

## Project guide

| To find | Read |
| --- | --- |
| Product scope, crate ownership, security guarantees and milestone status | [Project plan](docs/PLAN.md) |
| Zinc and Graphite tokens, component states and adaptive layouts | [Design language](docs/DESIGN.md) |
| Shared UI boundaries and Desktop prototype results | [UI decision record](docs/UI-DECISION.md) |
| Playback, persistence and FFI integration details | [Engineering notes](docs/NOTES.md) |
| Task-specific skills and verification | [Contributor instructions](AGENTS.md) |
