"""Profile an isolated fixture build. Run inside nix develop .#flutter."""

import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent
REPO = APP.parent.parent
sys.path.insert(0, str(REPO / "apps/android"))
import apk_evidence as evidence

DEFAULT_MODE = "profile"
DEFAULT_UI_GATE_MS = 1.0
DEFAULT_IDLE_MAX_FRAMES = 2
DEFAULT_RASTER_GATE_MS = None  # None means derive from budget_us (raster must fit in one frame)
DEFAULT_MAX_FRAME_MISSES = 0
REFRESH_TOLERANCE_HZ = 0.5
INTERACTIVE_PHASES = (
    "first",
    "warm1",
    "warm2",
    "fling",
    "selector",
    "tab_switch",
    "explore_scroll",
    "carousel_fling",
    "open_close",
    "timeline",
    "paused",
)
IDLE_FRAME_PHASES = ("idle_paused",)
PHASES = set(INTERACTIVE_PHASES) | set(IDLE_FRAME_PHASES)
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


def stage(root, *, source, run=subprocess.run, offline=False):
    jni = APP / "build/app/rust/jniLibs"
    native = evidence.check_prebuilt(jni, source)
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
    # The temporary copy sits outside the sibling checkout layout; point the
    # Blood SDK path dependency at the resolved sibling used by this checkout.
    pubspec = app / "pubspec.yaml"
    blood_path = "path: ../../../vehicoule-blood/sdk"
    if blood_path in pubspec.read_text():
        sdk_root = (APP.parents[2] / "vehicoule-blood" / "sdk").resolve()
        replace(pubspec, blood_path, f"path: {sdk_root}")
    android = app / "android"
    gradle = android / "app/build.gradle.kts"
    replace(
        gradle,
        'applicationId = "org.vehicoule.flutter"',
        'applicationId = "org.vehicoule.flutter.scrolltest"',
    )
    replace(
        android / "app/src/main/AndroidManifest.xml",
        'android:label="${appLabel}"',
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
    library = android / "app/src/main/jniLibs" / evidence.LIBRARY
    library.parent.mkdir(parents=True)
    shutil.copyfile(jni / evidence.LIBRARY, library)
    if evidence.file_sha256(library) != native["library_sha256"]:
        raise ValueError("JNI changed while staging")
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
    for helper in ("scroll_window.dart", "scroll_cpu.dart", "scroll_seek.dart", "scroll_selector.dart"):
        shutil.copyfile(HERE / helper, app / "integration_test" / helper)
    return app, native


def _mean_ms(sorted_us):
    if not sorted_us:
        return None
    return (sum(sorted_us) / len(sorted_us)) / 1000


def _percentile_ms(sorted_us, quantile):
    if not sorted_us:
        return None
    return sorted_us[math.ceil(quantile * len(sorted_us)) - 1] / 1000


def _quantiles(sorted_us):
    return {
        "mean": _mean_ms(sorted_us),
        "p50": _percentile_ms(sorted_us, 0.5),
        "p95": _percentile_ms(sorted_us, 0.95),
        "p99": _percentile_ms(sorted_us, 0.99),
    }


def phase_metrics(frames, budget):
    ui = sorted(frame[1] for frame in frames)
    raster = sorted(frame[2] for frame in frames)
    worst = sorted(max(frame[1], frame[2]) for frame in frames)
    span = sorted(frame[3] for frame in frames)
    ui_stats = _quantiles(ui)
    raster_stats = _quantiles(raster)
    return {
        "frames": len(frames),
        "ui_mean_ms": ui_stats["mean"],
        "ui_p95_ms": ui_stats["p95"],
        "raster_mean_ms": raster_stats["mean"],
        "raster_p95_ms": raster_stats["p95"],
        "UI": {**ui_stats, "misses": sum(t > budget for t in ui)},
        "raster": {**raster_stats, "misses": sum(t > budget for t in raster)},
        "frame": {
            **_quantiles(worst),
            "misses": sum(frame[1] > budget or frame[2] > budget for frame in frames),
        },
        "span": {**_quantiles(span), "over_refresh": sum(t > budget for t in span)},
    }


def _phase_frames(data):
    phases = {name: phase["frames"] for name, phase in data["phases"].items()}
    if "warm1" in phases and "warm2" in phases:
        phases["warm"] = phases["warm1"] + phases["warm2"]
    return phases


def evaluate_gates(data, *, ui_gate_ms=DEFAULT_UI_GATE_MS, idle_max_frames=DEFAULT_IDLE_MAX_FRAMES,
                   raster_gate_ms=DEFAULT_RASTER_GATE_MS,
                   max_frame_misses=DEFAULT_MAX_FRAME_MISSES,
                   require_all_phases=False):
    if not math.isfinite(ui_gate_ms) or ui_gate_ms <= 0:
        raise ValueError("ui_gate_ms must be a positive finite number")
    if isinstance(idle_max_frames, bool) or not isinstance(idle_max_frames, int) or idle_max_frames < 0:
        raise ValueError("idle_max_frames must be a non-negative integer")
    if isinstance(max_frame_misses, bool) or not isinstance(max_frame_misses, int) or max_frame_misses < 0:
        raise ValueError("max_frame_misses must be a non-negative integer")
    budget = data["budget_us"]
    budget_ms = budget / 1000
    if raster_gate_ms is None:
        raster_gate_ms = budget_ms
    if not math.isfinite(raster_gate_ms) or raster_gate_ms <= 0:
        raise ValueError("raster_gate_ms must be a positive finite number")

    phase_frames = _phase_frames(data)
    results = {}
    for name, frames in phase_frames.items():
        metrics = phase_metrics(frames, budget)
        count = metrics["frames"]
        if name in IDLE_FRAME_PHASES:
            passed = count <= idle_max_frames
            failures = [] if passed else [f"idle_frames>{idle_max_frames}"]
            results[name] = {
                "kind": "idle",
                "frames": count,
                "max_idle_frames": idle_max_frames,
                "ui_mean_ms": metrics["ui_mean_ms"],
                "ui_p95_ms": metrics["ui_p95_ms"],
                "raster_mean_ms": metrics["raster_mean_ms"],
                "raster_p95_ms": metrics["raster_p95_ms"],
                "pass": passed,
                "failures": failures,
            }
        else:
            ui_mean = metrics["ui_mean_ms"]
            ui_p95 = metrics["ui_p95_ms"]
            raster_mean = metrics["raster_mean_ms"]
            raster_p95 = metrics["raster_p95_ms"]
            frame_misses = metrics["frame"]["misses"]
            failures = []
            if count == 0:
                failures.append("no_frames")
            else:
                if ui_mean > ui_gate_ms:
                    failures.append("ui_mean_ms")
                if ui_p95 > ui_gate_ms:
                    failures.append("ui_p95_ms")
                if raster_mean is not None and raster_mean > raster_gate_ms:
                    failures.append("raster_mean_ms")
                if raster_p95 is not None and raster_p95 > raster_gate_ms:
                    failures.append("raster_p95_ms")
                if frame_misses > max_frame_misses:
                    failures.append(f"frame_misses>{max_frame_misses}")
            results[name] = {
                "kind": "ui",
                "frames": count,
                "ui_mean_ms": ui_mean,
                "ui_p95_ms": ui_p95,
                "raster_mean_ms": raster_mean,
                "raster_p95_ms": raster_p95,
                "frame_misses": frame_misses,
                "ui_gate_ms": ui_gate_ms,
                "raster_gate_ms": raster_gate_ms,
                "max_frame_misses": max_frame_misses,
                "pass": not failures,
                "failures": failures,
            }

    missing = sorted(PHASES - set(phase_frames)) if require_all_phases else []
    all_pass = bool(results) and all(row["pass"] for row in results.values())
    return {
        "ui_gate_ms": ui_gate_ms,
        "raster_gate_ms": raster_gate_ms,
        "idle_max_frames": idle_max_frames,
        "max_frame_misses": max_frame_misses,
        "missing_phases": missing,
        "pass": all_pass and not missing,
        "phases": results,
    }


def summary_json(data, *, ui_gate_ms=DEFAULT_UI_GATE_MS, idle_max_frames=DEFAULT_IDLE_MAX_FRAMES,
                 raster_gate_ms=DEFAULT_RASTER_GATE_MS,
                 max_frame_misses=DEFAULT_MAX_FRAME_MISSES,
                 require_all_phases=False):
    gates = evaluate_gates(data, ui_gate_ms=ui_gate_ms, idle_max_frames=idle_max_frames,
                           raster_gate_ms=raster_gate_ms, max_frame_misses=max_frame_misses,
                           require_all_phases=require_all_phases)
    payload = {
        "refresh_rate_hz": data["refresh_rate_hz"],
        "budget_us": data["budget_us"],
        "ui_gate_ms": gates["ui_gate_ms"],
        "raster_gate_ms": gates["raster_gate_ms"],
        "idle_max_frames": gates["idle_max_frames"],
        "max_frame_misses": gates["max_frame_misses"],
        "missing_phases": gates["missing_phases"],
        "pass": gates["pass"],
        "phases": gates["phases"],
    }
    if cpu := data.get("process_cpu_summary"):
        payload["process_cpu_summary"] = cpu
    if device := data.get("device"):
        payload["device"] = device
    return payload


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


def _fmt_ms(value, width=6):
    return f"{'-':>{width}}" if value is None else f"{value:{width}.2f}"


def format_summary(data, *, ui_gate_ms=DEFAULT_UI_GATE_MS, idle_max_frames=DEFAULT_IDLE_MAX_FRAMES,
                   raster_gate_ms=DEFAULT_RASTER_GATE_MS,
                   max_frame_misses=DEFAULT_MAX_FRAME_MISSES,
                   require_all_phases=False):
    budget = data["budget_us"]
    phases = _phase_frames(data)
    width = max(7, *(len(name) for name in phases)) if phases else 7
    lines = []
    if meta := format_metadata(data):
        lines.append(meta)
    lines.append(f"Flutter timings at {data['refresh_rate_hz']:.1f} Hz (reported; budget {budget / 1000:.2f} ms)")
    lines.append(
        f"{'phase':{width}} {'stage':6} {'frames':>7} {'mean':>6} {'p50':>6} {'p95':>6} {'p99':>6} "
        f"{'misses':>7}  >1 refresh"
    )
    for phase, frames in phases.items():
        metrics = phase_metrics(frames, budget)
        count = metrics["frames"]
        for stage_name in ("UI", "raster", "frame"):
            row = metrics[stage_name]
            lines.append(
                f"{phase:{width}} {stage_name:6} {count:7} "
                f"{_fmt_ms(row['mean'])} {_fmt_ms(row['p50'])} {_fmt_ms(row['p95'])} {_fmt_ms(row['p99'])} "
                f"{row['misses']:7}  {'-':>10}"
            )
        span = metrics["span"]
        lines.append(
            f"{phase:{width}} {'span':6} {count:7} "
            f"{_fmt_ms(span['mean'])} {_fmt_ms(span['p50'])} {_fmt_ms(span['p95'])} {_fmt_ms(span['p99'])} "
            f"{'-':>7}  {span['over_refresh']:10}"
        )
    lines.append(
        "Note: misses count frames with UI or raster over budget; "
        "span >1 refresh can overlap without a miss."
    )
    gates = evaluate_gates(data, ui_gate_ms=ui_gate_ms, idle_max_frames=idle_max_frames,
                           raster_gate_ms=raster_gate_ms, max_frame_misses=max_frame_misses,
                           require_all_phases=require_all_phases)
    overall = "PASS" if gates["pass"] else "FAIL"
    effective_raster_ms = gates["raster_gate_ms"]
    lines.append(
        f"Gate (UI mean/p95 <= {ui_gate_ms:.2f} ms; raster mean/p95 <= {effective_raster_ms:.2f} ms; "
        f"frame_misses <= {max_frame_misses}; idle_paused <= {idle_max_frames} frames): {overall}"
    )
    if gates["missing_phases"]:
        lines.append(f"Missing phases: {', '.join(gates['missing_phases'])}")
    lines.append(
        f"{'phase':{width}} {'frames':>7} {'ui_mean_ms':>10} {'ui_p95_ms':>9} "
        f"{'raster_mean_ms':>14} {'raster_p95_ms':>13} {'misses':>7}  gate"
    )
    for phase, row in gates["phases"].items():
        if row["kind"] == "idle":
            limit = row["max_idle_frames"]
            if row["pass"]:
                status = f"PASS ({row['frames']}/{limit} idle frames)"
            else:
                status = f"FAIL ({row['frames']}/{limit} stray idle frames)"
            misses_str = "-"
        elif row["pass"]:
            status = "PASS"
            misses_str = str(row.get("frame_misses", 0))
        else:
            status = f"FAIL ({', '.join(row['failures'])})"
            misses_str = str(row.get("frame_misses", 0))
        lines.append(
            f"{phase:{width}} {row['frames']:7} "
            f"{_fmt_ms(row['ui_mean_ms'], 10)} {_fmt_ms(row['ui_p95_ms'], 9)} "
            f"{_fmt_ms(row['raster_mean_ms'], 14)} {_fmt_ms(row['raster_p95_ms'], 13)} "
            f"{misses_str:>7}  {status}"
        )
    if cpu := data.get("process_cpu_summary"):
        cpu_width = max(14, *(len(name) for name in cpu))
        lines.append("Process CPU (100% = one core; whole phase, not presentation):")
        lines.append(f"{'phase':{cpu_width}} {'intervals':>9} {'mean %':>9} {'p95 %':>9} {'max gap ms':>11}")
        for phase, row in cpu.items():
            p95 = "n/a" if row["p95_pct"] is None else f"{row['p95_pct']:.2f}"
            lines.append(f"{phase:{cpu_width}} {row['intervals']:9} {row['mean_pct']:9.2f} "
                         f"{p95:>9} {row['max_gap_ms']:11.2f}")
        if any(row["p95_pct"] is None for row in cpu.values()):
            lines.append("CPU p95 unavailable: fewer than 5 intervals or a gap above 200 ms.")
    else:
        lines.append("Process CPU not measured in this recording.")
    return "\n".join(lines)


def summarize(data, *, ui_gate_ms=DEFAULT_UI_GATE_MS, idle_max_frames=DEFAULT_IDLE_MAX_FRAMES,
              raster_gate_ms=DEFAULT_RASTER_GATE_MS,
              max_frame_misses=DEFAULT_MAX_FRAME_MISSES,
              require_all_phases=False, as_json=False):
    if as_json:
        print(json.dumps(summary_json(data, ui_gate_ms=ui_gate_ms, idle_max_frames=idle_max_frames,
                                       raster_gate_ms=raster_gate_ms,
                                       max_frame_misses=max_frame_misses,
                                       require_all_phases=require_all_phases), indent=2))
    else:
        print(format_summary(data, ui_gate_ms=ui_gate_ms, idle_max_frames=idle_max_frames,
                             raster_gate_ms=raster_gate_ms,
                             max_frame_misses=max_frame_misses,
                             require_all_phases=require_all_phases))


def process_metrics(rows):
    if not isinstance(rows, list) or len(rows) < 3 or any(
            not isinstance(row, list) or len(row) != 2 or any(type(x) is not int or x < 0 for x in row)
            for row in rows):
        raise ValueError("Invalid process CPU samples")
    gaps, usage = [], []
    for (start, before), (end, after) in zip(rows, rows[1:]):
        if end <= start or after < before:
            raise ValueError("Nonmonotonic process CPU samples")
        gaps.append(end - start)
        usage.append(100 * (after - before) / (end - start))
    # Keep the final partial interval in the wall-weighted mean. Never let a
    # sub-millisecond stop callback dominate a percentile of periodic samples.
    complete = sorted(usage[:-1])
    enough = len(complete) >= 5 and max(gaps) <= 200000
    return {
        "intervals": len(complete),
        "mean_pct": 100 * (rows[-1][1] - rows[0][1]) / (rows[-1][0] - rows[0][0]),
        "p95_pct": complete[math.ceil(.95 * len(complete)) - 1] if enough else None,
        "max_gap_ms": max(gaps) / 1000,
    }


def _in_window(ts_us, window):
    """Half-open (start, end] window membership, matching scroll_window.dart."""
    start, end = window
    return end > start and start < ts_us <= end


def _validate_phase_frames(name, phase):
    """Verify frame timestamp monotonicity, window membership, and leg coverage."""
    frames = phase.get("frames")
    windows = phase.get("windows_us")
    if not isinstance(frames, list):
        raise ValueError(f"{name}: frames must be a list")
    if name in IDLE_FRAME_PHASES:
        return  # idle_paused may have zero frames; window shape checked separately
    if not isinstance(windows, list) or not windows:
        raise ValueError(f"{name}: missing windows_us")
    for window in windows:
        if (not isinstance(window, (list, tuple)) or len(window) != 2
                or not all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in window)
                or window[1] <= window[0]):
            raise ValueError(f"{name}: invalid window {window!r}")
    prev_ts = None
    for frame in frames:
        if not isinstance(frame, (list, tuple)) or len(frame) < 1:
            raise ValueError(f"{name}: malformed frame {frame!r}")
        ts = frame[0]
        if not isinstance(ts, (int, float)) or isinstance(ts, bool):
            raise ValueError(f"{name}: invalid frame timestamp {ts!r}")
        if prev_ts is not None and ts <= prev_ts:
            raise ValueError(f"{name}: non-monotonic frame timestamps ({prev_ts} then {ts})")
        prev_ts = ts
        if not any(_in_window(ts, w) for w in windows):
            raise ValueError(f"{name}: frame at {ts}us outside all declared windows_us")
    for window in windows:
        if not any(_in_window(frame[0], window) for frame in frames):
            raise ValueError(f"{name}: leg window {window} has no frames (truncated leg)")


