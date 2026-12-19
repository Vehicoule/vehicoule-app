"""Record the JNI build inputs, then verify the actual contents of an ARM64 APK."""

import argparse
import hashlib
import json
import os
import re
import shutil
from pathlib import Path
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
FLUTTER = ROOT / "apps/flutter"
ASSETS = FLUTTER / "android/app/src/debug/assets"
ABI = "arm64-v8a"
LIBRARY = Path(ABI) / "libvehicoule_ffi.so"
ENTRY = "lib/" + LIBRARY.as_posix()
NDK = "30.0.16248370"
LOCKS = (
    "Cargo.lock", "flake.lock", "apps/flutter/pubspec.lock",
    "apps/android/gradle/libs.versions.toml",
    "apps/flutter/android/gradle/wrapper/gradle-wrapper.properties",
)
VARIANTS = ("compose-debug", "flutter-debug", "flutter-profile", "flutter-release")
# AOT variants that must never embed debug-only Explore fixtures (benchmark-profile
# intentionally passes VEHICOULE_LOCAL_EXPLORE=true for scroll.py).
# Profile snapshots keep script URI metadata (`package:`/`file:///`) for part files
# in VM service tables even when every symbol is tree-shaken; release strips those too.
FORBIDDEN_AOT_SYMBOLS = (
    b"LocalDebugExploreSource",
    b"debug_catalog.dart",
    b"_editorialOrder",
)
AOT_VARIANT_SYMBOLS = {
    "flutter-profile": (
        b"LocalDebugExploreSource",
        b"_editorialOrder",
    ),
    "flutter-release": FORBIDDEN_AOT_SYMBOLS,
}


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def source_info(repo=ROOT):
    def git(folder, *args):
        return subprocess.check_output(["git", "--no-optional-locks", "-C", folder, *args])

    sibling = repo.parent / "vehicoule-plugins"
    pinned = (repo / "VEHICOULE_PLUGINS_REV").read_text().strip()
    if (git(sibling, "rev-parse", "HEAD").decode().strip() != pinned
            or git(sibling, "status", "--porcelain")):
        raise ValueError("Expected a clean, pinned vehicoule-plugins checkout")
    head = git(repo, "rev-parse", "HEAD").decode().strip()
    # Include staged and unstaged edits and the *contents* of new files. Store
    # only a digest, never the patch or paths from a developer's working tree.
    diff = git(repo, "diff", "--binary", "--no-ext-diff", "--no-textconv", head, "--")
    digest = hashlib.sha256(diff)
    untracked = git(repo, "ls-files", "--others", "--exclude-standard", "-z")
    for name in sorted(untracked.split(b"\0")):
        if name:
            path = repo / os.fsdecode(name)
            content = os.readlink(path).encode() if path.is_symlink() else path.read_bytes()
            digest.update(b"\0" + name + b"\0" + hashlib.sha256(content).digest())
    return {
        "sha": head,
        "dirty": bool(diff or untracked),
        "diff_sha256": digest.hexdigest(),
        "plugins_revision": pinned,
        "locks": {name: sha256((repo / name).read_bytes()) for name in LOCKS},
    }


def receipt(path):
    return path.with_name(path.name + ".evidence.json")


def native_record(jni, source):
    data = (jni / LIBRARY).read_bytes()
    if not data.startswith(b"\x7fELF\x02\x01") or data[16:20] != b"\x03\x00\xb7\x00":
        raise ValueError("Expected a little-endian ELF64 AArch64 shared library")
    return {"schema": 1, "source": source, "abi": ABI, "cargo_profile": "release",
            "library_sha256": sha256(data)}


def record_build(jni, before, after):
    if before != after:
        raise ValueError("Sources changed during the JNI build; rebuild before testing")
    return native_record(jni, after)


def check_prebuilt(jni, source):
    saved = json.loads(receipt(jni).read_text())
    if saved != native_record(jni, source):
        raise ValueError("Missing or stale JNI evidence; rebuild the debug APK")
    return saved


def stripped_bytes(raw):
    # Reproduce AGP's operation on the *build input*. Never strip the APK
    # output for comparison: doing so could hide differences in the archive.
    ndk = Path(os.environ["ANDROID_HOME"]) / "ndk" / NDK
    strip, = ndk.glob("toolchains/llvm/prebuilt/*/bin/llvm-strip")
    with tempfile.TemporaryDirectory() as tmp:
        library = Path(tmp) / LIBRARY.name
        library.write_bytes(raw)
        stripped = Path(tmp) / "stripped.so"
        subprocess.run([strip, "--strip-unneeded", "-o", stripped, library], check=True)
        return stripped.read_bytes()


