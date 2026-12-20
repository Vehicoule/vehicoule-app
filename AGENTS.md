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
(cd apps/android && gradle :app:testDebugUnitTest :playback:testDebugUnitTest :shared:testAndroidHostTest :app:assembleDebug --no-daemon)
apps/android/build-rust-ffi.sh verify
```

For Flutter changes, also run these gates from `apps/flutter` in the [Flutter shell](README.md#flutter-shell) (release APKs must exclude `android/app/src/debug/assets` fixtures, enforced in [CI](.github/workflows/ci.yml)).

```sh
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test pigeons
flutter analyze --no-pub
flutter test --no-pub
python3 test/android_session_test.py
python3 -m unittest discover -s test/bench -p '*_test.py'
flutter pub run pigeon --input pigeons/playback.dart
dart format lib/playback.g.dart
sed -i 's/[[:blank:]]*$//; ${/^[[:space:]]*$/d;}' android/app/src/main/kotlin/org/vehicoule/flutter/Playback.g.kt
git diff --exit-code -- lib/playback.g.dart android/app/src/main/kotlin/org/vehicoule/flutter/Playback.g.kt
test -z "$(git ls-files --others --exclude-standard -- lib android/app/src)"
flutter build apk --debug --target-platform android-arm64 --no-pub
flutter build apk --release --target-platform android-arm64 --no-pub
python3 test/bench/scroll.py --stage-check
python3 test/bench/library_profile.py --stage-check
(cd android && ./gradlew --project-cache-dir="$PWD/.gradle" -Pkotlin.project.persistent.dir="$PWD/.gradle/kotlin" -Ptarget-platform=android-arm64 :app:testDebugUnitTest --no-daemon)
```

Use [independent review](.agents/skills/code-review/SKILL.md) before opening a PR and for subsequent changes before merging. Push the branch and open a PR against `main`. Never push directly to `main`. Require a clean merge and green CI, CodeQL and quality checks. Before a new milestone, run an independent read-only cross-model audit of the consolidated milestone diff.
