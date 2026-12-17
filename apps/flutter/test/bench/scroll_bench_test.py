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
    "open_close",
    "timeline",
    "paused",
)


def make_report(phases=None, *, budget_us=8333.33, hz=120.0):
    if phases is None:
        phases = {
            name: {
                "legs": 2,
                "playing": name != "paused",
                "frames": [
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
    for phase in report["phases"].values():
        phase.update(track=report["track"], load_id=37,
                     windows_us=[[95000, 110000], [115000, 130000]])
    report["phases"]["selector"].update(
        destinations=[2, 1, 0, 1, 2, 0], legs=6,
        windows_us=[[i * 20000, i * 20000 + 12500] for i in range(6)],
        frames=[[i * 20000 + 8333, 2000, 3000, 6500] for i in range(6)],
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
            for name in (*ALL_PHASES, "idle_playing", "idle_paused")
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

    def exercise_device(self, root, *, raw=None, failure=None, source_changed=False):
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
                self.assertEqual(scroll.main(["-d", "DEV-42"]), 0)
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
                '<application android:label="Vehicoule"/>\n'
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


if __name__ == "__main__":
    unittest.main()