def verify_bindings(raw):
    with tempfile.TemporaryDirectory() as tmp:
        library = Path(tmp) / LIBRARY
        library.parent.mkdir()
        library.write_bytes(raw)
        subprocess.run([ROOT / "apps/android/build-rust-ffi.sh", "verify", tmp], check=True)


def check_fixtures(archive, variant, assets):
    if variant == "compose-debug":
        return 0
    expected = {}
    forbidden_release = set()
    for path in assets.rglob("*"):
        if not path.is_file():
            continue
        rel = path.relative_to(assets)
        asset_name = "assets/" + rel.as_posix()
        forbidden_release.add(asset_name)
        if any(part.startswith(".") for part in rel.parts):
            continue
        expected[asset_name] = path
    if not expected:
        raise ValueError("Missing debug fixture corpus")
    names = archive.namelist()
    if variant in ("flutter-debug", "benchmark-profile"):
        for name, path in expected.items():
            if names.count(name) != 1 or archive.read(name) != path.read_bytes():
                raise ValueError(f"Missing, duplicate or changed fixture: {name}")
        return len(expected)
    if any(n in forbidden_release or (n.startswith("assets/") and n.endswith(".mp3")) for n in names):
        raise ValueError(f"Unexpected debug fixture in {variant}")
    return 0


def file_sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def badging(apk):
    aapt = Path(os.environ["ANDROID_HOME"]) / "build-tools/37.0.0/aapt2"
    return subprocess.check_output([aapt, "dump", "badging", apk], text=True)


def check_variant(variant, badge, entries):
    # Contract of the pinned SDK and *these* manifests. Profile and release
    # both ship AOT code; they must not be relabelled by swapping filenames.
    package, debuggable, internet, payload = {
        "compose-debug": ("org.vehicoule", True, True, "compose"),
        "flutter-debug": ("org.vehicoule.flutter", True, True, "kernel"),
        "flutter-profile": ("org.vehicoule.flutter", True, True, "aot"),
        "flutter-release": ("org.vehicoule.flutter", False, False, "aot"),
        "benchmark-profile": ("org.vehicoule.flutter.scrolltest", True, True, "aot"),
    }[variant]
    lines = badge.splitlines()
    expected_files = (payload != "compose", payload == "kernel", payload == "aot")
    files = (f"lib/{ABI}/libflutter.so", "assets/flutter_assets/kernel_blob.bin",
             f"lib/{ABI}/libapp.so")
    if (re.findall(r"^package: name='([^']+)'", badge, re.M) != [package]
            or ("application-debuggable" in lines) != debuggable
            or ("uses-permission: name='android.permission.INTERNET'" in lines) != internet
            or tuple(name in entries for name in files) != expected_files):
        raise ValueError(f"APK manifest or payload does not match variant {variant}")
    return {"package": package, "debuggable": debuggable, "internet": internet,
            "payload": payload}


def check_aot_symbols(archive, variant):
    """Scan every lib/*/libapp.so in AOT variants for debug-explore symbols.

    Returns the sorted list of forbidden markers found (empty when clean).
    Raises ValueError when any forbidden symbol appears in the AOT binary.
    """
    markers = AOT_VARIANT_SYMBOLS.get(variant)
    if not markers:
        return []
    found = set()
    for name in archive.namelist():
        if not (name.startswith("lib/") and name.endswith("/libapp.so")):
            continue
        data = archive.read(name)
        for marker in markers:
            if marker in data:
                found.add(marker.decode())
    if found:
        raise ValueError(
            f"Forbidden debug-explore symbols in {variant} libapp.so: {sorted(found)}"
        )
    return []


def check_native_abis(badge, entries):
    # A stray native dependency for a second ABI suffices for Android to
    # advertise it, even when that ABI has no Rust library or Flutter engine.
    native_paths = [name for name in entries if name.startswith("lib/")
                    and not name.endswith("/")]
    matches = [re.fullmatch(r"lib/([^/]+)/[^/]+", path) for path in native_paths]
    if any(match is None for match in matches):
        raise ValueError("Malformed native APK entry")
    abis = sorted({match[1] for match in matches})
    advertised = [line.split()[1:] for line in badge.splitlines()
                  if line.startswith("native-code:")]
    if abis != [ABI] or advertised != [[f"'{ABI}'"]]:
        raise ValueError(f"Expected only APK ABI {ABI}; ZIP ABIs={abis}, badging={advertised}")
    return abis


