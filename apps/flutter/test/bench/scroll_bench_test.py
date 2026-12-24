"""Offline deterministic regression tests for the Flutter benchmark runner."""

import contextlib
import io
import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import scroll

ALL_PHASES = (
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
    "idle_paused",
)


def make_report(phases=None, *, budget_us=8333.33, hz=120.0):
    if phases is None:
        phases = {
            name: {
                "legs": 1 if name == "idle_paused" else 2,
                "playing": name not in ("paused", "idle_paused"),
                "frames": [] if name == "idle_paused" else [
                    [100000 + i * 8333, 2000, 4000, 9500] for i in range(4)
                ],
            }
            for name in ALL_PHASES
        }
    return {
        "schema": 1,
        "mode": "profile",
        "refresh_rate_hz": hz,
        "budget_us": budget_us,
        "track": {"id": "track-1", "title": "Fixture Track"},
        "columns": ["vsync_start_us", "build_us", "raster_us", "total_span_us"],
        "phases": phases,
    }


def live_report():
    report = make_report()
    report["schema"] = 2
    for name, phase in report["phases"].items():
        phase.update(
            track=report["track"],
            load_id=37,
            windows_us=[[100000, 3100000]] if name == "idle_paused" else [[95000, 110000], [115000, 130000]],
        )
    report["phases"]["selector"].update(
        destinations=[2, 1, 0, 1, 2, 0], legs=6,
        windows_us=[[i * 20000, i * 20000 + 12500] for i in range(6)],
        frames=[[i * 20000 + 8333, 2000, 3000, 6500] for i in range(6)],
    )
    report["phases"]["tab_switch"].update(
        destinations=[1, 0, 1, 0, 1, 0], legs=6,
        windows_us=[[i * 20000, i * 20000 + 12500] for i in range(6)],
        frames=[[i * 20000 + 8333, 600, 1800, 3000] for i in range(6)],
    )
    report["phases"]["explore_scroll"].update(
        legs=4,
        windows_us=[[i * 20000, i * 20000 + 15000] for i in range(4)],
        frames=[[i * 20000 + 8333, 700, 2200, 3500] for i in range(4)],
    )
    report["phases"]["carousel_fling"].update(
        legs=4,
        windows_us=[[i * 20000, i * 20000 + 15000] for i in range(4)],
        frames=[[i * 20000 + 8333, 650, 2100, 3300] for i in range(4)],
    )
    report["phases"]["idle_paused"].update(
        legs=1,
        playing=False,
        duration_ms=3000,
        max_idle_frames=2,
        windows_us=[[100000, 3100000]],
        frames=[],
    )
    report["phases"]["timeline"]["seek_jumps"] = [
        dict(direction=1, load_id=37, before_ms=23850, target_ms=33300,
             elapsed_ms=600, confirmed_ms=33400),
        dict(direction=-1, load_id=37, before_ms=34000, target_ms=11700,
             elapsed_ms=850, confirmed_ms=12000),
    ]
    report["process_cpu"] = {
        "clock": "bionic.clock/CLOCK_PROCESS_CPUTIME_ID",
        "period_us": 100000,
        "columns": ["elapsed_us", "process_cpu_us"],
        "phases": {
            name: {
                "playing": name not in ("paused", "idle_paused"),
                "track_id": "track-1", "load_id": 37,
                "refresh_hz": [120.0, 119.9],
                "samples": [[i * 100000, 1000000 + (i // 2) * 220000 + (i % 2) * 20000]
                            for i in range(31)] + [[3050000, 4355000]],
            }
            for name in (*ALL_PHASES, "idle_playing")
        },
    }
    return report


class CpuTests(unittest.TestCase):
    def test_process_cpu_is_wall_weighted_uncapped_and_independent_of_ui(self):
        data = live_report()
        scroll.validate_run(data)
        row = data["process_cpu_summary"]["first"]
        self.assertAlmostEqual(row["mean_pct"], 110.0)
        self.assertAlmostEqual(row["p95_pct"], 200.0)
        self.assertEqual(row["intervals"], 30)
        self.assertEqual(row["max_gap_ms"], 100)
        data["phases"]["first"]["frames"][0][1] = 300000
        scroll.validate_run(data)
        self.assertEqual(data["process_cpu_summary"]["first"], row)
        self.assertIn("idle_playing", scroll.format_summary(data))
        self.assertIn("idle_paused", scroll.format_summary(data))
        self.assertIn("CPU not measured", scroll.format_summary(make_report()))

    def test_nearest_rank_p95_excludes_only_the_trailing_partial_interval(self):
        # 19 intervals at 30%, one at 120%, then a 10 ms final tail at 300%.
        rows = [[index * 100000, index * 30000] for index in range(20)]
        rows.extend([[2000000, 690000], [2010000, 720000]])
        row = scroll.process_metrics(rows)
        self.assertEqual(row["intervals"], 20)
        self.assertAlmostEqual(row["p95_pct"], 30.0)
        self.assertAlmostEqual(row["mean_pct"], 100 * 720000 / 2010000)

    def test_sparse_cpu_omits_p95_and_short_idle_fails_closed(self):
        sparse = [[0, 0], [100000, 50000], [125000, 125000]]
        row = scroll.process_metrics(sparse)
        self.assertAlmostEqual(row["mean_pct"], 100)
        self.assertIsNone(row["p95_pct"])
        rows = [[i * 300000, i * 120000] for i in range(15)]
        self.assertIsNone(scroll.process_metrics(rows)["p95_pct"])
        data = live_report()
        data["process_cpu"]["phases"]["fling"]["samples"] = sparse
        scroll.validate_run(data)
        self.assertIn("CPU p95 unavailable", scroll.format_summary(data))
        data["process_cpu"]["phases"]["idle_playing"]["samples"] = sparse
        with self.assertRaisesRegex(ValueError, "truncated idle"):
            scroll.validate_run(data)

    def test_live_runs_reject_absent_wrong_load_and_natural_progress_seek_evidence(self):
        for changes in (dict(load_id=12), dict(direction=-1), dict(target_ms=None),
                        dict(elapsed_ms=4050, confirmed_ms=27900)):
            data = live_report()
            data["phases"]["timeline"]["seek_jumps"][0].update(changes)
            with self.subTest(changes=changes), self.assertRaisesRegex(ValueError, "seek"):
                scroll.validate_run(data)
        data = live_report()
        del data["phases"]["timeline"]["seek_jumps"]
        with self.assertRaisesRegex(ValueError, "seek"):
            scroll.validate_run(data)

    def test_live_runs_reject_seek_outside_target_band_and_accept_boundaries(self):
        # Forward undershoot, forward overshoot, and backward overshoot all exceed the target band
        # even though each jump is well beyond normal playback progress.
        for index, changes in (
            (0, dict(elapsed_ms=500, confirmed_ms=30000)),   # distance = -3300 < -1000
            (0, dict(elapsed_ms=600, confirmed_ms=32299)),   # distance = -1001 < -1000
            (0, dict(elapsed_ms=600, confirmed_ms=34901)),   # distance = 1601 > 1600
            (1, dict(elapsed_ms=850, confirmed_ms=15000)),   # distance = 3300 > 1850
            (1, dict(elapsed_ms=850, confirmed_ms=10699)),   # distance = -1001 < -1000
        ):
            data = live_report()
            data["phases"]["timeline"]["seek_jumps"][index].update(changes)
            with self.subTest(index=index, changes=changes), self.assertRaisesRegex(ValueError, "seek"):
                scroll.validate_run(data)

        # Exact target-band boundaries [-1000, elapsed_ms + 1000] are accepted.
        for index, confirmed_ms in ((0, 32300), (0, 34900), (1, 10700), (1, 13550)):
            data = live_report()
            data["phases"]["timeline"]["seek_jumps"][index]["confirmed_ms"] = confirmed_ms
            with self.subTest(index=index, confirmed_ms=confirmed_ms):
                scroll.validate_run(data)

    def test_nonmonotonic_faulty_and_incomplete_samples_are_not_cpu_evidence(self):
        for rows in ([], [[0, 100], [100, 110]], [[0, 0], [10, 4], [10, 4]],
                     [[0, 0], [10, 4], [20, 2]], [[0, -1], [10, 3], [20, 4]],
                     [[0, 0], [10, 3], [20, float("nan")]]):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                scroll.process_metrics(rows)

    def test_live_runs_reject_unverified_phase_identity_refresh_or_clock(self):
        for key, value in (("playing", False), ("load_id", 9), ("track_id", "track-2"),
                           ("refresh_hz", [120, 60]), ("refresh_hz", [120, float("nan")])):
            data = live_report()
            data["process_cpu"]["phases"]["selector"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                scroll.validate_run(data)
        for key, value in (("period_us", 10), ("clock", "FrameTiming"), ("phases", {}),
                           ("columns", ["wall_ms", "cpu_ms"])):
            data = live_report()
            data["process_cpu"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                scroll.validate_run(data)
        data = live_report()
        data["phases"]["selector"]["destinations"] = [1, 0] * 3
        with self.assertRaises(ValueError):
            scroll.validate_run(data)


class MetricsAndSummaryTests(unittest.TestCase):
    def test_distinguishes_pipelined_span_from_actual_stage_misses(self):
        budget = 8333.33
        frames = [
            [10000, 2300, 5400, 9200],  # span > budget, neither stage missed
            [18333, 3100, 5100, 9800],  # span > budget, neither stage missed
            [26666, 1500, 3000, 5500],  # all under budget
        ]
        metrics = scroll.phase_metrics(frames, budget)
        self.assertEqual(metrics["frames"], 3)
        self.assertEqual(metrics["UI"]["misses"], 0)
        self.assertEqual(metrics["raster"]["misses"], 0)
        self.assertEqual(metrics["frame"]["misses"], 0)
        self.assertEqual(metrics["span"]["over_refresh"], 2)

        report = make_report({"first": {"frames": frames}}, budget_us=budget)
        summary = scroll.format_summary(report)
        lines = {
            line.split()[1]: line
            for line in summary.splitlines()
            if line.startswith("first")
        }
        self.assertRegex(lines["UI"], r"\b0\s+-\s*$")
        self.assertRegex(lines["raster"], r"\b0\s+-\s*$")
        self.assertRegex(lines["frame"], r"\b0\s+-\s*$")
        self.assertRegex(lines["span"], r"-\s+2\s*$")

    def test_frame_misses_do_not_double_count_simultaneous_ui_and_raster_overruns(self):
        budget = 8333.33
        frames = [
            [10000, 9000, 9500, 19000],  # both UI and raster over budget -> 1 frame miss
            [18333, 9100, 4000, 14000],  # UI-only miss -> +1
            [26666, 3000, 8800, 13000],  # raster-only miss -> +1
            [35000, 3000, 5000, 10000],  # span-only overrun -> 0 frame misses
        ]
        metrics = scroll.phase_metrics(frames, budget)
        self.assertEqual(metrics["UI"]["misses"], 2)
        self.assertEqual(metrics["raster"]["misses"], 2)
        self.assertEqual(metrics["frame"]["misses"], 3)
        self.assertEqual(metrics["span"]["over_refresh"], 4)

    def test_handles_empty_phase_and_legacy_schema_without_metadata(self):
        report = make_report({"first": {"frames": []}})
        del report["mode"]
        summary = scroll.format_summary(report)
        self.assertNotIn("Run:", summary)
        self.assertIn("first", summary)
        self.assertIn("Flutter timings at 120.0 Hz", summary)

    def test_preserves_all_cli_phases_and_derived_warm_phase(self):
        report = make_report()
        summary = scroll.format_summary(report)
        for phase in (*ALL_PHASES, "warm"):
            self.assertRegex(summary, rf"(?m)^{re.escape(phase)}\s+UI\b")


class MetadataTests(unittest.TestCase):
    def test_device_metadata_parses_physical_device(self):
        stdout = "\n".join(
            [
                "ro.product.manufacturer=Google",
                "ro.product.model=Pixel 9",
                "ro.build.version.release=15",
                "ro.build.version.sdk=35",
                "ro.product.cpu.abi=arm64-v8a",
                "ro.kernel.qemu=0",
                "ro.build.characteristics=nosdcard",
                "ro.hardware=tokay",
            ]
        )

        def fake_run(*args, **kwargs):
            return subprocess.CompletedProcess(args[0], 0, stdout=stdout, stderr="")

        info = scroll.device_metadata("ABC123", run=fake_run)
        self.assertEqual(
            info,
            {
                "id": "ABC123",
                "emulator": False,
                "manufacturer": "Google",
                "model": "Pixel 9",
                "android_release": "15",
                "sdk_int": 35,
                "abi": "arm64-v8a",
            },
        )

    def test_device_metadata_labels_emulator_and_handles_adb_error(self):
        stdout = "\n".join(
            [
                "ro.product.manufacturer=Google",
                "ro.product.model=sdk_gphone64_arm64",
                "ro.build.version.release=14",
                "ro.build.version.sdk=34",
                "ro.product.cpu.abi=arm64-v8a",
                "ro.kernel.qemu=1",
                "ro.build.characteristics=emulator",
                "ro.hardware=ranchu",
            ]
        )

        def fake_run(*args, **kwargs):
            return subprocess.CompletedProcess(args[0], 0, stdout=stdout, stderr="")

        info = scroll.device_metadata("emulator-5554", run=fake_run)
        self.assertTrue(info["emulator"])

        def fail_run(*args, **kwargs):
            raise FileNotFoundError("adb not found")

        fallback = scroll.device_metadata("emulator-5554", run=fail_run)
        self.assertEqual(fallback, {"id": "emulator-5554", "emulator": True})

    def test_enrich_and_format_metadata_include_sha_device_mode_and_time(self):
        enriched = scroll.enrich_report(
            make_report(),
            device={
                "id": "emulator-5554",
                "emulator": True,
                "manufacturer": "Google",
                "model": "Pixel 8",
                "android_release": "14",
                "sdk_int": 34,
            },
            mode="profile",
            git_info={"sha": "5d35f29c177e", "short_sha": "5d35f29", "dirty": True},
            recorded_at="2026-12-16T18:30:00Z",
        )
        header = scroll.format_metadata(enriched)
        self.assertIn("sha=5d35f29 (dirty)", header)
        self.assertIn("mode=profile", header)
        self.assertIn("device=Google Pixel 8 (emulator) [emulator-5554] Android 14 (API 34)", header)
        self.assertIn("time=2026-12-16T18:30:00Z", header)


class CliAndTemplateTests(unittest.TestCase):
    def test_device_sdk_preflight_requires_plugin_platform_and_correct_cmake(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(
            scroll.os.environ, {"ANDROID_HOME": tmp, "ANDROID_SDK_ROOT": tmp},
        ):
            for item in ("platforms/android-37.1/android.jar", "cmake/4.1.2/bin/cmake",
                         "build-tools/37.0.0/aapt2", "ndk/30.0.16248370/source.properties"):
                path = Path(tmp) / item
                path.parent.mkdir(parents=True)
                path.touch()
            with self.assertRaisesRegex(ValueError, "android-36.*cmake/3.22.1"):
                scroll.check_profile_sdk()
            for item in ("platforms/android-36/android.jar", "cmake/3.22.1/bin/cmake"):
                path = Path(tmp) / item
                path.parent.mkdir(parents=True)
                path.touch()
            scroll.check_profile_sdk()
            scroll.os.environ["ANDROID_SDK_ROOT"] = tmp + "/other"
            with self.assertRaisesRegex(ValueError, "ANDROID_SDK_ROOT"):
                scroll.check_profile_sdk()

    def test_device_sdk_preflight_normalizes_trailing_slashes_and_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            sdk = Path(tmp) / "sdk"
            for item in (
                "platforms/android-36/android.jar",
                "platforms/android-37.1/android.jar",
                "cmake/3.22.1/bin/cmake",
                "build-tools/37.0.0/aapt2",
                f"ndk/{scroll.evidence.NDK}/source.properties",
            ):
                path = sdk / item
                path.parent.mkdir(parents=True)
                path.touch()
            link = Path(tmp) / "sdk-link"
            link.symlink_to(sdk)

            for env in (
                {"ANDROID_HOME": str(sdk) + "/", "ANDROID_SDK_ROOT": str(sdk)},
                {"ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": str(sdk) + "/"},
                {"ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": str(link)},
                {"ANDROID_HOME": str(link) + "/", "ANDROID_SDK_ROOT": str(sdk)},
                {"ANDROID_HOME": str(sdk)},
            ):
                with self.subTest(env=env), mock.patch.dict(scroll.os.environ, env, clear=True):
                    scroll.check_profile_sdk()

            for env in (
                {"ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": ""},
                {"ANDROID_SDK_ROOT": str(sdk)},
            ):
                with self.subTest(env=env), mock.patch.dict(scroll.os.environ, env, clear=True):
                    with self.assertRaisesRegex(ValueError, "ANDROID_SDK_ROOT"):
                        scroll.check_profile_sdk()

    def test_cli_summarize_offline(self):
        report = scroll.enrich_report(
            make_report(),
            device={"id": "SERIAL-1", "emulator": False, "model": "Pixel 9"},
            mode="profile",
            git_info={"sha": "5d35f29", "short_sha": "5d35f29", "dirty": False},
            recorded_at="2026-12-16T18:30:00Z",
        )
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(report))
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = scroll.main(["--summarize", str(path)])
        self.assertEqual(rc, 0)
        out = buf.getvalue()
        self.assertIn("sha=5d35f29", out)
        self.assertIn("mode=profile", out)
        self.assertIn("device=Pixel 9 [SERIAL-1]", out)
        self.assertIn("time=2026-12-16T18:30:00Z", out)
        self.assertIn("warm", out)

    def test_cli_summarize_expected_refresh_hz_tolerance_boundaries(self):
        report = make_report()  # reported 120.0 Hz, no per-phase samples
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(report))
            for expected in ("120", "119.5", "120.5"):
                with self.subTest(expected=expected):
                    buf = io.StringIO()
                    with contextlib.redirect_stdout(buf):
                        rc = scroll.main(
                            ["--summarize", str(path), "--expected-refresh-hz", expected]
                        )
                    self.assertEqual(rc, 0)
                    self.assertIn("Flutter timings at 120.0 Hz", buf.getvalue())
            for expected in ("119", "121", "60"):
                with self.subTest(expected=expected):
                    with self.assertRaisesRegex(ValueError, "mismatch"):
                        scroll.main(["--summarize", str(path), "--expected-refresh-hz", expected])
            # A report without a reported rate cannot verify the expectation.
            del report["refresh_rate_hz"]
            path.write_text(json.dumps(report))
            with self.assertRaisesRegex(ValueError, "mismatch"):
                scroll.main(["--summarize", str(path), "--expected-refresh-hz", "120"])

    def test_cli_summarize_expected_refresh_hz_checks_per_phase_samples(self):
        report = live_report()  # reported 120.0 Hz, per-phase samples [120.0, 119.9]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(report))
            with contextlib.redirect_stdout(io.StringIO()):
                rc = scroll.main(["--summarize", str(path), "--expected-refresh-hz", "120"])
            self.assertEqual(rc, 0)

            # A sample exactly 0.5 Hz from the expected rate still passes.
            report["process_cpu"]["phases"]["fling"]["refresh_hz"] = [120.0, 119.5]
            path.write_text(json.dumps(report))
            with contextlib.redirect_stdout(io.StringIO()):
                rc = scroll.main(["--summarize", str(path), "--expected-refresh-hz", "120"])
            self.assertEqual(rc, 0)

            # Beyond 0.5 Hz the sample fails even though the reported rate matches.
            report["process_cpu"]["phases"]["fling"]["refresh_hz"] = [120.0, 119.4]
            path.write_text(json.dumps(report))
            with self.assertRaisesRegex(ValueError, "fling"):
                scroll.main(["--summarize", str(path), "--expected-refresh-hz", "120"])

    def test_cli_summarize_without_expected_refresh_hz_keeps_default_behavior(self):
        # Without the flag, offline summarize never inspected refresh rates.
        report = live_report()
        report["refresh_rate_hz"] = 90.0
        report["budget_us"] = 1_000_000 / 90.0
        report["process_cpu"]["phases"]["fling"]["refresh_hz"] = [120.0, 60.0]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(report))
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = scroll.main(["--summarize", str(path)])
        self.assertEqual(rc, 0)
        self.assertIn("Flutter timings at 90.0 Hz", buf.getvalue())

    def test_cli_expected_refresh_hz_rejects_invalid_values_and_stage_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(make_report()))
            for argv in (
                ["--summarize", str(path), "--expected-refresh-hz", "0"],
                ["--summarize", str(path), "--expected-refresh-hz", "-1"],
                ["--summarize", str(path), "--expected-refresh-hz", "nan"],
                ["--summarize", str(path), "--expected-refresh-hz", "inf"],
                ["-d", "DEV-42", "--expected-refresh-hz", "nan"],
                ["--stage-check", "--expected-refresh-hz", "120"],
            ):
                with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as cm:
                        scroll.main(argv)
                    self.assertEqual(cm.exception.code, 2)

    def test_expected_refresh_hz_rejects_incomplete_schema_two(self):
        for samples in (None, [], [120], [120, None], [120, float("nan")]):
            report = live_report()
            report["process_cpu"]["phases"]["fling"]["refresh_hz"] = samples
            with self.subTest(samples=samples), self.assertRaises(ValueError):
                scroll.check_expected_refresh_hz(report, 120)
        report = live_report()
        phases = report["process_cpu"]["phases"]
        phases["unexpected"] = phases["idle_playing"]
        with self.assertRaisesRegex(ValueError, "Unexpected or missing refresh"):
            scroll.check_expected_refresh_hz(report, 120)
        del phases["unexpected"], phases["idle_playing"]
        with self.assertRaisesRegex(ValueError, "Unexpected or missing refresh"):
            scroll.check_expected_refresh_hz(report, 120)

    def test_check_expected_refresh_hz_guard_and_validate_run_integration(self):
        data = live_report()
        scroll.check_expected_refresh_hz(data, 120.0)
        for bad in (0, -1.0, float("nan"), float("inf")):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                scroll.check_expected_refresh_hz(data, bad)
        with self.assertRaisesRegex(ValueError, "mismatch"):
            scroll.validate_run(live_report(), expected_refresh_hz=60.0)

    def exercise_device(self, root, *, raw=None, failure=None, source_changed=False,
                        extra_args=()):
        stage_app = root / "staged"
        stage_app.mkdir(exist_ok=True)
        (stage_app / "pubspec.lock").write_text("staged lock")
        sha = "5d35f29" + "0" * 33
        source = {"sha": sha, "dirty": True, "diff_sha256": "e" * 64}
        native = {"source": source, "library_sha256": "f" * 64}
        preflight = {"apk_sha256": "a" * 64, "native": native}
        after = {**source, "dirty": False} if source_changed else source
        device = {"id": "DEV-42", "emulator": False, "model": "Pixel 9",
                  "sdk_int": 35, "abi": "arm64-v8a"}
        drives = []

        def fake_drive(cmd, *, cwd, check, env=None):
            if cmd[1] == "build":
                self.assertIn("--target=integration_test/scroll_test.dart", cmd)
            else:
                self.assertIn("--use-application-binary=build/app/outputs/flutter-apk/app-profile.apk", cmd)
                self.assertIn("--profile", cmd)
                self.assertIn("DEV-42", cmd)
                drives.append(cmd)
                out_dir = Path(env["BENCH_OUTPUT_DIR"])
                (out_dir / "scroll_raw.json").write_text(json.dumps(raw or live_report()))
                if failure is not None:
                    raise failure
            return subprocess.CompletedProcess(cmd, 0)

        with (
            mock.patch.object(scroll, "APP", root),
            mock.patch.object(scroll, "check_profile_sdk"),
            mock.patch.object(scroll, "stage", return_value=(stage_app, native)),
            mock.patch.object(scroll.subprocess, "run", side_effect=fake_drive),
            mock.patch.object(scroll.evidence, "source_info", side_effect=[source, after]),
            mock.patch.object(scroll.evidence, "inspect_apk", return_value=preflight),
            mock.patch.object(scroll, "device_metadata", return_value=device),
            mock.patch.object(scroll, "utc_now", return_value="2026-12-16T18:30:00Z"),
            contextlib.redirect_stdout(io.StringIO()) as buf,
        ):
            try:
                self.assertEqual(scroll.main(["-d", "DEV-42", *extra_args]), 0)
            finally:
                self.assertEqual(len(drives), int(not source_changed))
        self.assertIn("sha=5d35f29", buf.getvalue())

    def test_device_runs_never_overwrite_an_attempt_even_in_the_same_second(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.exercise_device(root)
            self.exercise_device(root)
            runs = list((root / "build/bench/runs").iterdir())
            self.assertEqual(len(runs), 2)
            for run in runs:
                saved = json.loads((run / "scroll_frames.json").read_text())
                self.assertEqual(saved["mode"], "profile")
                self.assertEqual(saved["process_cpu_summary"]["timeline"]["p95_pct"], 200.0)
                self.assertEqual(saved["recorded_at"], "2026-12-16T18:30:00Z")
                self.assertEqual(saved["git"]["diff_sha256"], "e" * 64)
                self.assertEqual(saved["device"]["id"], "DEV-42")
                self.assertEqual(saved["apk"]["apk_sha256"], "a" * 64)
                self.assertEqual(saved["apk"]["native"]["library_sha256"], "f" * 64)
                self.assertRegex(saved["staged_lock_sha256"], r"^[0-9a-f]{64}$")
                self.assertEqual(json.loads((run / "attempt.json").read_text())["status"], "complete")

    def test_failed_or_interrupted_runs_keep_raw_progress_not_a_success_report(self):
        for error, status in ((KeyboardInterrupt(), "interrupted"), (RuntimeError("pause"), "failed")):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                with self.assertRaises(type(error)):
                    self.exercise_device(root, failure=error)
                run, = (root / "build/bench/runs").iterdir()
                self.assertFalse((run / "scroll_frames.json").exists())
                self.assertTrue((run / "scroll_raw.json").is_file())
                attempt = json.loads((run / "attempt.json").read_text())
                self.assertEqual(attempt["status"], status)
                self.assertEqual(attempt["apk"]["apk_sha256"], "a" * 64)

    def test_sources_changing_during_staging_abort_before_drive(self):
        with tempfile.TemporaryDirectory() as tmp, self.assertRaisesRegex(ValueError, "changed"):
            self.exercise_device(Path(tmp), source_changed=True)

    def test_value_of_build_mode_and_complete_phase_set_are_required_on_live_runs(self):
        for override in ({"mode": "debug"}, {"mode": "release"}, {"mode": None},
                         {"phases": {}}, {"refresh_rate_hz": 0}):
            with self.subTest(override=override), tempfile.TemporaryDirectory() as tmp:
                with self.assertRaises(ValueError):
                    self.exercise_device(Path(tmp), raw={**live_report(), **override})

    def test_device_run_with_matching_expected_refresh_hz_completes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.exercise_device(root, extra_args=["--expected-refresh-hz", "120"])
            run, = (root / "build/bench/runs").iterdir()
            self.assertEqual(json.loads((run / "attempt.json").read_text())["status"], "complete")
            self.assertTrue((run / "scroll_frames.json").is_file())

    def test_device_run_fails_before_complete_on_expected_refresh_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaisesRegex(ValueError, "mismatch"):
                self.exercise_device(root, extra_args=["--expected-refresh-hz", "60"])
            run, = (root / "build/bench/runs").iterdir()
            self.assertFalse((run / "scroll_frames.json").exists())
            self.assertTrue((run / "scroll_raw.json").is_file())
            attempt = json.loads((run / "attempt.json").read_text())
            self.assertEqual(attempt["status"], "failed")
            self.assertIn("mismatch", attempt["error"])
            # Evidence recorded before the failure is preserved.
            self.assertEqual(attempt["apk"]["apk_sha256"], "a" * 64)
            self.assertEqual(attempt["device"]["id"], "DEV-42")
            self.assertRegex(attempt["staged_lock_sha256"], r"^[0-9a-f]{64}$")

    def test_device_run_checks_per_phase_samples_against_expected_rate(self):
        # 119.6 Hz samples are stable against the reported 120.0 Hz (the existing
        # check) but 0.8 Hz from the expected 120.4 Hz, so only the new check
        # can reject this run.
        raw = live_report()
        for row in raw["process_cpu"]["phases"].values():
            row["refresh_hz"] = [120.0, 119.6]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaisesRegex(ValueError, "mismatch"):
                self.exercise_device(root, raw=raw,
                                     extra_args=["--expected-refresh-hz", "120.4"])
            run, = (root / "build/bench/runs").iterdir()
            attempt = json.loads((run / "attempt.json").read_text())
            self.assertEqual(attempt["status"], "failed")
            self.assertIn("119.6", attempt["error"])
            self.assertFalse((run / "scroll_frames.json").exists())

    def test_stage_copies_window_helper_and_rewrites_gradle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            fake_sdk = root / "sdk"
            (fake_sdk / "packages/integration_test/android").mkdir(parents=True)
            (fake_sdk / "packages/integration_test/android/build.gradle").write_text("// plugin\n")

            fake_repo = root / "repo"
            fake_app = fake_repo / "apps/flutter"
            for rel in (
                "apps/flutter/lib",
                "apps/flutter/fonts",
                "apps/flutter/android/app/src/main",
                "apps/flutter/build/app/rust/jniLibs/arm64-v8a",
                "apps/android/playback",
                "apps/android/gradle",
            ):
                (fake_repo / rel).mkdir(parents=True)
            (fake_app / "pubspec.yaml").write_text("name: vehicoule\ndev_dependencies:\n")
            (fake_app / "pubspec.lock").write_text("packages: {}\n")
            (fake_app / "android/local.properties").write_text(f"flutter.sdk={fake_sdk}\n")
            (fake_app / "android/settings.gradle.kts").write_text("// settings\n")
            (fake_app / "android/app/src/main/AndroidManifest.xml").write_text(
                '<application android:label="${appLabel}"/>\n'
            )
            activity = Path("android/app/src/main/kotlin/org/vehicoule/flutter/MainActivity.kt")
            (fake_app / activity).parent.mkdir(parents=True)
            (fake_app / activity).write_text("super.configureFlutterEngine(flutterEngine)")
            (fake_app / "android/app/build.gradle.kts").write_text(
                'plugins {}\n'
                'val rustJniLibs = ""\n'
                'android {\n'
                '    sourceSets.getByName("main") {}\n'
                '    compileOptions {}\n'
                '    defaultConfig {\n'
                '        applicationId = "org.vehicoule.flutter"\n'
                '    }\n'
                '}\n'
            )

            calls = []

            def fake_run(cmd, **kwargs):
                calls.append(cmd)
                return subprocess.CompletedProcess(cmd, 0)

            stage_root = root / "stage"
            stage_root.mkdir()
            jni = fake_app / "build/app/rust/jniLibs"
            lib = jni / scroll.evidence.LIBRARY
            raw = b"\x7fELF\x02\x01" + bytes(10) + b"\x03\x00\xb7\x00" + b"source"
            lib.write_bytes(raw)
            (lib.parent / "unexpected.so").write_bytes(b"not an input")
            source = {"sha": "1" * 40, "dirty": False}
            with mock.patch.object(scroll, "APP", fake_app):
                with self.assertRaises(FileNotFoundError):
                    scroll.stage(stage_root, source=source, run=fake_run)
                native = scroll.evidence.native_record(jni, source)
                scroll.evidence.receipt(jni).write_text(json.dumps(native))
                with self.assertRaisesRegex(ValueError, "stale"):
                    scroll.stage(stage_root, source={"sha": "2" * 40}, run=fake_run)
                self.assertEqual(calls, [])
                staged, used = scroll.stage(stage_root, source=source, run=fake_run, offline=True)
            self.assertEqual(used, native)
            staged_lib = staged / "android/app/src/main/jniLibs" / scroll.evidence.LIBRARY
            self.assertEqual(staged_lib.read_bytes(), raw)
            self.assertFalse((staged_lib.parent / "unexpected.so").exists())

            self.assertIn(["flutter", "pub", "get", "--offline"], calls)
            self.assertIn("FLAG_KEEP_SCREEN_ON", (staged / activity).read_text())
            self.assertTrue((staged / "integration_test/scroll_test.dart").is_file())
            self.assertTrue((staged / "integration_test/scroll_window.dart").is_file())
            self.assertTrue((staged / "test_driver/scroll_driver.dart").is_file())
            self.assertIn(
                'applicationId = "org.vehicoule.flutter.scrolltest"',
                (staged / "android/app/build.gradle.kts").read_text(),
            )
            self.assertIn(
                "integration_test:",
                (staged / "pubspec.yaml").read_text(),
            )


class GateAndNewPhasesTests(unittest.TestCase):
    def test_phase_metrics_reports_ui_and_raster_means_and_p95(self):
        frames = [
            [10000, 400, 1200, 2000],
            [18333, 600, 1800, 2800],
            [26666, 800, 2400, 3600],
            [35000, 1000, 3000, 4400],
        ]
        metrics = scroll.phase_metrics(frames, 8333.33)
        self.assertEqual(metrics["frames"], 4)
        self.assertAlmostEqual(metrics["ui_mean_ms"], 0.7)
        self.assertAlmostEqual(metrics["ui_p95_ms"], 1.0)
        self.assertAlmostEqual(metrics["raster_mean_ms"], 2.1)
        self.assertAlmostEqual(metrics["raster_p95_ms"], 3.0)
        self.assertAlmostEqual(metrics["UI"]["mean"], 0.7)
        self.assertAlmostEqual(metrics["raster"]["mean"], 2.1)

    def test_ui_gate_flags_mean_p95_and_idle_stray_frames(self):
        # 18 fast frames (0.5 ms) + 2 spikes (1.4 ms): mean = 0.59 ms <= 1.0, p95 = 1.4 ms > 1.0
        spike_frames = [[10000 + i * 8333, 500, 1500, 2500] for i in range(18)] + [
            [10000 + i * 8333, 1400, 2000, 3800] for i in (18, 19)
        ]
        fast_frames = [[10000 + i * 8333, 600, 1800, 2800] for i in range(10)]
        slow_frames = [[10000 + i * 8333, 1200, 1800, 3400] for i in range(10)]
        report = make_report(
            {
                "tab_switch": {"frames": fast_frames},
                "explore_scroll": {"frames": spike_frames},
                "carousel_fling": {"frames": slow_frames},
                "idle_paused": {"frames": [[10000, 500, 1000, 2000]] * 3},
            }
        )
        gates = scroll.evaluate_gates(report)
        self.assertFalse(gates["pass"])
        self.assertTrue(gates["phases"]["tab_switch"]["pass"])
        self.assertEqual(gates["phases"]["tab_switch"]["failures"], [])
        self.assertFalse(gates["phases"]["explore_scroll"]["pass"])
        self.assertEqual(gates["phases"]["explore_scroll"]["failures"], ["ui_p95_ms"])
        self.assertFalse(gates["phases"]["carousel_fling"]["pass"])
        self.assertEqual(gates["phases"]["carousel_fling"]["failures"], ["ui_mean_ms", "ui_p95_ms"])
        self.assertFalse(gates["phases"]["idle_paused"]["pass"])
        self.assertEqual(gates["phases"]["idle_paused"]["failures"], ["idle_frames>2"])

        summary = scroll.format_summary(report)
        self.assertIn("Gate (UI mean/p95 <= 1.00 ms; raster mean/p95 <= 8.33 ms; "
                      "frame_misses <= 0; idle_paused <= 2 frames): FAIL", summary)
        self.assertIn("ui_mean_ms", summary)
        self.assertIn("ui_p95_ms", summary)
        self.assertIn("raster_mean_ms", summary)
        self.assertIn("raster_p95_ms", summary)
        self.assertIn("FAIL (3/2 stray idle frames)", summary)
        self.assertIn("FAIL (ui_p95_ms)", summary)
        self.assertIn("FAIL (ui_mean_ms, ui_p95_ms)", summary)

        # Relaxing both gates passes the same recording.
        relaxed = scroll.evaluate_gates(report, ui_gate_ms=1.5, idle_max_frames=3)
        self.assertTrue(relaxed["pass"])
        relaxed_summary = scroll.format_summary(report, ui_gate_ms=1.5, idle_max_frames=3)
        self.assertIn("frame_misses <= 0; idle_paused <= 3 frames): PASS", relaxed_summary)
        self.assertIn("PASS (3/3 idle frames)", relaxed_summary)

    def test_idle_paused_allows_up_to_two_stray_frames_and_rejects_invalid_gate_args(self):
        for count, expected_pass in ((0, True), (1, True), (2, True), (3, False)):
            report = make_report({"idle_paused": {"frames": [[10000, 400, 900, 1500]] * count}})
            with self.subTest(count=count):
                gates = scroll.evaluate_gates(report)
                self.assertEqual(gates["phases"]["idle_paused"]["pass"], expected_pass)
                self.assertEqual(gates["phases"]["idle_paused"]["frames"], count)

        report = make_report({"first": {"frames": [[10000, 500, 1000, 2000]]}})
        for bad_gate in (0, -1.0, float("nan"), float("inf")):
            with self.subTest(bad_gate=bad_gate), self.assertRaises(ValueError):
                scroll.evaluate_gates(report, ui_gate_ms=bad_gate)
        for bad_idle in (-1, True, 1.5):
            with self.subTest(bad_idle=bad_idle), self.assertRaises(ValueError):
                scroll.evaluate_gates(report, idle_max_frames=bad_idle)

    def test_cli_summarize_json_ui_gate_ms_and_fail_on_gate(self):
        fast = [[10000 + i * 8333, 800, 2200, 3500] for i in range(4)]
        # Build a complete report: --summarize now requires all expected phases.
        phases = {
            name: {
                "legs": 1 if name == "idle_paused" else 2,
                "playing": name not in ("paused", "idle_paused"),
                "frames": [] if name == "idle_paused" else list(fast),
            }
            for name in ALL_PHASES
        }
        report = make_report(phases)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(report))

            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = scroll.main(["--summarize", str(path), "--json", "--fail-on-gate"])
            self.assertEqual(rc, 0)
            payload = json.loads(buf.getvalue())
            self.assertTrue(payload["pass"])
            self.assertEqual(payload["ui_gate_ms"], 1.0)
            self.assertEqual(payload["idle_max_frames"], 2)
            self.assertEqual(payload["missing_phases"], [])
            self.assertAlmostEqual(payload["phases"]["tab_switch"]["ui_mean_ms"], 0.8)
            self.assertAlmostEqual(payload["phases"]["tab_switch"]["ui_p95_ms"], 0.8)
            self.assertAlmostEqual(payload["phases"]["tab_switch"]["raster_mean_ms"], 2.2)
            self.assertAlmostEqual(payload["phases"]["tab_switch"]["raster_p95_ms"], 2.2)
            self.assertEqual(payload["phases"]["tab_switch"]["frames"], 4)
            self.assertEqual(payload["phases"]["idle_paused"]["frames"], 0)
            self.assertTrue(payload["phases"]["idle_paused"]["pass"])

            # Tighten UI gate below 0.8 ms -> fails with exit code 1 under --fail-on-gate.
            buf_fail = io.StringIO()
            with contextlib.redirect_stdout(buf_fail):
                rc_fail = scroll.main(
                    ["--summarize", str(path), "--ui-gate-ms", "0.5", "--fail-on-gate"]
                )
            self.assertEqual(rc_fail, 1)
            self.assertIn("idle_paused <= 2 frames): FAIL", buf_fail.getvalue())

    def test_cli_summarize_rejects_partial_report_as_fail(self):
        # A single-phase partial report must FAIL, not PASS, under --summarize.
        fast = [[10000 + i * 8333, 500, 1500, 2500] for i in range(4)]
        report = make_report({"tab_switch": {"frames": fast}})
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "scroll_frames.json"
            path.write_text(json.dumps(report))
            # JSON output: check the missing_phases field.
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = scroll.main(["--summarize", str(path), "--json", "--fail-on-gate"])
            self.assertEqual(rc, 1)
            payload = json.loads(buf.getvalue())
            self.assertFalse(payload["pass"])
            self.assertTrue(payload["missing_phases"])
            self.assertIn("explore_scroll", payload["missing_phases"])
            # Text output: check the "Missing phases:" line.
            buf_text = io.StringIO()
            with contextlib.redirect_stdout(buf_text):
                rc_text = scroll.main(["--summarize", str(path), "--fail-on-gate"])
            self.assertEqual(rc_text, 1)
            self.assertIn("Missing phases:", buf_text.getvalue())

    def test_validate_run_enforces_new_phases_and_attaches_gate_summary(self):
        data = live_report()
        scroll.validate_run(data)
        self.assertIn("gate_summary", data)
        self.assertTrue(data["gate_summary"]["phases"]["tab_switch"]["pass"])
        self.assertTrue(data["gate_summary"]["phases"]["explore_scroll"]["pass"])
        self.assertTrue(data["gate_summary"]["phases"]["carousel_fling"]["pass"])
        self.assertTrue(data["gate_summary"]["phases"]["idle_paused"]["pass"])
        # Default live_report has 2.0 ms UI on 'first', so overall 1.0 ms gate is False.
        self.assertFalse(data["gate_summary"]["pass"])

        # Bad tab_switch route is rejected.
        bad_tabs = live_report()
        bad_tabs["phases"]["tab_switch"]["destinations"] = [1, 2, 1, 0, 1, 0]
        with self.assertRaisesRegex(ValueError, "tab_switch"):
            scroll.validate_run(bad_tabs)

        # Bad explore_scroll legs is rejected.
        bad_explore = live_report()
        bad_explore["phases"]["explore_scroll"]["legs"] = 2
        with self.assertRaisesRegex(ValueError, "explore_scroll"):
            scroll.validate_run(bad_explore)

        # Bad carousel_fling legs is rejected.
        bad_carousel = live_report()
        bad_carousel["phases"]["carousel_fling"]["legs"] = 1
        with self.assertRaisesRegex(ValueError, "carousel_fling"):
            scroll.validate_run(bad_carousel)

        # Inverted or malformed idle_paused windows are rejected cleanly as ValueError.
        bad_idle_window = live_report()
        bad_idle_window["phases"]["idle_paused"]["windows_us"] = [[500, 500]]
        with self.assertRaisesRegex(ValueError, "idle_paused"):
            scroll.validate_run(bad_idle_window)

        for malformed in ("bad", [123], [[True, 200]], [[100, "200"]]):
            bad_shape = live_report()
            bad_shape["phases"]["idle_paused"]["windows_us"] = malformed
            with self.assertRaisesRegex(ValueError, "idle_paused"):
                scroll.validate_run(bad_shape)

        bad_idle_frames = live_report()
        bad_idle_frames["phases"]["idle_paused"]["frames"] = None
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            scroll.validate_run(bad_idle_frames)

        # Empty frames for interactive phases are still rejected.
        empty_explore = live_report()
        empty_explore["phases"]["explore_scroll"]["frames"] = []
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            scroll.validate_run(empty_explore)

    def test_raster_only_regression_fails_gate(self):
        # B2: ui=0.5ms (well under 1.0ms gate) but raster=100ms must FAIL.
        fast_ui_slow_raster = [[10000 + i * 8333, 500, 100000, 101000] for i in range(4)]
        report = make_report({"tab_switch": {"frames": fast_ui_slow_raster}})
        gates = scroll.evaluate_gates(report)
        self.assertFalse(gates["pass"])
        row = gates["phases"]["tab_switch"]
        self.assertFalse(row["pass"])
        self.assertIn("raster_mean_ms", row["failures"])
        self.assertIn("raster_p95_ms", row["failures"])
        self.assertIn("frame_misses>0", row["failures"])
        # UI alone is fine.
        self.assertNotIn("ui_mean_ms", row["failures"])
        self.assertNotIn("ui_p95_ms", row["failures"])

        # With an explicit relaxed raster gate the same data can pass raster,
        # but frame_misses still fails because raster exceeds budget_us.
        relaxed = scroll.evaluate_gates(report, raster_gate_ms=200.0, max_frame_misses=10)
        self.assertTrue(relaxed["phases"]["tab_switch"]["pass"])

        # Bad raster_gate_ms values are rejected.
        for bad in (0, -1.0, float("nan"), float("inf")):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                scroll.evaluate_gates(report, raster_gate_ms=bad)
        for bad in (-1, True, 1.5):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                scroll.evaluate_gates(report, max_frame_misses=bad)

    def test_frame_misses_gate_catches_budget_overruns(self):
        # Frames where UI or raster exceeds budget_us count as misses.
        budget = 8333.33
        over_budget = [[10000 + i * 8333, 500, 9000, 10000] for i in range(3)]
        report = make_report({"fling": {"frames": over_budget}}, budget_us=budget)
        gates = scroll.evaluate_gates(report)
        row = gates["phases"]["fling"]
        self.assertFalse(row["pass"])
        self.assertIn("frame_misses>0", row["failures"])
        self.assertEqual(row["frame_misses"], 3)
        # Allowing misses passes the misses check (raster 9ms > 8.33ms budget gate still fails).
        relaxed = scroll.evaluate_gates(report, max_frame_misses=5, raster_gate_ms=10.0)
        self.assertTrue(relaxed["phases"]["fling"]["pass"])

    def test_validate_run_rejects_nonmonotonic_frame_timestamps(self):
        # Duplicate timestamps.
        data = live_report()
        data["phases"]["first"]["frames"][1][0] = data["phases"]["first"]["frames"][0][0]
        with self.assertRaisesRegex(ValueError, "non-monotonic"):
            scroll.validate_run(data)
        # Out-of-order timestamps.
        data = live_report()
        frames = data["phases"]["first"]["frames"]
        frames[0][0], frames[1][0] = frames[1][0], frames[0][0]
        with self.assertRaisesRegex(ValueError, "non-monotonic"):
            scroll.validate_run(data)

    def test_validate_run_rejects_frames_outside_declared_windows(self):
        data = live_report()
        # Push a frame far outside every declared window for its phase.
        data["phases"]["first"]["frames"][0][0] = 99999999
        with self.assertRaisesRegex(ValueError, "outside all declared windows"):
            scroll.validate_run(data)

    def test_validate_run_rejects_truncated_leg_windows(self):
        # Remove all frames from one leg window of a multi-window phase.
        data = live_report()
        phase = data["phases"]["first"]
        # Keep only frames in the first window, drop the second window's frames.
        first_window_end = phase["windows_us"][0][1]
        phase["frames"] = [f for f in phase["frames"] if f[0] <= first_window_end]
        with self.assertRaisesRegex(ValueError, "no frames"):
            scroll.validate_run(data)

    def test_validate_run_idle_paused_allows_zero_frames(self):
        # idle_paused with zero frames and a valid window must pass frame validation.
        data = live_report()
        data["phases"]["idle_paused"]["frames"] = []
        scroll.validate_run(data)
        self.assertIn("gate_summary", data)

    def test_emulator_rejected_by_default_and_allowed_with_flag(self):
        emulator_device = {"id": "emulator-5554", "emulator": True, "model": "sdk_gphone64_arm64",
                           "sdk_int": 34, "abi": "arm64-v8a"}

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            run_dir = root / "run"
            run_dir.mkdir()
            staged = root / "staged"
            staged.mkdir()
            (staged / "pubspec.lock").write_text("staged lock")
            source = {"sha": "1" * 40, "dirty": False}
            attempt = {"status": "preflight"}

            def fake_run(cmd, **kwargs):
                return subprocess.CompletedProcess(cmd, 0)

            with (
                mock.patch.object(scroll, "check_profile_sdk"),
                mock.patch.object(scroll.evidence, "source_info", return_value=source),
                mock.patch.object(scroll, "stage", return_value=(staged, {"library_sha256": "f" * 64})),
                mock.patch.object(scroll.subprocess, "run", side_effect=fake_run),
                mock.patch.object(scroll.evidence, "inspect_apk", return_value={"apk_sha256": "a" * 64}),
                mock.patch.object(scroll, "device_metadata", return_value=emulator_device),
            ):
                # Emulator rejected by default.
                with self.assertRaisesRegex(ValueError, "emulator"):
                    scroll.run_profile(
                        "emulator-5554", root, run_dir, attempt,
                        offline=True, allow_emulator=False,
                    )
                # With allow_emulator=True the emulator check is skipped; the run
                # proceeds to the drive step (mocked), then scroll_raw.json is
                # missing -> FileNotFoundError expected.
                with self.assertRaises(FileNotFoundError):
                    scroll.run_profile(
                        "emulator-5554", root, run_dir, attempt,
                        offline=True, allow_emulator=True,
                    )

        # The gate summary JSON includes the device fingerprint with emulator flag.
        report = scroll.enrich_report(make_report(), device=emulator_device)
        payload = scroll.summary_json(report)
        self.assertEqual(payload["device"]["emulator"], True)
        self.assertEqual(payload["device"]["id"], "emulator-5554")


if __name__ == "__main__":
    unittest.main()
