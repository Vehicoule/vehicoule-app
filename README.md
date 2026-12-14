# Vehicoule

Local-first music, video and books without an account or app backend. Music comes first. The Rust engine supports library search, playlists, signed providers, playback and resumable downloads.

We are moving to Flutter, starting with Android. This checkout still builds the Compose Android shell with Media3 and the desktop prototype with libmpv. The Flutter application and its production bridge are pending.

## Development on Apple Silicon

From the repository root, enter the pinned shell. Cargo expects the plugins checkout beside this repository. For a fresh workspace run

```sh
mkdir -p .nix
nix develop --profile .nix/dev
git clone https://github.com/Vehicoule/vehicoule-plugins.git ../vehicoule-plugins
git -C ../vehicoule-plugins switch --detach "$(cat VEHICOULE_PLUGINS_REV)"
```

For an existing checkout, verify the revision before building.

```sh
test "$(git -C ../vehicoule-plugins rev-parse HEAD)" = "$(cat VEHICOULE_PLUGINS_REV)"
cargo check --workspace
gradle -p apps/android :shared:testAndroidHostTest :app:testDebugUnitTest :app:assembleDebug --no-daemon
gradle -p apps/desktop :shared:desktopTest :test --no-daemon
```

The ARM64 APK is in `apps/android/app/build/outputs/apk/debug/`. Both hosts compile the shared playback adapter against their generated UniFFI bindings.

## Flutter shell

From the repository root use `nix develop .#flutter --profile .nix/flutter` for the optional Flutter SDK alongside the existing tools. Check `flutter --version`. The pinned shell supplies Android API 37.1 and NDK 30. Check the first Android Gradle project against these installed versions before building.

## Project guide

[Scope and security](docs/PLAN.md) · [Architecture](docs/ARCHITECTURE.md) · [Design](docs/DESIGN.md) · [Contributing and verification](AGENTS.md)
