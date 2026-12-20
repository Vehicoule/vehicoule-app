"""Optional isolated Music Library profile workload for future physical phone runs.

Preserves the L0 `scroll.py` runner, phases and output (`build/bench/runs/`)
unchanged by reusing `scroll.stage` and the existing `scroll_driver.dart` while
writing separate outputs under `build/bench/library_runs/<UTC>-<suffix>/`.

Invocation (from `apps/flutter` inside `nix develop .#flutter`):
  python3 test/bench/library_profile.py --stage-check [--offline]
  python3 test/bench/library_profile.py -d <device-id> [--expected-refresh-hz 120]
  python3 test/bench/library_profile.py --summarize build/bench/library_runs/<attempt>/library_profile.json [--json]

Offline host-side verification (no device or fresh JNI receipt required):
  flutter test --no-pub test/bench/library_profile_smoke_test.dart
  PYTHONDONTWRITEBYTECODE=1 python3 -m unittest test/bench/library_profile_test.py

Limitations:
  - Uses deterministic in-memory Dart test-only inputs (`PlaybackApi` subclass)
    over real Library widgets, not SQLite/JNI I/O, decoded artwork, or Media3.
  - `process_rss_bytes` reports OS process RSS (`ProcessInfo.currentRss`) before
    and after each scenario when available; it is NOT Dart retained heap.
  - Rejects emulators by default (`--allow-emulator` opts in, not representative).
  - Reuses `scroll.stage`, so `--stage-check` and device runs require a fresh
    prebuilt ARM64 JNI receipt (`flutter build apk --debug --target-platform
    android-arm64 --no-pub`).
"""

import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent.parent
sys.path.insert(0, str(HERE))
import scroll

evidence = scroll.evidence

SCENARIOS = (
    "empty_hub",
    "sparse_collection",
    "large_scroll",
    "density_change",
    "refresh_during_scroll",
)
FIRST_CONTENT_SCENARIOS = ("empty_hub", "sparse_collection", "large_scroll")
RUNS_DIR = APP / "build/bench/library_runs"


def stage(root, *, source, run=subprocess.run, offline=False):
    app, native = scroll.stage(root, source=source, run=run, offline=offline)
    shutil.copyfile(
        HERE / "library_profile_test.dart.tmpl",
        app / "integration_test/library_profile_test.dart",
    )
    shutil.copyfile(
        HERE / "library_profile_workload.dart",
        app / "integration_test/library_profile_workload.dart",
    )
    return app, native


def _check_rate(label, rate, target):
    if (
        isinstance(rate, bool)
        or not isinstance(rate, (int, float))
        or not math.isfinite(rate)
        or abs(rate - target) > scroll.REFRESH_TOLERANCE_HZ
    ):
        raise ValueError(f"{label}: refresh rate mismatch: expected {target} Hz, got {rate!r}")


def _validate_frames(name, scenario):
    frames = scenario.get("frames")
    windows = scenario.get("windows_us")
    if not isinstance(frames, list) or not frames:
        raise ValueError(f"{name}: missing frame samples")
    if scenario.get("sample_count") != len(frames):
        raise ValueError(f"{name}: sample_count disagrees with frames length")
    if not isinstance(windows, list) or len(windows) != scenario.get("legs") or not windows:
        raise ValueError(f"{name}: invalid windows_us or legs")
    scroll._validate_phase_frames(name, scenario)
    for frame in frames:
        if len(frame) != 4 or any(type(v) is not int or v < 0 for v in frame):
            raise ValueError(f"{name}: malformed frame {frame!r}")
    expected_legs = {"large_scroll": 3, "density_change": 4}.get(name, 1)
    if len(windows) != expected_legs:
        raise ValueError(f"{name}: expected {expected_legs} legs")


