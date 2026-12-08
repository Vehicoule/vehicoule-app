#!/usr/bin/env bash
set -euo pipefail

output_dir="${1:?expected Gradle output directory}"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

read -r pinned_revision < VEHICOULE_PLUGINS_REV
if [[ $(git -C ../vehicoule-plugins rev-parse HEAD) != "$pinned_revision" ]]; then
    echo "vehicoule-plugins must be checked out at $pinned_revision" >&2
    exit 1
fi

case "$(uname -s):$(uname -m)" in
    Darwin:arm64)
        library_name=libvehicoule_ffi.dylib
        resource_platform=darwin-aarch64
        ;;
    Linux:x86_64)
        library_name=libvehicoule_ffi.so
        resource_platform=linux-x86-64
        ;;
    Linux:aarch64)
        library_name=libvehicoule_ffi.so
        resource_platform=linux-aarch64
        ;;
    *)
        echo "Desktop FFI builds support macOS arm64 and Linux x86-64/aarch64" >&2
        exit 1
        ;;
esac

target_dir="$PWD/target"
library="$target_dir/release/$library_name"
cargo build --target-dir "$target_dir" --locked --release -p vehicoule-ffi
rm -rf -- "$output_dir/kotlin" "$output_dir/resources"
cargo run --target-dir "$target_dir" --locked -p vehicoule-ffi --features bindgen-cli --bin uniffi-bindgen -- generate \
    --library "$library" --language kotlin --no-format --out-dir "$output_dir/kotlin"

resources_dir="$output_dir/resources/$resource_platform"
mkdir -p "$resources_dir"
cp "$library" "$resources_dir/"
