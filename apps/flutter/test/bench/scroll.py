"""Profile an isolated fixture build. Run inside nix develop .#flutter."""

import argparse
import json
import math
import os
import shutil
import subprocess
import tempfile
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent
REPO = APP.parent.parent
DEFAULT_MODE = "profile"
DEVICE_PROPS = (
    "ro.product.manufacturer",
    "ro.product.model",
    "ro.build.version.release",
    "ro.build.version.sdk",
    "ro.product.cpu.abi",
    "ro.kernel.qemu",
    "ro.build.characteristics",
    "ro.hardware",
)
EMULATOR_HARDWARE = frozenset({"ranchu", "goldfish", "cutf_cvm"})


def replace(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise RuntimeError(f"Expected exactly one {old!r} in {path}")
    path.write_text(text.replace(old, new))


def utc_now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def git_metadata(repo=REPO, run=subprocess.run):
    def read(*args):
        try:
            proc = run(
                ["git", "-C", str(repo), *args],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
        except (OSError, subprocess.SubprocessError):
            return None
        if proc.returncode != 0:
            return None
        return proc.stdout.strip()

    sha = read("rev-parse", "HEAD")
    short_sha = read("rev-parse", "--short", "HEAD")
    status = read("status", "--porcelain")
    return {
        "sha": sha or None,
        "short_sha": short_sha or (sha[:7] if sha else None),
        "dirty": None if status is None else bool(status),
    }


def device_metadata(device_id, run=subprocess.run):
    cmd = "; ".join(f'echo "{prop}=$(getprop {prop})"' for prop in DEVICE_PROPS)
    props = {}
    try:
        proc = run(
            ["adb", "-s", device_id, "shell", cmd],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if proc.returncode == 0:
            for line in proc.stdout.splitlines():
                key, sep, value = line.partition("=")
                if sep and key in DEVICE_PROPS:
                    cleaned = value.strip()
                    if cleaned:
                        props[key] = cleaned
    except (OSError, subprocess.SubprocessError):
        pass

    emulator = (
        device_id.startswith("emulator-")
        or props.get("ro.kernel.qemu") == "1"
        or "emulator" in props.get("ro.build.characteristics", "").lower()
        or props.get("ro.hardware", "").lower() in EMULATOR_HARDWARE
    )
    info = {"id": device_id, "emulator": emulator}
    if manufacturer := props.get("ro.product.manufacturer"):
        info["manufacturer"] = manufacturer
    if model := props.get("ro.product.model"):
        info["model"] = model
    if release := props.get("ro.build.version.release"):
        info["android_release"] = release
    sdk = props.get("ro.build.version.sdk", "")
    if sdk.isdigit():
        info["sdk_int"] = int(sdk)
    if abi := props.get("ro.product.cpu.abi"):
        info["abi"] = abi
    return info


def enrich_report(data, *, device=None, mode=DEFAULT_MODE, git_info=None, recorded_at=None):
    enriched = dict(data)
    enriched["mode"] = enriched.get("mode") or mode
    enriched["recorded_at"] = recorded_at or enriched.get("recorded_at") or utc_now()
    if git_info is not None:
        enriched["git"] = git_info
    if device is not None:
        enriched["device"] = device
    return enriched


def stage(root, *, run=subprocess.run, offline=False):
    app = root / "flutter"
    skip = shutil.ignore_patterns("build", ".gradle", ".dart_tool", ".kotlin")
    for folder in ("lib", "fonts", "android", "../android/playback", "../android/gradle"):
        shutil.copytree(APP / folder, app / folder, ignore=skip)
    for name in ("pubspec.yaml", "pubspec.lock"):
        shutil.copy2(APP / name, app / name)
    replace(
        app / "pubspec.yaml",
        "dev_dependencies:",
        "dev_dependencies:\n  integration_test:\n    sdk: flutter",
    )
    android = app / "android"
    gradle = android / "app/build.gradle.kts"
    replace(
        gradle,
        'applicationId = "org.vehicoule.flutter"',
        'applicationId = "org.vehicoule.flutter.scrolltest"',
    )
    replace(
        android / "app/src/main/AndroidManifest.xml",
        'android:label="Vehicoule"',
        'android:label="Vehicoule Scroll Test"',
    )
    # Only the benchmark window stays awake, without changing device settings.
    replace(
        android / "app/src/main/kotlin/org/vehicoule/flutter/MainActivity.kt",
        "super.configureFlutterEngine(flutterEngine)",
        "super.configureFlutterEngine(flutterEngine)\n"
        "        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)",
    )
    # Only the temporary profile build uses fixture media and prebuilt Rust libraries.
    text = gradle.read_text()
    text = text[: text.index("val rustJniLibs")] + text[text.index("android {") :]
    gradle.write_text(
        text[: text.index("    sourceSets")]
        + """
    sourceSets.getByName("profile").apply {
        kotlin.directories.add("src/debug/kotlin")
        assets.srcDir("src/debug/assets")
    }

"""
        + text[text.index("    compileOptions") :]
    )
    shutil.copytree(APP / "build/app/rust/jniLibs", android / "app/src/main/jniLibs")
    pub_cmd = ["flutter", "pub", "get"]
    if offline:
        pub_cmd.append("--offline")
    run(pub_cmd, cwd=app, check=True)
    # Gradle needs a writable project directory for the SDK plugin under Nix.
    props = (android / "local.properties").read_text().splitlines()
    sdk = Path(next(line.split("=", 1)[1] for line in props if line.startswith("flutter.sdk=")))
    plugin = android / "integration_test"
    shutil.copytree(sdk / "packages/integration_test/android", plugin)
    run(["chmod", "-R", "u+w", str(plugin)], check=True)
    with (android / "settings.gradle.kts").open("a") as settings:
        settings.write('\nproject(":integration_test").projectDir = file("integration_test")\n')
    for folder, name in (("integration_test", "scroll_test"), ("test_driver", "scroll_driver")):
        (app / folder).mkdir()
        shutil.copyfile(HERE / f"{name}.dart.tmpl", app / folder / f"{name}.dart")
    shutil.copyfile(HERE / "scroll_window.dart", app / "integration_test/scroll_window.dart")
    return app


def _percentile_ms(sorted_us, quantile):
    if not sorted_us:
        return None
    return sorted_us[math.ceil(quantile * len(sorted_us)) - 1] / 1000


def _quantiles(sorted_us):
    return {
        "p50": _percentile_ms(sorted_us, 0.5),
        "p95": _percentile_ms(sorted_us, 0.95),
        "p99": _percentile_ms(sorted_us, 0.99),
    }


def phase_metrics(frames, budget):
    ui = sorted(frame[1] for frame in frames)
    raster = sorted(frame[2] for frame in frames)
    worst = sorted(max(frame[1], frame[2]) for frame in frames)
    span = sorted(frame[3] for frame in frames)
    return {
        "frames": len(frames),
        "UI": {**_quantiles(ui), "misses": sum(t > budget for t in ui)},
        "raster": {**_quantiles(raster), "misses": sum(t > budget for t in raster)},
        "frame": {
            **_quantiles(worst),
            "misses": sum(frame[1] > budget or frame[2] > budget for frame in frames),
        },
        "span": {**_quantiles(span), "over_refresh": sum(t > budget for t in span)},
    }


def format_metadata(data):
    parts = []
    git = data.get("git")
    if isinstance(git, dict):
        sha = git.get("short_sha") or (git["sha"][:7] if git.get("sha") else None)
        if sha:
            dirty = " (dirty)" if git.get("dirty") else ""
            parts.append(f"sha={sha}{dirty}")
    if mode := data.get("mode"):
        parts.append(f"mode={mode}")
    device = data.get("device")
    if isinstance(device, dict):
        label_parts = []
        manufacturer = device.get("manufacturer")
        model = device.get("model")
        if model:
            if manufacturer and not model.lower().startswith(manufacturer.lower()):
                label_parts.append(f"{manufacturer} {model}")
            else:
                label_parts.append(model)
        if device.get("emulator"):
            label_parts.append("(emulator)")
        if dev_id := device.get("id"):
            label_parts.append(f"[{dev_id}]")
        if release := device.get("android_release"):
            sdk = device.get("sdk_int")
            api = f" (API {sdk})" if sdk is not None else ""
            label_parts.append(f"Android {release}{api}")
        if label_parts:
            parts.append("device=" + " ".join(label_parts))
    elif isinstance(device, str) and device:
        parts.append(f"device={device}")
    if recorded_at := data.get("recorded_at"):
        parts.append(f"time={recorded_at}")
    return f"Run: {' '.join(parts)}" if parts else None


def _fmt_ms(value):
    return f"{'-':>6}" if value is None else f"{value:6.2f}"


def format_summary(data):
    budget = data["budget_us"]
    phases = {name: phase["frames"] for name, phase in data["phases"].items()}
    if "warm1" in phases and "warm2" in phases:
        phases["warm"] = phases["warm1"] + phases["warm2"]
    width = max(7, *(len(name) for name in phases)) if phases else 7
    lines = []
    if meta := format_metadata(data):
        lines.append(meta)
    lines.append(f"Flutter timings at {data['refresh_rate_hz']:.1f} Hz (budget {budget / 1000:.2f} ms)")
    lines.append(
        f"{'phase':{width}} {'stage':6} {'frames':>7} {'p50':>6} {'p95':>6} {'p99':>6} "
        f"{'misses':>7}  >1 refresh"
    )
    for phase, frames in phases.items():
        metrics = phase_metrics(frames, budget)
        count = metrics["frames"]
        for stage_name in ("UI", "raster", "frame"):
            row = metrics[stage_name]
            lines.append(
                f"{phase:{width}} {stage_name:6} {count:7} "
                f"{_fmt_ms(row['p50'])} {_fmt_ms(row['p95'])} {_fmt_ms(row['p99'])} "
                f"{row['misses']:7}  {'-':>10}"
            )
        span = metrics["span"]
        lines.append(
            f"{phase:{width}} {'span':6} {count:7} "
            f"{_fmt_ms(span['p50'])} {_fmt_ms(span['p95'])} {_fmt_ms(span['p99'])} "
            f"{'-':>7}  {span['over_refresh']:10}"
        )
    lines.append(
        "Note: misses count frames with UI or raster over budget; "
        "span >1 refresh can overlap without a miss."
    )
    return "\n".join(lines)


def summarize(data):
    print(format_summary(data))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("-d", "--device", help="Android device serial to run the profile benchmark on")
    target.add_argument(
        "--summarize",
        type=Path,
        metavar="JSON",
        help="Summarize an existing scroll_frames.json file offline",
    )
    args = parser.parse_args(argv)

    if args.summarize is not None:
        summarize(json.loads(args.summarize.read_text()))
        return 0

    output = APP / "build/bench/scroll_frames.json"
    with tempfile.TemporaryDirectory(prefix="vehicoule-scroll-") as tmp:
        source = git_metadata()
        app = stage(Path(tmp))
        # The staging package differs from the Kotlin namespace. Let drive read
        # the actual application ID and launch activity from the built APK.
        subprocess.run(
            ["flutter", "build", "apk", "--profile", "--no-pub", "--target-platform=android-arm64",
             "--target=integration_test/scroll_test.dart"],
            cwd=app,
            check=True,
        )
        subprocess.run(
            [
                "flutter",
                "drive",
                "--no-keep-app-running",
                "--use-application-binary=build/app/outputs/flutter-apk/app-profile.apk",
                "--profile",
                "-d",
                args.device,
                "--driver=test_driver/scroll_driver.dart",
                "--target=integration_test/scroll_test.dart",
            ],
            cwd=app,
            check=True,
            env={**os.environ, "BENCH_OUTPUT_DIR": tmp},
        )
        raw = json.loads((Path(tmp) / output.name).read_text())
        enriched = enrich_report(
            raw,
            device=device_metadata(args.device),
            mode=DEFAULT_MODE,
            git_info=source,
            recorded_at=utc_now(),
        )
        output.parent.mkdir(exist_ok=True, parents=True)
        output.write_text(json.dumps(enriched, indent=2) + "\n")
    summarize(enriched)
    print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
