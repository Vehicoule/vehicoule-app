# Flutter compact shell

Use the [Flutter shell](../../README.md#flutter-shell) and the pinned sibling checkout. From this directory run

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib pigeons test
flutter analyze
flutter test
flutter build apk --debug --target-platform android-arm64 --no-pub
python3 ../android/apk_evidence.py verify flutter-debug
(cd android && ./gradlew --project-cache-dir="$PWD/.gradle" -Pkotlin.project.persistent.dir="$PWD/.gradle/kotlin" -Ptarget-platform=android-arm64 :app:testDebugUnitTest --no-daemon)
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

Android APKs support only ARM64. APK verification checks all native library entries and Android's advertised ABI, not just the Rust library. Tap Listen or a cover to start playback. The debug build registers ten local synthesized tracks once, without replacing an existing selection. The recordings and artwork come from the Flutter handoff and HomeStudy. Standard release and profile builds exclude the fixtures. Only the isolated profile benchmark stages them under another application ID (and enables the local Explore preview source via `VEHICOULE_LOCAL_EXPLORE`). Music Home supports favorites and follows the system theme. Music Explore provides five navigation screens (Hub, New Releases, Charts, Moods & Genres, and Category detail) with global and per-country region selection. Tap or drag the mini-player up to open the player. Swipe-to-stop and sideways track changes on the mini-player are deferred. The ring and timeline share a visual clock driven by host samples. Rust checks the displayed selection and load again before accepting a seek. The lyrics, queue preview and secondary action states are debug-only design studies. Library, Video and Books are empty until designed. [Google Sans Flex](https://github.com/google/fonts/tree/main/ofl/googlesansflex) is bundled under the [SIL Open Font License](fonts/OFL.txt). Back from Home releases the view while the service can keep playing. The application ID is `org.vehicoule.flutter`, separate from Compose.

Flutter’s `ExploreCatalogSource` is a UI preview seam. Debug builds and the profile benchmark (`VEHICOULE_LOCAL_EXPLORE=true`) use a deterministic local catalog. Release and standard profile builds use an empty catalog until Rust supplies provider data.

After changing the playback schema, regenerate both bindings in the Flutter shell.

```sh
flutter pub run pigeon --input pigeons/playback.dart
dart format lib/playback.g.dart
sed -i 's/[[:blank:]]*$//; ${/^[[:space:]]*$/d;}' android/app/src/main/kotlin/org/vehicoule/flutter/Playback.g.kt
```

For an end-to-end check, set `ANDROID_SERIAL` **before installing** to a dedicated, unlocked ARM64 Android test device or emulator in English or French. Use only a fresh debug fixture library or a paused fixture near the start. Verify and install the exact debug APK above. The probe requires the installed single-APK SHA-256 to match its current local evidence, checks the top-resumed activity before sending input, and requires one explicitly active matching Media3 session. System pause also requires media buttons to route to this package.

- `python3 test/android_session.py` plays audio, pauses in the background, changes a favorite, seeks and waits for the Rust checkpoint **before** force-stop. It verifies the restored selection, favorite and timestamp, resumes and checks progress. This is orderly restoration, not a crash test.
- `python3 test/android_session.py --abrupt` force-stops after seek confirmation without requesting or waiting for the pre-stop checkpoint. It checks the same expectations but cannot prove that a concurrent write had not already completed. Both probes restore the initial favorite on success and leave the app stopped. A failed trial can leave fixture state changed.

The system exposes a load ID, not a stable library ID. The probe maps the unique title/artist pair to the debug fixture ID in `Sample.kt` and checks it against the collapsed mini-player and live session before and after restart. Missing or ambiguous evidence fails; this is not an identity proof for arbitrary libraries. Run the [profile benchmark](test/bench/README.md) separately.

macOS currently checks startup only. Use Xcode's developer tools outside Nix's compiler environment while keeping the shell's Flutter executable.

```sh
env -i HOME="$HOME" USER="$USER" TMPDIR="$TMPDIR" \
  PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v flutter)")" \
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer flutter build macos --debug
open build/macos/Build/Products/Debug/vehicoule.app
```