def validate_run(data, *, expected_refresh_hz=None):
    if (
        data.get("schema") != 1
        or data.get("workload") != "library_profile"
        or data.get("mode") != scroll.DEFAULT_MODE
    ):
        raise ValueError("Expected a schema 1 library_profile report in profile mode")
    hz = data.get("refresh_rate_hz", 0)
    if (
        isinstance(hz, bool)
        or not isinstance(hz, (int, float))
        or not math.isfinite(hz)
        or hz <= 1
        or not math.isclose(data.get("budget_us", 0), 1_000_000 / hz, abs_tol=0.01)
    ):
        raise ValueError("Missing or inconsistent refresh rate")
    target_hz = expected_refresh_hz if expected_refresh_hz is not None else hz
    if expected_refresh_hz is not None:
        if not math.isfinite(expected_refresh_hz) or expected_refresh_hz <= 0:
            raise ValueError("expected_refresh_hz must be a positive finite number")
        _check_rate("refresh_rate_hz", hz, expected_refresh_hz)

    scenarios = data.get("scenarios")
    if not isinstance(scenarios, dict) or set(scenarios) != set(SCENARIOS):
        raise ValueError("Incomplete or unexpected library_profile scenarios")
    for name in SCENARIOS:
        row = scenarios[name]
        _validate_frames(name, row)
        rates = row.get("refresh_hz")
        if not isinstance(rates, list) or len(rates) != 2:
            raise ValueError(f"{name}: missing refresh_hz endpoints")
        for rate in rates:
            _check_rate(name, rate, target_hz)
        rss = row.get("process_rss_bytes")
        if not isinstance(rss, dict) or set(rss) != {"before", "after"}:
            raise ValueError(f"{name}: missing process_rss_bytes before/after")
        for key in ("before", "after"):
            val = rss[key]
            if val is not None and (isinstance(val, bool) or not isinstance(val, int) or val < 0):
                raise ValueError(f"{name}: invalid process_rss_bytes.{key}")
        if name in FIRST_CONTENT_SCENARIOS:
            fc = row.get("first_content_us")
            if isinstance(fc, bool) or not isinstance(fc, int) or fc < 0:
                raise ValueError(f"{name}: invalid first_content_us")
    cols = scenarios["density_change"].get("columns_visited")
    if (not isinstance(cols, list) or len(cols) != 5
            or any(type(c) is not int or c < 1 for c in cols)
            or cols[1] <= cols[0] or cols != [cols[0], cols[1], cols[0], cols[1], cols[0]]):
        raise ValueError("density_change: expected two density round trips")
    refresh = scenarios["refresh_during_scroll"]
    if (
        not isinstance(refresh.get("revision_before"), int)
        or not isinstance(refresh.get("revision_after"), int)
        or refresh["revision_after"] <= refresh["revision_before"]
    ):
        raise ValueError("refresh_during_scroll: expected advancing revision")


def summary_json(data):
    budget = data["budget_us"]
    out = {}
    for name in SCENARIOS:
        row = data["scenarios"][name]
        metrics = scroll.phase_metrics(row["frames"], budget)
        rss = row["process_rss_bytes"]
        entry = {
            "sample_count": metrics["frames"],
            "ui_mean_ms": metrics["UI"]["mean"],
            "ui_p50_ms": metrics["UI"]["p50"],
            "ui_p95_ms": metrics["UI"]["p95"],
            "ui_p99_ms": metrics["UI"]["p99"],
            "raster_mean_ms": metrics["raster"]["mean"],
            "raster_p50_ms": metrics["raster"]["p50"],
            "raster_p95_ms": metrics["raster"]["p95"],
            "raster_p99_ms": metrics["raster"]["p99"],
            "frame_misses": metrics["frame"]["misses"],
            "span_over_refresh": metrics["span"]["over_refresh"],
            "process_rss_bytes": rss,
        }
        if "first_content_us" in row:
            entry["first_content_ms"] = row["first_content_us"] / 1000
        if "directory_first_content_us" in row:
            entry["directory_first_content_ms"] = row["directory_first_content_us"] / 1000
        out[name] = entry
    payload = {
        "workload": "library_profile",
        "refresh_rate_hz": data["refresh_rate_hz"],
        "budget_us": budget,
        "rss_note": data.get("rss_note", "OS process RSS, not Dart retained heap."),
        "scenarios": out,
    }
    if device := data.get("device"):
        payload["device"] = device
    return payload


def _fmt(val, width=6):
    return f"{'-':>{width}}" if val is None else f"{val:{width}.2f}"


def _fmt_mb(val):
    return "n/a" if val is None else f"{val / (1024 * 1024):.1f}"


def format_summary(data):
    info = summary_json(data)
    lines = []
    if meta := scroll.format_metadata(data):
        lines.append(meta)
    lines.append(
        f"Library profile timings at {info['refresh_rate_hz']:.1f} Hz "
        f"(budget {info['budget_us'] / 1000:.2f} ms; synthetic in-memory inputs)"
    )
    w = max(len(name) for name in SCENARIOS)
    lines.append(
        f"{'scenario':{w}} {'frames':>6} {'ui_p95':>7} {'ui_p99':>7} "
        f"{'ras_p95':>7} {'ras_p99':>7} {'misses':>6} {'1st_ms':>7}  RSS MiB (before->after)"
    )
    for name in SCENARIOS:
        row = info["scenarios"][name]
        rss = row["process_rss_bytes"]
        rss_text = f"{_fmt_mb(rss['before'])}->{_fmt_mb(rss['after'])}"
        lines.append(
            f"{name:{w}} {row['sample_count']:6} {_fmt(row['ui_p95_ms'], 7)} "
            f"{_fmt(row['ui_p99_ms'], 7)} {_fmt(row['raster_p95_ms'], 7)} "
            f"{_fmt(row['raster_p99_ms'], 7)} {row['frame_misses']:6} "
            f"{_fmt(row.get('first_content_ms'), 7)}  {rss_text}"
        )
    lines.append(f"Note: {info['rss_note']}")
    return "\n".join(lines)