def check_expected_refresh_hz(data, expected_hz):
    """Fail unless every available refresh rate matches expected_hz within 0.5 Hz.

    Checks the reported refresh_rate_hz and each per-phase refresh_hz sample
    present under process_cpu, mirroring the per-phase stability tolerance in
    validate_run. A missing or malformed rate fails closed.
    """
    if not math.isfinite(expected_hz) or expected_hz <= 0:
        raise ValueError("expected_refresh_hz must be a positive finite number")

    def check(label, rate):
        if (isinstance(rate, bool) or not isinstance(rate, (int, float))
                or not math.isfinite(rate) or abs(rate - expected_hz) > REFRESH_TOLERANCE_HZ):
            raise ValueError(f"{label}: refresh rate mismatch: expected {expected_hz} Hz, got {rate!r}")

    check("refresh_rate_hz", data.get("refresh_rate_hz"))
    # Legacy reports have no phase readings. Schema 2 must supply both endpoints.
    cpu = data.get("process_cpu")
    if cpu is None and data.get("schema") == 1:
        return
    phases = cpu.get("phases") if isinstance(cpu, dict) else None
    if not isinstance(phases, dict) or set(phases) != PHASES | {"idle_playing"}:
        raise ValueError("Unexpected or missing refresh rate phases")
    for name, row in phases.items():
        rates = row.get("refresh_hz") if isinstance(row, dict) else None
        if not isinstance(rates, list) or len(rates) != 2:
            raise ValueError(f"{name}: missing refresh rate samples")
        for rate in rates:
            check(name, rate)


