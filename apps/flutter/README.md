# Flutter compact shell

Use the [Flutter shell](../../README.md#flutter-shell) and the pinned sibling checkout. From this directory run

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib pigeons test
flutter analyze
flutter test
flutter build apk --debug --target-platform android-arm64
(cd android && ./gradlew --project-cache-dir="$PWD/.gradle" -Pkotlin.project.persistent.dir="$PWD/.gradle/kotlin" -Ptarget-platform=android-arm64 :app:testDebugUnitTest --no-daemon)
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

On ARM64 Android, tap Listen or a cover to start playback. The debug build registers ten local synthesized tracks once, without replacing an existing selection. The recordings and artwork come from the Flutter handoff and HomeStudy. Release and profile builds exclude the fixtures. Music Home supports favorites and follows the system theme. Tap or drag the mini-player up to open the player. Swipe-to-stop and sideways track changes on the mini-player are deferred. The ring and timeline share a visual clock driven by host samples. Rust checks the displayed selection and load again before accepting a seek. The lyrics, queue preview and secondary action states are debug-only design studies. Explore, Library, Video and Books are empty until designed. [Google Sans Flex](https://github.com/google/fonts/tree/main/ofl/googlesansflex) is bundled under the [SIL Open Font License](fonts/OFL.txt). Back from Home releases the view while the service can keep playing. The application ID is `org.vehicoule.flutter`, separate from Compose.

After changing the playback schema, regenerate both bindings in the Flutter shell.

```sh
flutter pub run pigeon --input pigeons/playback.dart
dart format lib/playback.g.dart
sed -i 's/[[:blank:]]*$//; ${/^[[:space:]]*$/d;}' android/app/src/main/kotlin/org/vehicoule/flutter/Playback.g.kt
```

For an end-to-end check, set `ANDROID_SERIAL` to a disposable Android 14 emulator in English or French with a fresh install or a paused, unliked selection near the start. Run `python3 test/android_session.py`. It operates the accessible controls, checks Media3 while the UI is away, force-stops the app and verifies the restored favorite and playhead. It leaves the app stopped.

macOS currently checks startup only. Use Xcode's developer tools outside Nix's compiler environment while keeping the shell's Flutter executable.

```sh
env -i HOME="$HOME" USER="$USER" TMPDIR="$TMPDIR" \
  PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v flutter)")" \
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer flutter build macos --debug
open build/macos/Build/Products/Debug/vehicoule.app
```
