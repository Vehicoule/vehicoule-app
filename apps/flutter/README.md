# Flutter playback slice

Use the [Flutter shell](../../README.md#flutter-shell) and the pinned sibling checkout. From this directory run

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter build apk --debug --target-platform android-arm64
(cd android && ./gradlew --project-cache-dir="$PWD/.gradle" -Pkotlin.project.persistent.dir="$PWD/.gradle/kotlin" -Ptarget-platform=android-arm64 :app:testDebugUnitTest --no-daemon)
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

On an ARM64 Android device, open Vehicoule and tap Daybreak. The three-minute synthesized recording comes from the Flutter handoff (track 0). The app registers it in the private local library once. The mini-player reflects the current Rust selection. Back releases the view while the service can keep playing. The application ID is `org.vehicoule.flutter`, separate from Compose.

For an end-to-end check, set `ANDROID_SERIAL` to a disposable Android 14 emulator in English or French with a fresh install or a paused, unliked selection near the start. Run `python3 test/android_session.py`. It operates the accessible controls, checks Media3 while the UI is away, force-stops the app and verifies the restored favorite and playhead. It leaves the app stopped.

macOS currently checks startup only. Use Xcode's developer tools outside Nix's compiler environment while keeping the shell's Flutter executable.

```sh
env -i HOME="$HOME" USER="$USER" TMPDIR="$TMPDIR" \
  PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v flutter)")" \
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer flutter build macos --debug
open build/macos/Build/Products/Debug/vehicoule.app
```
