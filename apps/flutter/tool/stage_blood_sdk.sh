#!/bin/sh
# Stages prebuilt Vehicoule Blood SDK native libraries into the built macOS
# app bundle, or builds an opt-in side-by-side Android Blood APK without
# touching android/app/src or git-tracked files.
#
# Usage:
#   sh tool/stage_blood_sdk.sh macos [Debug|Profile|Release]
#   sh tool/stage_blood_sdk.sh android-apk [debug|profile|release]
#
# Environment:
#   VEHICOULE_BLOOD_SDK_DIR  Path to sdk/dist (default: ../../../../vehicoule-blood/sdk/dist)
set -eu

fail() {
    echo "error: $*" >&2
    exit 1
}

platform=${1:-macos}
config=${2:-}

tool_dir=$(cd "$(dirname "$0")" && pwd)
flutter_dir=$(cd "$tool_dir/.." && pwd)
sdk_dir=${VEHICOULE_BLOOD_SDK_DIR:-"$tool_dir/../../../../vehicoule-blood/sdk/dist"}

case "$platform" in
    macos)
        config=${config:-Debug}
        case "$config" in
            Debug|Profile|Release) ;;
            *)
                fail "unsupported macOS build configuration '$config' (expected Debug, Profile, or Release)"
                ;;
        esac

        macos_sdk="$sdk_dir/macos"
        [ -d "$macos_sdk" ] || fail "Blood SDK macOS directory not found at $macos_sdk (set VEHICOULE_BLOOD_SDK_DIR)"

        app_dir="$flutter_dir/build/macos/Build/Products/$config/vehicoule.app"
        [ -d "$app_dir" ] || fail "macOS app bundle not found at $app_dir (run 'flutter build macos --debug --no-pub' first)"

        frameworks_dir="$app_dir/Contents/Frameworks"
        mkdir -p "$frameworks_dir"

        libs="libvehicoule_blood.dylib libvehicoule_owner.dylib libvehicoule_providers.dylib"

        for lib in $libs; do
            src="$macos_sdk/$lib"
            [ -f "$src" ] || fail "missing SDK library: $src"
            dst="$frameworks_dir/$lib"
            cp -f "$src" "$dst"
            chmod 0755 "$dst"
            install_name_tool -id "@loader_path/$lib" "$dst"
        done

        # Ensure libvehicoule_owner.dylib resolves libvehicoule_blood.dylib via @loader_path.
        owner_dst="$frameworks_dir/libvehicoule_owner.dylib"
        blood_dep=$(otool -L "$owner_dst" | awk '/libvehicoule_blood\.dylib/ { print $1; exit }')
        if [ -n "$blood_dep" ] && [ "$blood_dep" != "@loader_path/libvehicoule_blood.dylib" ]; then
            install_name_tool -change "$blood_dep" "@loader_path/libvehicoule_blood.dylib" "$owner_dst"
        fi

        # Ad-hoc sign staged frameworks cleanly for Apple Silicon / macOS execution.
        for lib in $libs; do
            codesign --force --sign - --timestamp=none "$frameworks_dir/$lib"
        done

        # Re-sign the app bundle preserving its existing entitlements so adding
        # frameworks never invalidates the bundle signature or strips sandbox grants.
        entitlements_tmp=$(mktemp)
        trap 'rm -f "$entitlements_tmp"' EXIT
        if codesign -d --entitlements - --xml "$app_dir" >"$entitlements_tmp" 2>/dev/null && [ -s "$entitlements_tmp" ]; then
            codesign --force --sign - --timestamp=none --entitlements "$entitlements_tmp" "$app_dir"
        else
            codesign --force --sign - --timestamp=none "$app_dir"
        fi

        echo "ok: staged Blood SDK frameworks into $frameworks_dir"
        ;;
    android-apk)
        mode=${config:-debug}
        case "$mode" in
            debug|profile|release) ;;
            *)
                fail "unsupported Android build mode '$mode' (expected debug, profile, or release)"
                ;;
        esac

        android_sdk=$(cd "$sdk_dir/android-arm64" 2>/dev/null && pwd) ||
            fail "Blood SDK Android arm64 directory not found at $sdk_dir/android-arm64 (set VEHICOULE_BLOOD_SDK_DIR)"

        for lib in libvehicoule_blood.so libvehicoule_owner.so libvehicoule_providers.so; do
            [ -f "$android_sdk/$lib" ] || fail "missing SDK library: $android_sdk/$lib"
        done

        live_flag=""
        if [ "${VCP_LIVE:-1}" = "1" ]; then
            live_flag="--dart-define=VEHICOULE_PROVIDER_LIVE=true"
        fi
        sign_flag=""
        if [ "$mode" = "release" ]; then
            sign_flag="-PvehicouleUseDebugSigningForRelease=true"
        fi
        # shellcheck disable=SC2086
        exec env -C "$flutter_dir" flutter build apk "--$mode" \
            --target-platform android-arm64 \
            --no-pub \
            --dart-define=VEHICOULE_HOST=blood \
            $live_flag \
            "-PvehicouleBloodSdk=$android_sdk" \
            -PvehicouleAppIdSuffix=.blood \
            $sign_flag
        ;;
    *)
        echo "usage: sh tool/stage_blood_sdk.sh {macos [Debug|Profile|Release] | android-apk [debug|profile|release]}" >&2
        exit 2
        ;;
esac
