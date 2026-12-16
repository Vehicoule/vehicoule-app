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
        "refresh_rate_hz": hz,
        "budget_us": budget_us,
        "track": {"id": "track-1", "title": "Fixture Track"},
        "columns": ["vsync_start_us", "build_us", "raster_us", "total_span_us"],
        "phases": phases,
    }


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

    def test_git_metadata_reads_repo_and_degrades_outside_git(self):
        info = scroll.git_metadata(scroll.REPO)
        self.assertRegex(info["sha"] or "", r"^[0-9a-f]{40}$")
        self.assertIsInstance(info["dirty"], bool)

        with tempfile.TemporaryDirectory() as tmp:
            missing = scroll.git_metadata(Path(tmp))
            self.assertEqual(missing, {"sha": None, "short_sha": None, "dirty": None})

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

    def test_cli_device_run_enriches_and_persists_report_offline(self):
        raw_report = make_report()
        with tempfile.TemporaryDirectory() as tmp:
            fake_app = Path(tmp) / "app"
            fake_app.mkdir()

            def fake_drive(cmd, *, cwd, check, env=None):
                if cmd[1] == "build":
                    self.assertIn("--target=integration_test/scroll_test.dart", cmd)
                    return subprocess.CompletedProcess(cmd, 0)
                self.assertIn("--use-application-binary=build/app/outputs/flutter-apk/app-profile.apk", cmd)
                self.assertIn("--profile", cmd)
                self.assertIn("DEV-42", cmd)
                out_dir = Path(env["BENCH_OUTPUT_DIR"])
                (out_dir / "scroll_frames.json").write_text(json.dumps(raw_report))
                return subprocess.CompletedProcess(cmd, 0)

            buf = io.StringIO()
            with (
                mock.patch.object(scroll, "APP", fake_app),
                mock.patch.object(scroll, "stage", return_value=fake_app),
                mock.patch.object(scroll.subprocess, "run", side_effect=fake_drive),
                mock.patch.object(
                    scroll,
                    "device_metadata",
                    return_value={"id": "DEV-42", "emulator": False, "model": "Pixel 9"},
                ),
                mock.patch.object(
                    scroll,
                    "git_metadata",
                    return_value={"sha": "5d35f29" + "0" * 33, "short_sha": "5d35f29", "dirty": False},
                ),
                mock.patch.object(scroll, "utc_now", return_value="2026-12-16T18:30:00Z"),
                contextlib.redirect_stdout(buf),
            ):
                rc = scroll.main(["-d", "DEV-42"])

            self.assertEqual(rc, 0)
            saved = json.loads((fake_app / "build/bench/scroll_frames.json").read_text())
            self.assertEqual(saved["mode"], "profile")
            self.assertEqual(saved["recorded_at"], "2026-12-16T18:30:00Z")
            self.assertEqual(saved["git"]["short_sha"], "5d35f29")
            self.assertEqual(saved["device"]["id"], "DEV-42")
            self.assertIn("sha=5d35f29", buf.getvalue())

    def test_template_keeps_trigger_frames_avoids_idle_tails_and_preserves_phases(self):
        tmpl = (scroll.HERE / "scroll_test.dart.tmpl").read_text()
        # No 16 ms edge trimming that drops trigger frames.
        self.assertNotIn("+ 16000", tmpl)
        self.assertNotIn("- 16000", tmpl)
        # Uses pure windowing and settle tracker helpers.
        self.assertIn("selectWindowSamples(", tmpl)
        self.assertIn("countWindowSamples(", tmpl)
        self.assertIn("MotionSettleTracker(", tmpl)
        # Captures waitOpen/waitClosed timestamps instead of discarding them for nowUs().
        self.assertIn("final openTapEnd = await waitOpen();", tmpl)
        self.assertIn("final closeDragEnd = await waitClosed();", tmpl)
        self.assertIn("final openDragEnd = await waitOpen();", tmpl)
        self.assertIn("final closeTapEnd = await waitClosed();", tmpl)
        # End the motion window before the release dispatches the seek.
        start = tmpl.index("Future<(double, int)> scrub(")
        self.assertLess(tmpl.index("final endUs = nowUs();", start), tmpl.index("await gesture.up(", start))
        scrub_idx = tmpl.index("final (preview, endUs) = await scrub(")
        end_idx = tmpl.index("windows.add((startUs, endUs));", scrub_idx)
        confirm_idx = tmpl.index("timeline seek confirmation", scrub_idx)
        self.assertLess(end_idx, confirm_idx)
        # All 8 benchmark phases remain intact.
        for phase in ALL_PHASES:
            self.assertIn(f"'{phase}'", tmpl)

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
            with mock.patch.object(scroll, "APP", fake_app):
                staged = scroll.stage(stage_root, run=fake_run, offline=True)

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
