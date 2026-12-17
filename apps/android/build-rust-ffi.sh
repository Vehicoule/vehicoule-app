#!/usr/bin/env bash
set -euo pipefail

# Gradle builds the library. Run this script without arguments to update the checked-in bindings.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

mode="${1:-generate}"
jni_dir="${2:-$ROOT_DIR/apps/android/app/build/rust/jniLibs}"
library="$jni_dir/arm64-v8a/libvehicoule_ffi.so"
bindings_dir="apps/android/playback/src/main/java"

case "$mode" in
    build|generate)
        read -r pinned_revision < VEHICOULE_PLUGINS_REV
        if [[ $(git -C ../vehicoule-plugins rev-parse HEAD) != "$pinned_revision" ]]; then
            echo "vehicoule-plugins must be checked out at $pinned_revision" >&2
            exit 1
        fi
        stage_parent="${TMPDIR:-/tmp}"
        if [[ "$mode" == build ]]; then
            stage_parent="$(dirname "$jni_dir")"
            mkdir -p "$stage_parent" "$jni_dir/arm64-v8a"
        fi
        staging_dir="$(mktemp -d "$stage_parent/vehicoule-ffi.XXXXXXXX")"
        trap 'rm -rf "$staging_dir"' EXIT
        if [[ "$mode" == build ]]; then
            python3 apps/android/apk_evidence.py snapshot > "$staging_dir/source.json"
        fi
        cargo ndk -t arm64-v8a -o "$staging_dir" build -p vehicoule-ffi --release --locked
        staged_library="$staging_dir/arm64-v8a/libvehicoule_ffi.so"
        test -s "$staged_library"
        if [[ "$mode" == build ]]; then
            python3 apps/android/apk_evidence.py record "$staging_dir" "$staging_dir/source.json" > "$staging_dir/native.json"
            mv -f "$staged_library" "$library"
            mv -f "$staging_dir/native.json" "${jni_dir%/}.evidence.json"
            exit 0
        fi
        library="$staged_library"
        ;;
    verify)
        generated_dir="$(mktemp -d)"
        trap 'rm -rf "$generated_dir"' EXIT
        ;;
    *)
        echo "Usage: $0 [build|generate|verify] [jni-output-dir]" >&2
        exit 2
        ;;
esac

cargo run --locked -p vehicoule-ffi --features bindgen-cli --bin uniffi-bindgen -- generate \
  --library "$library" \
  --language kotlin \
  --no-format \
  --out-dir "${generated_dir:-$bindings_dir}"

if [[ "$mode" == verify ]]; then
    diff -u "$bindings_dir/org/vehicoule/ffi/vehicoule_ffi.kt" \
        "$generated_dir/org/vehicoule/ffi/vehicoule_ffi.kt"
fi
