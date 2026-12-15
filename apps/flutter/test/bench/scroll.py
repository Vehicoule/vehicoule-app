"""Profile an isolated fixture build. Run inside nix develop .#flutter."""

import argparse
import json
import math
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent


def replace(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise RuntimeError(f"Expected exactly one {old!r} in {path}")
    path.write_text(text.replace(old, new))


def stage(root):
    app = root / "flutter"
    skip = shutil.ignore_patterns("build", ".gradle", ".dart_tool", ".kotlin")
    for folder in ("lib", "fonts", "android", "../android/playback", "../android/gradle"):
        shutil.copytree(APP / folder, app / folder, ignore=skip)
    for name in ("pubspec.yaml", "pubspec.lock"):
        shutil.copy2(APP / name, app / name)
    replace(app / "pubspec.yaml", "dev_dependencies:", "dev_dependencies:\n  integration_test:\n    sdk: flutter")
    android = app / "android"
    gradle = android / "app/build.gradle.kts"
    replace(gradle, 'applicationId = "org.vehicoule.flutter"', 'applicationId = "org.vehicoule.flutter.scrolltest"')
    replace(android / "app/src/main/AndroidManifest.xml", 'android:label="Vehicoule"', 'android:label="Vehicoule Scroll Test"')
    # Only the temporary profile build uses fixture media and prebuilt Rust libraries.
    text = gradle.read_text()
    text = text[:text.index("val rustJniLibs")] + text[text.index("android {"):]
    gradle.write_text(text[:text.index("    sourceSets")] + """
    sourceSets.getByName("profile").apply {
        kotlin.directories.add("src/debug/kotlin")
        assets.srcDir("src/debug/assets")
    }

""" + text[text.index("    compileOptions"):])
    shutil.copytree(APP / "build/app/rust/jniLibs", android / "app/src/main/jniLibs")
    subprocess.run(["flutter", "pub", "get"], cwd=app, check=True)
    # Gradle needs a writable project directory for the SDK plugin under Nix.
    props = (android / "local.properties").read_text().splitlines()
    sdk = Path(next(line.split("=", 1)[1] for line in props if line.startswith("flutter.sdk=")))
    plugin = android / "integration_test"
    shutil.copytree(sdk / "packages/integration_test/android", plugin)
    subprocess.run(["chmod", "-R", "u+w", plugin], check=True)
    with (android / "settings.gradle.kts").open("a") as settings:
        settings.write('\nproject(":integration_test").projectDir = file("integration_test")\n')
    for folder, name in (("integration_test", "scroll_test"), ("test_driver", "scroll_driver")):
        (app / folder).mkdir()
        shutil.copyfile(HERE / f"{name}.dart.tmpl", app / folder / f"{name}.dart")
    return app


def summarize(data):
    budget = data["budget_us"]
    phases = {name: phase["frames"] for name, phase in data["phases"].items()}
    phases["warm"] = phases["warm1"] + phases["warm2"]
    width = max(7, *(len(name) for name in phases))
    print(f"Flutter timings at {data['refresh_rate_hz']:.1f} Hz (budget {budget / 1000:.2f} ms)")
    print(f"{'phase':{width}} {'stage':6} {'frames':>7} {'p50':>6} {'p95':>6} {'p99':>6}  over budget")
    for phase, frames in phases.items():
        for index, name in ((1, "UI"), (2, "raster"), (3, "span")):
            times = sorted(frame[index] for frame in frames)
            values = [times[math.ceil(q * len(times)) - 1] / 1000 for q in (.5, .95, .99)]
            print(f"{phase:{width}} {name:6} {len(times):7}", *(f"{v:6.2f}" for v in values),
                  f"{sum(t > budget for t in times):6}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-d", "--device", required=True)
    args = parser.parse_args()
    output = APP / "build/bench/scroll_frames.json"
    with tempfile.TemporaryDirectory(prefix="vehicoule-scroll-") as tmp:
        app = stage(Path(tmp))
        subprocess.run([
            "flutter", "drive", "--keep-app-running", "--profile", "-d", args.device,
            "--driver=test_driver/scroll_driver.dart", "--target=integration_test/scroll_test.dart",
        ], cwd=app, check=True, env={**os.environ, "BENCH_OUTPUT_DIR": tmp})
        output.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(Path(tmp) / output.name, output)
    summarize(json.loads(output.read_text()))
    print(output)