def run_profile(device_id, root, run_dir, attempt, *, offline, allow_emulator, expected_refresh_hz):
    scroll.check_profile_sdk()
    source = evidence.source_info()
    attempt["git"] = source
    app, native = stage(root, source=source, offline=offline)
    attempt["staged_lock_sha256"] = evidence.file_sha256(app / "pubspec.lock")
    attempt["status"] = "building"
    evidence.save_record(run_dir / "attempt.json", attempt)
    subprocess.run(
        [
            "flutter", "build", "apk", "--profile", "--no-pub",
            "--target-platform=android-arm64",
            "--target=integration_test/library_profile_test.dart",
        ],
        cwd=app,
        check=True,
    )
    apk = Path("build/app/outputs/flutter-apk/app-profile.apk")
    library = app / "android/app/src/main/jniLibs" / evidence.LIBRARY
    attempt["apk"] = evidence.inspect_apk(app / apk, "benchmark-profile", library, native)
    if evidence.source_info() != source:
        raise ValueError("Sources changed during staging; rebuild before testing")
    device = scroll.device_metadata(device_id)
    if device.get("emulator") and not allow_emulator:
        raise ValueError(
            f"Refusing to profile on emulator {device_id!r}; "
            "pass --allow-emulator to override (results are not representative)"
        )
    if device.get("abi") != evidence.ABI or not device.get("model") or not device.get("sdk_int"):
        raise ValueError("Expected an identified arm64-v8a Android device")
    attempt.update(device=device, status="running")
    evidence.save_record(run_dir / "attempt.json", attempt)
    subprocess.run(
        [
            "flutter", "drive", "--no-keep-app-running",
            f"--use-application-binary={apk}", "--profile", "-d", device_id,
            "--driver=test_driver/scroll_driver.dart",
            "--target=integration_test/library_profile_test.dart",
        ],
        cwd=app,
        check=True,
        env={**os.environ, "BENCH_OUTPUT_DIR": str(run_dir)},
    )
    raw = json.loads((run_dir / "scroll_raw.json").read_text())
    validate_run(raw, expected_refresh_hz=expected_refresh_hz)
    result = scroll.enrich_report(raw, device=device, git_info=source, recorded_at=scroll.utc_now())
    result["apk"] = attempt["apk"]
    result["staged_lock_sha256"] = attempt["staged_lock_sha256"]
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description="Isolated Music Library profile workload runner.")
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("-d", "--device", help="Physical arm64 Android device serial")
    target.add_argument("--summarize", type=Path, metavar="JSON", help="Summarize saved JSON report")
    target.add_argument("--stage-check", action="store_true", help="Stage and analyze without device")
    parser.add_argument("--offline", action="store_true", help="Resolve staged pub offline")
    parser.add_argument("--expected-refresh-hz", type=float, metavar="HZ", default=None)
    parser.add_argument("--allow-emulator", action="store_true", help="Allow emulator (non-representative)")
    parser.add_argument("--json", action="store_true", help="Emit JSON summary")
    args = parser.parse_args(argv)

    if args.expected_refresh_hz is not None and args.stage_check:
        parser.error("--expected-refresh-hz cannot be combined with --stage-check")
    if args.summarize is not None:
        data = json.loads(args.summarize.read_text())
        validate_run(data, expected_refresh_hz=args.expected_refresh_hz)
        print(json.dumps(summary_json(data), indent=2) if args.json else format_summary(data))
        return 0

    with tempfile.TemporaryDirectory(prefix="vehicoule-library-profile-") as tmp:
        if args.stage_check:
            app, _ = stage(Path(tmp), source=evidence.source_info(), offline=args.offline)
            subprocess.run(
                [
                    "flutter", "analyze", "--no-pub",
                    "integration_test/library_profile_test.dart",
                    "integration_test/library_profile_workload.dart",
                    "test_driver/scroll_driver.dart",
                ],
                cwd=app,
                check=True,
            )
            return 0

        RUNS_DIR.mkdir(parents=True, exist_ok=True)
        started = scroll.utc_now()
        run_dir = Path(tempfile.mkdtemp(prefix=started.replace(":", "") + "-", dir=RUNS_DIR))
        print(f"Library profile attempt: {run_dir}", flush=True)
        attempt = {
            "started_at": started,
            "workload": "library_profile",
            "device": {"id": args.device},
            "requested_mode": scroll.DEFAULT_MODE,
            "status": "preflight",
        }
        record = run_dir / "attempt.json"
        evidence.save_record(record, attempt)
        try:
            result = run_profile(
                args.device, Path(tmp), run_dir, attempt,
                offline=args.offline,
                allow_emulator=args.allow_emulator,
                expected_refresh_hz=args.expected_refresh_hz,
            )
            evidence.save_record(run_dir / "library_profile.json", result)
            attempt["status"] = "complete"
        except BaseException as error:
            attempt["status"] = "interrupted" if isinstance(error, KeyboardInterrupt) else "failed"
            attempt["error"] = f"{type(error).__name__}: {error}"
            raise
        finally:
            attempt["finished_at"] = scroll.utc_now()
            evidence.save_record(record, attempt)

    print(json.dumps(summary_json(result), indent=2) if args.json else format_summary(result))
    if not args.json:
        print(run_dir / "library_profile.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
