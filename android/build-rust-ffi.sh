#!/usr/bin/env bash
set -euo pipefail

# Build vehicoule-ffi for Android arm64-v8a and regenerate UniFFI Kotlin bindings.
# Must be run inside `nix develop --profile .nix/dev`.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

mkdir -p android/app/src/main/jniLibs android/app/src/main/java

cargo ndk -t arm64-v8a -o android/app/src/main/jniLibs build -p vehicoule-ffi --release

cargo run -p vehicoule-ffi --features bindgen-cli --bin uniffi-bindgen -- generate \
  --library android/app/src/main/jniLibs/arm64-v8a/libvehicoule_ffi.so \
  --language kotlin \
  --no-format \
  --out-dir android/app/src/main/java