def inspect_apk(apk, variant, library, native, assets=ASSETS):
    raw = library.read_bytes()
    if sha256(raw) != native["library_sha256"]:
        raise ValueError("JNI input no longer matches the build record")
    # Keep aapt, ZIP extraction and hashing on one snapshot even if a concurrent
    # build replaces the original. Never run extracted code or trust ZIP paths.
    with tempfile.TemporaryDirectory() as tmp:
        snapshot = Path(tmp) / "snapshot.apk"
        shutil.copyfile(apk, snapshot)
        apk_sha = file_sha256(snapshot)
        with zipfile.ZipFile(snapshot) as archive:
            names = archive.namelist()
            entries = [n for n in names if n.startswith("lib/")
                       and n.endswith("/" + LIBRARY.name)]
            if entries != [ENTRY]:
                raise ValueError(f"Expected exactly one {ENTRY}, got {entries}")
            packaged = archive.read(ENTRY)
            fixtures = check_fixtures(archive, variant, assets)
            badge = badging(snapshot)
            abis = check_native_abis(badge, names)
            identity = check_variant(variant, badge,
                                     {item.filename for item in archive.infolist() if item.file_size})
            identity["native_abis"] = abis
            aot_symbols = check_aot_symbols(archive, variant)
    if packaged == raw:
        packaging = "identity"
    elif packaged == stripped_bytes(raw):
        packaging = f"NDK {NDK} llvm-strip --strip-unneeded"
    else:
        raise ValueError(f"{apk}: packaged JNI differs from both raw and NDK-stripped build")
    # NDK stripping removes the symbol table required by uniffi-bindgen.
    # Check the same immutable bytes we just proved produce this APK entry.
    verify_bindings(raw)
    if file_sha256(apk) != apk_sha:
        raise ValueError("APK changed during verification")
    return {
        "schema": 1, "variant": variant, "apk_sha256": apk_sha, "native": native,
        "bindings_input_sha256": sha256(raw), "packaging": packaging, "identity": identity,
        "packaged_sha256": sha256(packaged), "fixture_count": fixtures,
        "aot_debug_explore_symbols": aot_symbols,
    }


def save_record(path, data):
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        record = Path(tmp) / "receipt.json"
        record.write_text(json.dumps(data, indent=2) + "\n")
        record.replace(path)


def read_apk(apk, variant, source):
    record = json.loads(receipt(apk).read_text())
    if (record.get("schema") != 1 or record.get("variant") != variant
            or record.get("identity", {}).get("native_abis") != [ABI]
            or record.get("native", {}).get("source") != source
            or record.get("apk_sha256") != file_sha256(apk)):
        raise ValueError(f"Missing or stale APK evidence for {variant}")
    return record


def check_apk(variant, apk, jni):
    receipt(apk).unlink(missing_ok=True)
    native = check_prebuilt(jni, source_info())
    result = inspect_apk(apk, variant, jni / LIBRARY, native)
    if source_info() != native["source"]:
        raise ValueError("Sources changed during APK verification")
    save_record(receipt(apk), result)
    print(json.dumps(result, indent=2))


def verify_variant(variant):
    if variant == "compose-debug":
        build = ROOT / "apps/android/app/build"
        apk = build / "outputs/apk/debug/app-debug.apk"
    else:
        build = FLUTTER / "build/app"
        apk = build / "outputs/flutter-apk" / f"app-{variant.split('-')[1]}.apk"
    check_apk(variant, apk, build / "rust/jniLibs")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("snapshot")
    record = commands.add_parser("record")
    record.add_argument("jni", type=Path)
    record.add_argument("before", type=Path)
    verify = commands.add_parser("verify")
    verify.add_argument("variant", choices=VARIANTS)
    args = parser.parse_args()
    if args.action == "snapshot":
        print(json.dumps(source_info()))
    elif args.action == "record":
        print(json.dumps(record_build(args.jni, json.loads(args.before.read_text()), source_info())))
    else:
        verify_variant(args.variant)


if __name__ == "__main__":
    main()
