"""Offline deterministic tests for the L0/L9 benchmark comparison tool."""

from __future__ import annotations

import contextlib
import csv
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import compare
import scroll
import scroll_bench_test


def make_report(
    *, commit="1" * 40, dirty=False, diff_sha256="0" * 64, model="25113PN0EG",
    manufacturer="Xiaomi", abi="arm64-v8a", sdk_int=37, emulator=False,
    serial="SECRET-SERIAL-9999", hz=120.0, phase_hz=None, track_id="vehicoule-sillage",
    recorded_at="2026-12-20T10:00:00Z", ui_us=800, raster_us=2500, phase_overrides=None,
    idle_frames=0, cpu_step_us=50000, idle_paused_cpu_step_us=1000,
    idle_playing_cpu_step_us=40000, cpu_gap_phase=None,
):
    report = scroll_bench_test.live_report()
    report["refresh_rate_hz"] = hz
    report["budget_us"] = 1_000_000.0 / hz
    report["track"] = {"id": track_id, "title": "Fixture Track"}
    overrides = phase_overrides or {}
    for name, phase in report["phases"].items():
        phase["track"] = report["track"]
        u = overrides.get(name, {}).get("ui_us", ui_us)
        r = overrides.get(name, {}).get("raster_us", raster_us)
        span = max(u, r) + 500
        if name in compare.IDLE_FRAME_PHASES:
            phase["frames"] = [[100000 + (i + 1) * 8333, u, r, span] for i in range(idle_frames)]
        else:
            phase["frames"] = [[frame[0], u, r, span] for frame in phase["frames"]]
    for name, row in report["process_cpu"]["phases"].items():
        row["track_id"] = track_id
        row["refresh_hz"] = list(phase_hz.get(name, (hz, hz))) if phase_hz else [hz, hz]
        step = (idle_paused_cpu_step_us if name == "idle_paused"
                else idle_playing_cpu_step_us if name == "idle_playing" else cpu_step_us)
        samples = [[i * 100000, 1_000_000 + i * step] for i in range(31)] + [
            [3_050_000, 1_000_000 + 30 * step + step // 2]
        ]
        if cpu_gap_phase == name:
            for idx in range(5, len(samples)):
                samples[idx][0] += 150000
        row["samples"] = samples
    enriched = scroll.enrich_report(
        report,
        device={"id": serial, "emulator": emulator, "manufacturer": manufacturer,
                "model": model, "android_release": "17", "sdk_int": sdk_int, "abi": abi},
        git_info={"sha": commit, "dirty": dirty, "diff_sha256": diff_sha256},
        recorded_at=recorded_at,
    )
    enriched["apk"] = {"variant": "benchmark-profile", "fixture_count": 20}
    return enriched


def write_run_dir(root, name, report, *, attempt_status="complete"):
    run_dir = root / name
    run_dir.mkdir(parents=True, exist_ok=True)
    if attempt_status is not None:
        (run_dir / "attempt.json").write_text(
            json.dumps({"status": attempt_status, "requested_mode": scroll.DEFAULT_MODE}), encoding="utf-8"
        )
    if report is not None:
        (run_dir / "scroll_frames.json").write_text(json.dumps(report), encoding="utf-8")
    return run_dir


def write_measurements_csv(path, reports):
    with path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(compare.CSV_REQUIRED_COLUMNS)
        with tempfile.TemporaryDirectory() as tmp:
            for idx, (attempt, report) in enumerate(reports, start=1):
                parsed = compare.load_json_report(write_run_dir(Path(tmp), attempt, report))
                for phase_name in compare.COMPARISON_PHASES:
                    m = parsed["phases"][phase_name]
                    writer.writerow([
                        idx, attempt, parsed["commit"], parsed["model"], parsed["refresh_rate_hz"], phase_name,
                        *("" if m[k] is None else m[k] for k in compare.METRIC_NAMES),
                        ",".join(m["failures"]),
                    ])


def run_cli(argv):
    stdout, stderr = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        code = compare.main(argv)
    return code, stdout.getvalue(), stderr.getvalue()


class CompareTests(unittest.TestCase):
    def _three_dirs(self, root, prefix, **kwargs):
        return [
            write_run_dir(root, f"{prefix}-{i}", make_report(recorded_at=f"2026-12-20T13:0{i}:00Z", **kwargs))
            for i in (1, 2, 3)
        ]

    def test_csv_baseline_vs_json_candidate_medians_deltas_cpu_idle_and_gates(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            csv_path = root / "measurements.csv"
            write_measurements_csv(csv_path, [
                (f"base-{i}", make_report(
                    commit="a" * 40, recorded_at=f"2026-12-19T20:0{i}:00Z",
                    ui_us=1200 + i * 100, raster_us=3000 + i * 200,
                    phase_overrides={"fling": {"ui_us": 1500, "raster_us": 9000 if i > 1 else 4000}},
                    idle_frames=0, cpu_step_us=50000 + i * 2000,
                    idle_paused_cpu_step_us=1000, idle_playing_cpu_step_us=40000 + i * 1000,
                ))
                for i in (1, 2, 3)
            ])
            cand_dirs = [
                write_run_dir(root, f"cand-{i}", make_report(
                    commit="b" * 40, recorded_at=f"2026-12-20T10:0{i}:00Z",
                    ui_us=800 + i * 50, raster_us=3500 + i * 200,
                    phase_overrides={
                        "fling": {"ui_us": 900, "raster_us": 9200},
                        "explore_scroll": {"ui_us": 900, "raster_us": 9500},
                    },
                    idle_frames=i + 1, cpu_step_us=55000 + i * 2000,
                    idle_paused_cpu_step_us=2000, idle_playing_cpu_step_us=45000 + i * 1000,
                    cpu_gap_phase="timeline" if i == 2 else None,
                ))
                for i in (1, 2, 3)
            ]

            args = ["--baseline", str(csv_path), "--candidate", *(str(d) for d in cand_dirs), "--expected-refresh-hz", "120"]
            code, out, err = run_cli([*args, "--json"])
            self.assertEqual(code, 0, err)
            payload = json.loads(out)
            self.assertEqual(len(payload["phases"]), 14)
            self.assertTrue(payload["comparable"])
            self.assertFalse(payload["same_commit"])
            self.assertNotIn("SECRET-SERIAL-9999", out)

            first = payload["phases"]["first"]
            self.assertAlmostEqual(first["metrics"]["ui_p95"]["delta"], -0.5)
            self.assertAlmostEqual(first["metrics"]["raster_p95"]["delta"], 0.5)
            self.assertAlmostEqual(first["metrics"]["cpu_mean"]["delta"], 5.0)
            self.assertEqual(first["gates"]["resolved_failures"], ["ui_mean_ms", "ui_p95_ms"])

            fling = payload["phases"]["fling"]
            self.assertEqual(fling["gates"]["baseline_failures"]["raster_p95_ms"], 2)
            self.assertEqual(fling["gates"]["candidate_failures"]["raster_p95_ms"], 3)
            self.assertIn("changed: frame_misses>0 2/3->3/3, raster_mean_ms 2/3->3/3, raster_p95_ms 2/3->3/3", fling["gates"]["status"])

            explore = payload["phases"]["explore_scroll"]
            self.assertIn("raster_p95_ms", explore["gates"]["new_failures"])
            self.assertEqual(explore["metrics"]["raster_misses"]["delta"], 4)

            idle_paused = payload["phases"]["idle_paused"]
            self.assertEqual(idle_paused["metrics"]["frames"]["delta"], 3)
            self.assertAlmostEqual(idle_paused["metrics"]["cpu_mean"]["delta"], 1.0)
            self.assertEqual(idle_paused["gates"]["new_failures"], ["idle_frames>2"])
            self.assertEqual(idle_paused["gates"]["candidate_failed_runs"], 2)

            self.assertIsNone(payload["phases"]["idle_playing"]["gates"])
            self.assertAlmostEqual(payload["phases"]["idle_playing"]["metrics"]["cpu_mean"]["delta"], 5.0)
            self.assertIsNone(payload["phases"]["timeline"]["metrics"]["cpu_p95"]["candidate"])
            self.assertIsNone(payload["phases"]["timeline"]["metrics"]["cpu_p95"]["delta"])

            code_txt, out_txt, err_txt = run_cli(args)
            self.assertEqual(code_txt, 0, err_txt)
            self.assertNotIn("SECRET-SERIAL-9999", out_txt)
            self.assertIn("[runs [0, 0, 0] -> [2, 3, 4]]", out_txt)
            self.assertIn("idle_frames>2", out_txt)

    def test_self_comparison_all_14_phases_zero_deltas_prior_failures_and_fail_on_gate(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            reports = [
                (f"l0-{i}", make_report(
                    recorded_at=f"2026-12-19T20:0{i}:00Z", ui_us=1800, raster_us=3500, idle_frames=0,
                    phase_overrides={
                        "fling": {"ui_us": 2000, "raster_us": 9000 if i > 1 else 4000},
                        "explore_scroll": {"ui_us": 2500, "raster_us": 10000},
                    },
                ))
                for i in (1, 2, 3)
            ]
            csv_path = root / "measurements.csv"
            write_measurements_csv(csv_path, reports)
            run_dirs = [write_run_dir(root, name, rep) for name, rep in reports]

            code, out, err = run_cli([
                "--baseline", str(csv_path), "--candidate", *(str(d) for d in run_dirs),
                "--expected-refresh-hz", "120", "--json", "--fail-on-gate",
            ])
            self.assertEqual(code, 1, err)
            payload = json.loads(out)
            self.assertTrue(payload["same_commit"])
            self.assertEqual(set(payload["phases"]), set(compare.COMPARISON_PHASES))
            self.assertEqual(len(payload["phases"]), 14)
            self.assertEqual(payload["gate_summary"]["new_failures"], [])
            self.assertEqual(payload["gate_summary"]["resolved_failures"], [])
            self.assertEqual(len(payload["gate_summary"]["phases_with_baseline_failures"]), 12)
            self.assertEqual(len(payload["gate_summary"]["phases_with_candidate_failures"]), 12)
            self.assertEqual(payload["phases"]["idle_paused"]["gates"]["status"], "pass")
            self.assertEqual(payload["phases"]["fling"]["gates"]["baseline_failures"]["raster_p95_ms"], 2)
            self.assertEqual(payload["phases"]["explore_scroll"]["gates"]["baseline_failures"]["raster_p95_ms"], 3)
            for phase in compare.COMPARISON_PHASES:
                for metric in compare.METRIC_NAMES:
                    delta = payload["phases"][phase]["metrics"][metric]["delta"]
                    if delta is not None:
                        self.assertEqual(delta, 0)

            passing = self._three_dirs(root, "pass", ui_us=700, raster_us=2000, idle_frames=0)
            code_ok, out_ok, err_ok = run_cli([
                "--baseline", *(str(d / "scroll_frames.json") for d in passing),
                "--candidate", *(str(d) for d in passing), "--json", "--fail-on-gate",
            ])
            self.assertEqual(code_ok, 0, err_ok)
            self.assertTrue(json.loads(out_ok)["gate_summary"]["candidate_all_pass"])

    def test_delegates_to_scroll_validate_run_with_expected_refresh_hz_and_recomputes_summaries(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tampered = make_report(ui_us=1800, raster_us=2500, cpu_step_us=50000)
            tampered["gate_summary"] = {"pass": True, "phases": {"first": {"failures": []}}}
            tampered["process_cpu_summary"] = {"first": {"mean_pct": 0.0, "p95_pct": 0.0}}
            run_dir = write_run_dir(root, "tampered", tampered)

            with mock.patch.object(scroll, "validate_run", wraps=scroll.validate_run) as spy:
                parsed = compare.load_json_report(run_dir, expected_refresh_hz=120.0)
            spy.assert_called_once()
            self.assertEqual(spy.call_args.kwargs["expected_refresh_hz"], 120.0)
            self.assertEqual(parsed["phases"]["first"]["failures"], ("ui_mean_ms", "ui_p95_ms"))
            self.assertAlmostEqual(parsed["phases"]["first"]["cpu_mean"], 50.0)

            bad_ts = make_report()
            bad_ts["phases"]["first"]["frames"][1][0] = bad_ts["phases"]["first"]["frames"][0][0]
            with self.assertRaisesRegex(ValueError, "non-monotonic"):
                compare.load_json_report(write_run_dir(root, "bad-ts", bad_ts))

            short_idle = make_report()
            short_idle["process_cpu"]["phases"]["idle_paused"]["samples"] = [[0, 1000], [100000, 1100], [200000, 1200]]
            with self.assertRaisesRegex(ValueError, "truncated idle phase"):
                compare.load_json_report(write_run_dir(root, "short-idle", short_idle))

            drift = make_report(hz=119.7, phase_hz={"fling": (119.7, 119.3)})
            with self.assertRaisesRegex(ValueError, "fling: refresh rate mismatch"):
                compare.load_json_report(write_run_dir(root, "drift", drift), expected_refresh_hz=120.0)

    def test_side_count_completeness_and_csv_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dirs = self._three_dirs(root, "run")
            for bad in (dirs[:2], dirs + [write_run_dir(root, "run-4", make_report(recorded_at="2026-12-20T13:04:00Z"))]):
                with self.assertRaisesRegex(ValueError, "expected either 1 measurements.csv file or 3"):
                    compare.load_side(bad, side_name="candidate")

            with self.assertRaisesRegex(ValueError, "duplicate report paths"):
                compare.validate_side("candidate", compare.load_side([dirs[0], dirs[0], dirs[1]], side_name="candidate"))

            copied = write_run_dir(root, "run-copy", make_report(recorded_at="2026-12-20T13:01:00Z"))
            with self.assertRaisesRegex(ValueError, "duplicate recorded_at"):
                compare.validate_side("candidate", compare.load_side([dirs[0], dirs[1], copied], side_name="candidate"))

            failed = write_run_dir(root, "run-failed", make_report(recorded_at="2026-12-20T13:05:00Z"), attempt_status="failed")
            with self.assertRaisesRegex(ValueError, "not complete"):
                compare.load_json_report(failed)

            raw = make_report()
            raw.pop("device")
            raw.pop("git")
            raw_path = root / "scroll_raw.json"
            raw_path.write_text(json.dumps(raw), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "missing device metadata"):
                compare.load_json_report(raw_path)

            medians = root / "medians.csv"
            medians.write_text("phase,frames,ui_p95\nfirst,159,2.0\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "missing required measurements.csv columns"):
                compare.load_csv_series(medians)
            with self.assertRaisesRegex(ValueError, "cannot mix .csv"):
                compare.load_side([medians, dirs[0], dirs[1]], side_name="candidate")

            two_csv = root / "two.csv"
            write_measurements_csv(two_csv, [(f"r{i}", make_report(recorded_at=f"2026-12-20T14:0{i}:00Z")) for i in (1, 2)])
            with self.assertRaisesRegex(ValueError, "expected exactly 3 runs, found 2"):
                compare.load_csv_series(two_csv)

            missing_csv = root / "missing_phase.csv"
            write_measurements_csv(missing_csv, [(f"r{i}", make_report(recorded_at=f"2026-12-20T14:1{i}:00Z")) for i in (1, 2, 3)])
            lines = missing_csv.read_text(encoding="utf-8").splitlines()
            missing_csv.write_text("\n".join(l for l in lines if ",idle_playing," not in l) + "\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "missing phases: idle_playing"):
                compare.load_csv_series(missing_csv)

    def test_comparability_guards_and_cli_error_exit(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            base = compare.load_side(self._three_dirs(root, "b", commit="1" * 40), side_name="baseline")

            for pattern, kwargs in (
                ("Device model mismatch", dict(model="23127PN0CG")),
                ("Refresh rate mismatch across sides", dict(hz=90.0)),
                ("Incomparable fixture track", dict(track_id="vehicoule-outside")),
            ):
                cand = compare.load_side(self._three_dirs(root, f"c-{len(pattern)}", commit="2" * 40, **kwargs), side_name="candidate")
                with self.assertRaisesRegex(ValueError, pattern):
                    compare.validate_comparable(base, cand)

            drift = compare.load_side(
                self._three_dirs(root, "drift", commit="2" * 40, hz=119.7, phase_hz={"fling": (119.7, 119.3)}),
                side_name="candidate",
            )
            with self.assertRaisesRegex(ValueError, "phase fling refresh_hz=119.30 Hz"):
                compare.validate_comparable(base, drift, expected_refresh_hz=120.0)

            mixed = compare.load_side([
                write_run_dir(root, f"mc-{i}", make_report(commit=("3" if i == 3 else "2") * 40, recorded_at=f"2026-12-20T16:0{i}:00Z"))
                for i in (1, 2, 3)
            ], side_name="candidate")
            with self.assertRaisesRegex(ValueError, "do not match on commit"):
                compare.validate_side("candidate", mixed)

            dirty_1 = write_run_dir(root, "dirty-1", make_report(dirty=True, diff_sha256="d" * 64, recorded_at="2026-12-20T17:01:00Z"))
            with self.assertRaisesRegex(ValueError, "dirty git working tree rejected"):
                compare.load_json_report(dirty_1)
            dirty_runs = compare.load_side([
                dirty_1,
                write_run_dir(root, "dirty-2", make_report(dirty=True, diff_sha256="d" * 64, recorded_at="2026-12-20T17:02:00Z")),
                write_run_dir(root, "dirty-3", make_report(dirty=True, diff_sha256="e" * 64, recorded_at="2026-12-20T17:03:00Z")),
            ], side_name="candidate", allow_dirty=True)
            with self.assertRaisesRegex(ValueError, "do not match on working-tree diff"):
                compare.validate_side("candidate", dirty_runs)

            emu_dirs = self._three_dirs(root, "emu", commit="2" * 40, emulator=True)
            with self.assertRaisesRegex(ValueError, "emulator report rejected"):
                compare.load_side(emu_dirs, side_name="candidate")
            with self.assertRaisesRegex(ValueError, "Incomparable emulator status"):
                compare.validate_comparable(base, compare.load_side(emu_dirs, side_name="candidate", allow_emulator=True))

            code, out, err = run_cli(["--baseline", str(root / "missing.csv"), "--candidate", str(root / "missing.csv")])
            self.assertEqual(code, 2)
            self.assertEqual(out, "")
            self.assertIn("Error:", err)


if __name__ == "__main__":
    unittest.main()