def validate_run(data, *, ui_gate_ms=DEFAULT_UI_GATE_MS, idle_max_frames=DEFAULT_IDLE_MAX_FRAMES,
                 raster_gate_ms=DEFAULT_RASTER_GATE_MS,
                 max_frame_misses=DEFAULT_MAX_FRAME_MISSES,
                 expected_refresh_hz=None):
    if data.get("schema") != 2 or data.get("mode") != DEFAULT_MODE:
        raise ValueError("Expected a schema 2 profile benchmark")
    hz = data.get("refresh_rate_hz", 0)
    if not math.isfinite(hz) or hz <= 1 or not math.isclose(
            data.get("budget_us", 0), 1_000_000 / hz, abs_tol=.01):
        raise ValueError("Missing or inconsistent refresh rate")
    if expected_refresh_hz is not None:
        check_expected_refresh_hz(data, expected_refresh_hz)
    phases = data.get("phases", {})
    if set(phases) != PHASES:
        raise ValueError("Incomplete benchmark phases")
    for name, phase in phases.items():
        frames = phase.get("frames")
        if name in IDLE_FRAME_PHASES:
            if not isinstance(frames, list):
                raise ValueError("Incomplete benchmark phases")
        elif not frames:
            raise ValueError("Incomplete benchmark phases")
        _validate_phase_frames(name, phase)
    if (phases["selector"].get("destinations") != [2, 1, 0, 1, 2, 0]
            or phases["selector"].get("legs") != 6):
        raise ValueError("Missing or incorrect selector route")
    if (phases["tab_switch"].get("destinations") != [1, 0, 1, 0, 1, 0]
            or phases["tab_switch"].get("legs") != 6):
        raise ValueError("Missing or incorrect tab_switch route")
    if phases["explore_scroll"].get("legs") != 4:
        raise ValueError("Missing or incorrect explore_scroll legs")
    if phases["carousel_fling"].get("legs") != 4:
        raise ValueError("Missing or incorrect carousel_fling legs")
    idle_paused = phases["idle_paused"]
    idle_windows = idle_paused.get("windows_us", [])
    if (idle_paused.get("legs") != 1
            or not isinstance(idle_windows, list)
            or len(idle_windows) != 1
            or not isinstance(idle_windows[0], (list, tuple))
            or len(idle_windows[0]) != 2
            or not all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in idle_windows[0])
            or idle_windows[0][1] <= idle_windows[0][0]):
        raise ValueError("Missing or invalid idle_paused frame window")
    timeline = phases["timeline"]
    jumps = timeline.get("seek_jumps", [])
    if timeline.get("legs") != 2 or [j.get("direction") for j in jumps] != [1, -1]:
        raise ValueError("Missing timeline seek evidence")
    for jump in jumps:
        if (jump.get("load_id") != timeline.get("load_id")
                or any(type(jump.get(k)) is not int or jump[k] < 0
                       for k in ("before_ms", "target_ms", "elapsed_ms", "confirmed_ms"))):
            raise ValueError("Invalid timeline seek evidence")
        direction = jump["direction"]
        progress = jump["elapsed_ms"] if direction > 0 else 0
        if (jump["confirmed_ms"] - jump["before_ms"]) * direction <= progress + 1000:
            raise ValueError("Timeline seek indistinguishable from normal progress")
        distance = jump["confirmed_ms"] - jump["target_ms"]
        if distance < -1000 or distance > jump["elapsed_ms"] + 1000:
            raise ValueError("Timeline seek missed target band")
    cpu = data.get("process_cpu", {})
    if (cpu.get("clock") != "bionic.clock/CLOCK_PROCESS_CPUTIME_ID"
            or cpu.get("period_us") != 100000
            or cpu.get("columns") != ["elapsed_us", "process_cpu_us"]
            or set(cpu.get("phases", {})) != PHASES | {"idle_playing", "idle_paused"}):
        raise ValueError("Missing or invalid process CPU evidence")
    summaries = {}
    for name, row in cpu["phases"].items():
        rates = row.get("refresh_hz", [])
        playing = name not in ("paused", "idle_paused")
        if (len(rates) != 2 or not all(math.isclose(rate, hz, rel_tol=0, abs_tol=REFRESH_TOLERANCE_HZ) for rate in rates)
                or row.get("playing") is not playing or not row.get("track_id")
                or row.get("load_id") is None):
            raise ValueError(f"{name}: unstable refresh rate or invalid playback metadata")
        if name in phases:
            phase = phases[name]
            if (row["track_id"] != phase.get("track", {}).get("id")
                    or row["load_id"] != phase.get("load_id") or phase.get("playing") is not playing
                    or not phase.get("windows_us") or len(phase["windows_us"]) != phase.get("legs")):
                raise ValueError(f"{name}: CPU and frame records disagree")
        rows = row.get("samples", [])
        summaries[name] = process_metrics(rows)
        if name.startswith("idle_") and rows[-1][0] - rows[0][0] < 2_900_000:
            raise ValueError(f"{name}: truncated idle phase")
    data["process_cpu_summary"] = summaries
    data["gate_summary"] = evaluate_gates(
        data, ui_gate_ms=ui_gate_ms, idle_max_frames=idle_max_frames,
        raster_gate_ms=raster_gate_ms, max_frame_misses=max_frame_misses,
        require_all_phases=True,
    )


