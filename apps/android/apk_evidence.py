"""Record the JNI build inputs, then verify the actual contents of an ARM64 APK."""

import argparse
import hashlib
import json
import os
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
    expected = {"assets/" + path.relative_to(assets).as_posix(): path
                for path in assets.rglob("*") if path.is_file()}
    if not expected:
        raise ValueError("Missing debug fixture corpus")
    names = archive.namelist()
    if variant in ("flutter-debug", "benchmark-profile"):
        for name, path in expected.items():
            if names.count(name) != 1 or archive.read(name) != path.read_bytes():
                raise ValueError(f"Missing, duplicate or changed fixture: {name}")
        return len(expected)
    if any(n in expected or (n.startswith("assets/") and n.endswith(".mp3")) for n in names):
        raise ValueError(f"Unexpected debug fixture in {variant}")
    return 0


def inspect_apk(apk, variant, library, native, assets=ASSETS):
    raw = library.read_bytes()
    if sha256(raw) != native["library_sha256"]:
        raise ValueError("JNI input no longer matches the build record")
    with apk.open("rb") as stream:
        apk_sha = hashlib.file_digest(stream, "sha256").hexdigest()
        with zipfile.ZipFile(stream) as archive:
            entries = [n for n in archive.namelist() if n.startswith("lib/")
                       and n.endswith("/" + LIBRARY.name)]
            if entries != [ENTRY]:
                raise ValueError(f"Expected exactly one {ENTRY}, got {entries}")
            packaged = archive.read(ENTRY)
            fixtures = check_fixtures(archive, variant, assets)
    if packaged == raw:
        packaging = "identity"
    elif packaged == stripped_bytes(raw):
        packaging = f"NDK {NDK} llvm-strip --strip-unneeded"
    else:
        raise ValueError(f"{apk}: packaged JNI differs from both raw and NDK-stripped build")
    # NDK stripping removes the symbol table required by uniffi-bindgen.
    # Check the same immutable bytes we just proved produce this APK entry.
    verify_bindings(raw)
    return {
        "schema": 1, "variant": variant, "apk_sha256": apk_sha, "native": native,
        "bindings_input_sha256": sha256(raw), "packaging": packaging,
        "packaged_sha256": sha256(packaged),
        "fixture_count": fixtures,
    }


def check_apk(variant):
    if variant == "compose-debug":
        build = ROOT / "apps/android/app/build"
        apk = build / "outputs/apk/debug/app-debug.apk"
    else:
        build = FLUTTER / "build/app"
        apk = build / "outputs/flutter-apk" / f"app-{variant.split('-')[1]}.apk"
    jni = build / "rust/jniLibs"
    native = check_prebuilt(jni, source_info())
    result = inspect_apk(apk, variant, jni / LIBRARY, native)
    receipt(apk).write_text(json.dumps(result, indent=2) + "\n")
    print(receipt(apk).read_text())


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
        check_apk(args.variant)


if __name__ == "__main__":
    main()
