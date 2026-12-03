#!/usr/bin/env bash
set -euo pipefail

# Build vehicoule-ffi for Android arm64-v8a and regenerate UniFFI Kotlin bindings.
# Must be run inside `nix develop --profile .nix/dev`.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

mkdir -p apps/android/app/src/main/jniLibs apps/android/app/src/main/java

cargo ndk -t arm64-v8a -o apps/android/app/src/main/jniLibs build -p vehicoule-ffi --release

cargo run -p vehicoule-ffi --features bindgen-cli --bin uniffi-bindgen -- generate \
  --library apps/android/app/src/main/jniLibs/arm64-v8a/libvehicoule_ffi.so \
  --language kotlin \
  --no-format \
  --out-dir apps/android/app/src/main/java
