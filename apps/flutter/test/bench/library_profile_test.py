"""Offline deterministic unit tests for the isolated Library profile runner."""

import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import library_profile
import scroll


def make_library_report(*, hz=120.0):
    budget = 1_000_000 / hz
    scenarios = {}
    for idx, name in enumerate(library_profile.SCENARIOS):
        base = 100_000 + idx * 50_000
        legs = {"large_scroll": 3, "density_change": 4}.get(name, 1)
        row = {
            "legs": legs,
            "windows_us": [[base + i * 40_000 // legs, base + (i + 1) * 40_000 // legs]
                           for i in range(legs)],
            "frames": [[base + 8_333 * i, 900, 2_100, 3_400] for i in range(1, 5)],
            "sample_count": 4,
            "refresh_hz": [hz, hz - 0.1],
            "process_rss_bytes": {"before": 64 * 1024 * 1024, "after": 66 * 1024 * 1024},
        }
        if name in library_profile.FIRST_CONTENT_SCENARIOS:
            row["first_content_us"] = 12_500 + idx * 1_000
        if name == "sparse_collection":
            row["directory_first_content_us"] = 8_200
        if name == "density_change":
            row["columns_visited"] = [2, 3, 2, 3, 2]
        if name == "refresh_during_scroll":
            row["revision_before"] = 1
            row["revision_after"] = 2
        scenarios[name] = row
    return {
        "schema": 1,
        "workload": "library_profile",
        "mode": "profile",
        "recorded_at": "2026-12-20T00:00:00Z",
        "refresh_rate_hz": hz,
        "budget_us": budget,
        "columns": ["vsync_start_us", "build_us", "raster_us", "total_span_us"],
        "rss_note": "OS process RSS (ProcessInfo.currentRss), not Dart retained heap.",
        "scenarios": scenarios,
    }


class LibraryProfileTests(unittest.TestCase):
    def test_validate_and_summarize_valid_report_and_rss_caveat(self):
        report = make_library_report()
        library_profile.validate_run(report, expected_refresh_hz=120.0)
        summary = library_profile.format_summary(report)
        for name in library_profile.SCENARIOS:
            self.assertIn(name, summary)
        self.assertIn("not Dart retained heap", summary)
        self.assertIn("64.0->66.0", summary)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "library_profile.json"
            path.write_text(json.dumps(report))
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                code = library_profile.main(["--summarize", str(path), "--json"])
            self.assertEqual(code, 0)
            parsed = json.loads(buf.getvalue())
            self.assertEqual(parsed["workload"], "library_profile")
            self.assertEqual(parsed["scenarios"]["empty_hub"]["sample_count"], 4)
            self.assertAlmostEqual(parsed["scenarios"]["empty_hub"]["first_content_ms"], 12.5)

    def test_validate_allows_unavailable_rss_and_rejects_bad_reports(self):
        report = make_library_report()
        report["scenarios"]["empty_hub"]["process_rss_bytes"] = {"before": None, "after": None}
        library_profile.validate_run(report)
        self.assertIn("n/a->n/a", library_profile.format_summary(report))

        with self.assertRaisesRegex(ValueError, "refresh rate"):
            library_profile.validate_run(make_library_report(hz=60.0), expected_refresh_hz=120.0)

        missing = make_library_report()
        del missing["scenarios"]["density_change"]
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            library_profile.validate_run(missing)

        nonmono = make_library_report()
        nonmono["scenarios"]["large_scroll"]["frames"][1][0] = (
            nonmono["scenarios"]["large_scroll"]["frames"][0][0]
        )
        with self.assertRaisesRegex(ValueError, "non-monotonic"):
            library_profile.validate_run(nonmono)

        incomplete = make_library_report()
        incomplete["scenarios"]["density_change"]["columns_visited"][-1] = 3
        with self.assertRaisesRegex(ValueError, "round trips"):
            library_profile.validate_run(incomplete)

        truncated = make_library_report()
        truncated["scenarios"]["large_scroll"]["legs"] = 4
        truncated["scenarios"]["large_scroll"]["windows_us"].append([900_000, 950_000])
        with self.assertRaisesRegex(ValueError, "truncated leg"):
            library_profile.validate_run(truncated)

    def test_stage_reuses_scroll_stage_and_isolates_runs_dir(self):
        self.assertNotEqual(library_profile.RUNS_DIR, scroll.APP / "build/bench/runs")
        with tempfile.TemporaryDirectory() as tmp:
            fake_app = Path(tmp) / "flutter"
            (fake_app / "integration_test").mkdir(parents=True)
            (fake_app / "test_driver").mkdir(parents=True)
            with mock.patch.object(scroll, "stage", return_value=(fake_app, {"abi": "arm64-v8a"})) as m:
                app, native = library_profile.stage(Path(tmp), source={"sha": "abc"}, offline=True)
            m.assert_called_once()
            self.assertEqual(app, fake_app)
            self.assertEqual(native["abi"], "arm64-v8a")
            self.assertTrue((fake_app / "integration_test/library_profile_test.dart").is_file())
            self.assertTrue((fake_app / "integration_test/library_profile_workload.dart").is_file())


if __name__ == "__main__":
    unittest.main()