def check_profile_sdk():
    home = os.environ.get("ANDROID_HOME")
    required = ("platforms/android-36/android.jar", "platforms/android-37.1/android.jar",
                "cmake/3.22.1/bin/cmake", "build-tools/37.0.0/aapt2",
                f"ndk/{evidence.NDK}/source.properties")
    missing = [item for item in required if not home or not (Path(home) / item).is_file()]
    sdk_root = os.environ.get("ANDROID_SDK_ROOT")
    sdk_mismatch = (
        bool(home)
        and sdk_root is not None
        and (not sdk_root or Path(sdk_root).resolve() != Path(home).resolve())
    )
    if missing or sdk_mismatch:
        raise ValueError(
            "Set ANDROID_HOME and ANDROID_SDK_ROOT to the same complete SDK before a "
            "profile build (test/bench/README.md). Missing: " + (", ".join(missing) or "none")
        )


def run_profile(
    device_id,
    root,
    run_dir,
    attempt,
    *,
    offline,
    ui_gate_ms=DEFAULT_UI_GATE_MS,
    idle_max_frames=DEFAULT_IDLE_MAX_FRAMES,
    raster_gate_ms=DEFAULT_RASTER_GATE_MS,
    max_frame_misses=DEFAULT_MAX_FRAME_MISSES,
    allow_emulator=False,
    expected_refresh_hz=None,
):
    check_profile_sdk()
    source = evidence.source_info()
    attempt["git"] = source
    app, native = stage(root, source=source, offline=offline)
    attempt["staged_lock_sha256"] = evidence.file_sha256(app / "pubspec.lock")
    attempt["status"] = "building"
    evidence.save_record(run_dir / "attempt.json", attempt)
    subprocess.run(
        ["flutter", "build", "apk", "--profile", "--no-pub", "--target-platform=android-arm64",
         "--dart-define=VEHICOULE_LOCAL_EXPLORE=true",
         "--target=integration_test/scroll_test.dart"],
        cwd=app, check=True,
    )
    apk = Path("build/app/outputs/flutter-apk/app-profile.apk")
    library = app / "android/app/src/main/jniLibs" / evidence.LIBRARY
    attempt["apk"] = evidence.inspect_apk(app / apk, "benchmark-profile", library, native)
    if evidence.source_info() != source:
        raise ValueError("Sources changed during staging; rebuild before testing")
    device = device_metadata(device_id)
    if device.get("emulator") and not allow_emulator:
        raise ValueError(
            f"Refusing to benchmark on emulator {device_id!r}; "
            "pass --allow-emulator to override (results are not representative)"
        )
    if device.get("abi") != evidence.ABI or not device.get("model") or not device.get("sdk_int"):
        raise ValueError("Expected an identified arm64-v8a Android device")
    attempt.update(device=device, status="running")
    evidence.save_record(run_dir / "attempt.json", attempt)
    # The staging package differs from the Kotlin namespace. Launch only the
    # already inspected profile APK; don't ask drive to rebuild the application.
    subprocess.run(
        [
            "flutter", "drive", "--no-keep-app-running",
            f"--use-application-binary={apk}", "--profile", "-d", device_id,
            "--driver=test_driver/scroll_driver.dart", "--target=integration_test/scroll_test.dart",
        ],
        cwd=app, check=True, env={**os.environ, "BENCH_OUTPUT_DIR": str(run_dir)},
    )
    raw = json.loads((run_dir / "scroll_raw.json").read_text())
    validate_run(raw, ui_gate_ms=ui_gate_ms, idle_max_frames=idle_max_frames,
                 raster_gate_ms=raster_gate_ms, max_frame_misses=max_frame_misses,
                 expected_refresh_hz=expected_refresh_hz)
    result = enrich_report(raw, device=device, git_info=source, recorded_at=utc_now())
    result["apk"] = attempt["apk"]
    result["staged_lock_sha256"] = attempt["staged_lock_sha256"]
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("-d", "--device", help="Android device serial to run the profile benchmark on")
    target.add_argument("--summarize", type=Path, metavar="JSON",
                        help="Summarize an existing scroll_frames.json file offline")
    target.add_argument("--stage-check", action="store_true",
                        help="Assemble and analyze the integration sources without a device")
    parser.add_argument("--offline", action="store_true", help="Resolve staged pub dependencies offline")
    parser.add_argument("--ui-gate-ms", type=float, default=DEFAULT_UI_GATE_MS,
                        help=f"Strict per-phase UI mean/p95 gate in ms (default: {DEFAULT_UI_GATE_MS})")
    parser.add_argument("--raster-gate-ms", type=float, default=DEFAULT_RASTER_GATE_MS,
                        help="Per-phase raster mean/p95 gate in ms (default: frame budget from refresh rate)")
    parser.add_argument("--max-frame-misses", type=int, default=DEFAULT_MAX_FRAME_MISSES,
                        help=f"Maximum frames over budget allowed per phase (default: {DEFAULT_MAX_FRAME_MISSES})")
    parser.add_argument("--idle-max-frames", type=int, default=DEFAULT_IDLE_MAX_FRAMES,
                        help=f"Maximum stray frames allowed during idle_paused (default: {DEFAULT_IDLE_MAX_FRAMES})")
    parser.add_argument("--expected-refresh-hz", type=float, metavar="HZ", default=None,
                        help="Fail unless the reported refresh rate and every available "
                             "per-phase sample are within 0.5 Hz of HZ (device and --summarize; "
                             "incompatible with --stage-check)")
    parser.add_argument("--allow-emulator", action="store_true",
                        help="Allow benchmarking on an emulator device (not representative)")
    parser.add_argument("--json", action="store_true",
                        help="Emit per-phase metrics and gate results as JSON (with --summarize)")
    parser.add_argument("--fail-on-gate", action="store_true",
                        help="Exit with code 1 when any phase fails the UI or idle_paused gate")
    args = parser.parse_args(argv)
    if args.expected_refresh_hz is not None:
        if args.stage_check:
            parser.error("--expected-refresh-hz cannot be combined with --stage-check")
        if not math.isfinite(args.expected_refresh_hz) or args.expected_refresh_hz <= 0:
            parser.error("--expected-refresh-hz must be a positive finite number")
    if args.summarize is not None:
        data = json.loads(args.summarize.read_text())
        if args.expected_refresh_hz is not None:
            check_expected_refresh_hz(data, args.expected_refresh_hz)
        gates = evaluate_gates(data, ui_gate_ms=args.ui_gate_ms, idle_max_frames=args.idle_max_frames,
                               raster_gate_ms=args.raster_gate_ms,
                               max_frame_misses=args.max_frame_misses,
                               require_all_phases=True)
        summarize(
            data,
            ui_gate_ms=args.ui_gate_ms,
            idle_max_frames=args.idle_max_frames,
            raster_gate_ms=args.raster_gate_ms,
            max_frame_misses=args.max_frame_misses,
            require_all_phases=True,
            as_json=args.json,
        )
        return 1 if args.fail_on_gate and not gates["pass"] else 0

    with tempfile.TemporaryDirectory(prefix="vehicoule-scroll-") as tmp:
        if args.stage_check:
            app, _ = stage(Path(tmp), source=evidence.source_info(), offline=args.offline)
            subprocess.run(["flutter", "analyze", "--no-pub", "integration_test", "test_driver"],
                           cwd=app, check=True)
            return 0

        history = APP / "build/bench/runs"
        history.mkdir(parents=True, exist_ok=True)
        started = utc_now()
        run_dir = Path(tempfile.mkdtemp(prefix=started.replace(":", "") + "-", dir=history))
        print(f"Benchmark attempt: {run_dir}", flush=True)
        attempt = {"started_at": started, "device": {"id": args.device},
                   "requested_mode": DEFAULT_MODE, "status": "preflight"}
        record = run_dir / "attempt.json"
        evidence.save_record(record, attempt)
        try:
            result = run_profile(
                args.device,
                Path(tmp),
                run_dir,
                attempt,
                offline=args.offline,
                ui_gate_ms=args.ui_gate_ms,
                idle_max_frames=args.idle_max_frames,
                raster_gate_ms=args.raster_gate_ms,
                max_frame_misses=args.max_frame_misses,
                allow_emulator=args.allow_emulator,
                expected_refresh_hz=args.expected_refresh_hz,
            )
            summary = format_summary(
                result, ui_gate_ms=args.ui_gate_ms, idle_max_frames=args.idle_max_frames,
                raster_gate_ms=args.raster_gate_ms, max_frame_misses=args.max_frame_misses,
            )
            evidence.save_record(run_dir / "scroll_frames.json", result)
            attempt["status"] = "complete"
        except BaseException as error:
            attempt["status"] = "interrupted" if isinstance(error, KeyboardInterrupt) else "failed"
            attempt["error"] = f"{type(error).__name__}: {error}"
            raise
        finally:
            attempt["finished_at"] = utc_now()
            evidence.save_record(record, attempt)
    if args.json:
        print(
            json.dumps(
                summary_json(
                    result,
                    ui_gate_ms=args.ui_gate_ms,
                    idle_max_frames=args.idle_max_frames,
                    raster_gate_ms=args.raster_gate_ms,
                    max_frame_misses=args.max_frame_misses,
                ),
                indent=2,
            )
        )
    else:
        print(summary)
        print(run_dir / "scroll_frames.json")
    return 1 if args.fail_on_gate and not result["gate_summary"]["pass"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
