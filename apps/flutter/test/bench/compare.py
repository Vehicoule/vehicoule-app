"""Compare three-run L0/L9 Flutter benchmark series using scroll.py (stdlib only)."""

from __future__ import annotations

import argparse
import csv
import json
import math
import statistics
import sys
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import scroll

REQUIRED_RUNS = 3
REFRESH_TOLERANCE_HZ = scroll.REFRESH_TOLERANCE_HZ
INTERACTIVE_PHASES = scroll.INTERACTIVE_PHASES
IDLE_FRAME_PHASES = scroll.IDLE_FRAME_PHASES
CPU_ONLY_PHASES = ("idle_playing",)
RECORDED_FRAME_PHASES = INTERACTIVE_PHASES + IDLE_FRAME_PHASES
GATED_PHASES = RECORDED_FRAME_PHASES + ("warm",)
CPU_PHASES = RECORDED_FRAME_PHASES + CPU_ONLY_PHASES
COMPARISON_PHASES = GATED_PHASES + CPU_ONLY_PHASES
METRIC_NAMES = (
    "frames", "ui_p95", "ui_p99", "raster_p95", "raster_p99",
    "ui_misses", "raster_misses", "misses", "cpu_mean", "cpu_p95",
)
INT_METRICS = frozenset({"frames", "ui_misses", "raster_misses", "misses"})
FRAME_REQUIRED = ("ui_p95", "ui_p99", "raster_p95", "raster_p99", "ui_misses", "raster_misses", "misses")
CSV_REQUIRED_COLUMNS = ("run", "attempt", "commit", "model", "hz", "phase", *METRIC_NAMES, "failures")
CROSS_SIDE_FIELDS = (
    ("manufacturer", "device manufacturer"), ("abi", "device ABI"),
    ("sdk_int", "Android SDK level"), ("emulator", "emulator status"),
    ("mode", "build mode"), ("track_id", "fixture track"), ("fixture_count", "fixture count"),
)
SIDE_FIELDS = (
    ("commit", "commit"), ("model", "device model"),
    ("dirty", "dirty state"), ("diff_sha256", "working-tree diff"), *CROSS_SIDE_FIELDS,
)


def _is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def _opt_str(mapping, key):
    val = mapping.get(key) if isinstance(mapping, dict) else None
    return val.strip() if isinstance(val, str) and val.strip() else None


def _parse_opt_num(raw, field, ctx, *, is_int=False):
    text = (raw or "").strip()
    if not text:
        return None
    try:
        val = int(text) if is_int else float(text)
    except ValueError as exc:
        raise ValueError(f"{ctx}: invalid {'integer' if is_int else 'float'} for {field}: {raw!r}") from exc
    if not _is_number(val) or val < 0:
        raise ValueError(f"{ctx}: invalid {field}: {val!r}")
    return val


def _check_attempt_record(attempt_path):
    try:
        attempt = json.loads(attempt_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(f"Invalid attempt record {attempt_path}: {exc}") from exc
    if not isinstance(attempt, dict):
        raise ValueError(f"Invalid attempt record {attempt_path}: expected JSON object")
    if attempt.get("status") != "complete":
        raise ValueError(f"Attempt {attempt_path.parent.name} is not complete (status={attempt.get('status')!r})")
    mode = attempt.get("requested_mode")
    if mode is not None and mode != scroll.DEFAULT_MODE:
        raise ValueError(f"Attempt {attempt_path.parent.name} has unexpected mode {mode!r}")


def _resolve_json_target(path):
    path = Path(path)
    if not path.exists():
        raise ValueError(f"Report path not found: {path}")
    if path.is_dir():
        if (path / "attempt.json").is_file():
            _check_attempt_record(path / "attempt.json")
        json_path = path / "scroll_frames.json"
        if not json_path.is_file():
            raise ValueError(f"Run directory {path} does not contain scroll_frames.json")
        return json_path, path.name
    if path.suffix.lower() != ".json":
        raise ValueError(f"Expected a run directory or .json report, got: {path}")
    if (path.parent / "attempt.json").is_file():
        _check_attempt_record(path.parent / "attempt.json")
        return path, path.parent.name
    return path, (path.parent.name if path.name == "scroll_frames.json" else path.stem)


def load_json_report(path, *, allow_dirty=False, allow_emulator=False, expected_refresh_hz=None):
    json_path, attempt_name = _resolve_json_target(path)
    try:
        data = json.loads(json_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(f"Failed to parse JSON report {json_path}: {exc}") from exc
    if not isinstance(data, dict):
        raise ValueError(f"{json_path}: expected a JSON object")

    try:
        scroll.validate_run(data, expected_refresh_hz=expected_refresh_hz)
    except (ValueError, KeyError, TypeError, AttributeError, IndexError) as exc:
        raise ValueError(f"{json_path}: {exc}") from exc

    device, git = data.get("device"), data.get("git")
    model = _opt_str(device, "model")
    if not model:
        raise ValueError(f"{json_path}: missing device metadata (pass scroll_frames.json, not scroll_raw.json)")
    emulator = device.get("emulator", False)
    if not isinstance(emulator, bool):
        raise ValueError(f"{json_path}: invalid device emulator flag {emulator!r}")
    if emulator and not allow_emulator:
        raise ValueError(f"{json_path}: emulator report rejected (pass --allow-emulator to override)")
    abi = device.get("abi")
    if abi is not None and abi != scroll.evidence.ABI:
        raise ValueError(f"{json_path}: unexpected ABI {abi!r}")
    sdk_int = device.get("sdk_int")
    if sdk_int is not None and (isinstance(sdk_int, bool) or not isinstance(sdk_int, int)):
        raise ValueError(f"{json_path}: invalid device sdk_int {sdk_int!r}")

    commit = _opt_str(git, "sha")
    if not commit:
        raise ValueError(f"{json_path}: missing git commit metadata")
    dirty = git.get("dirty", False)
    if not isinstance(dirty, bool):
        raise ValueError(f"{json_path}: invalid git dirty flag {dirty!r}")
    if dirty and not allow_dirty:
        raise ValueError(f"{json_path}: dirty git working tree rejected (pass --allow-dirty to override)")

    budget_us = data["budget_us"]
    gate_phases, cpu_summary = data["gate_summary"]["phases"], data["process_cpu_summary"]
    frame_lists = {name: data["phases"][name]["frames"] for name in RECORDED_FRAME_PHASES}
    frame_lists["warm"] = frame_lists["warm1"] + frame_lists["warm2"]

    phases = {}
    for name in GATED_PHASES:
        m = scroll.phase_metrics(frame_lists[name], budget_us)
        cpu = cpu_summary.get(name)
        phases[name] = {
            "frames": m["frames"],
            "ui_p95": m["UI"]["p95"], "ui_p99": m["UI"]["p99"],
            "raster_p95": m["raster"]["p95"], "raster_p99": m["raster"]["p99"],
            "ui_misses": m["UI"]["misses"], "raster_misses": m["raster"]["misses"],
            "misses": m["frame"]["misses"],
            "cpu_mean": cpu["mean_pct"] if cpu else None,
            "cpu_p95": cpu["p95_pct"] if cpu else None,
            "failures": tuple(gate_phases[name]["failures"]),
            "has_gate": True,
        }
    for name in CPU_ONLY_PHASES:
        cpu = cpu_summary[name]
        phases[name] = {
            **dict.fromkeys(METRIC_NAMES),
            "cpu_mean": cpu["mean_pct"], "cpu_p95": cpu["p95_pct"],
            "failures": (), "has_gate": False,
        }

    apk = data.get("apk") if isinstance(data.get("apk"), dict) else {}
    fixture_count = apk.get("fixture_count")
    if isinstance(fixture_count, bool) or not isinstance(fixture_count, int):
        fixture_count = None
    return {
        "attempt": attempt_name, "source": str(json_path.resolve()), "source_kind": "json",
        "commit": commit, "dirty": dirty, "diff_sha256": _opt_str(git, "diff_sha256"),
        "model": model, "manufacturer": _opt_str(device, "manufacturer"),
        "abi": abi, "sdk_int": sdk_int, "emulator": emulator, "mode": scroll.DEFAULT_MODE,
        "track_id": _opt_str(data.get("track"), "id"), "fixture_count": fixture_count,
        "recorded_at": _opt_str(data, "recorded_at"),
        "refresh_rate_hz": float(data["refresh_rate_hz"]),
        "phase_refresh_hz": {
            name: (float(row["refresh_hz"][0]), float(row["refresh_hz"][1]))
            for name, row in data["process_cpu"]["phases"].items()
        },
        "phases": phases,
    }


def load_csv_series(path):
    path = Path(path)
    if not path.is_file():
        raise ValueError(f"CSV baseline not found: {path}")
    with path.open("r", newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        if not reader.fieldnames or not set(CSV_REQUIRED_COLUMNS).issubset(reader.fieldnames):
            missing = sorted(set(CSV_REQUIRED_COLUMNS) - set(reader.fieldnames or ()))
            raise ValueError(f"{path}: missing required measurements.csv columns: {', '.join(missing)}")
        grouped = {}
        for row_idx, row in enumerate(reader, start=2):
            if None in row or any(v is None for v in row.values()):
                raise ValueError(f"{path}:{row_idx}: malformed CSV row (column count mismatch)")
            run_id, attempt = row["run"].strip(), row["attempt"].strip()
            if not run_id or not attempt:
                raise ValueError(f"{path}:{row_idx}: missing run or attempt identifier")
            grouped.setdefault((run_id, attempt), []).append((row_idx, row))

    if len(grouped) != REQUIRED_RUNS:
        raise ValueError(f"{path}: expected exactly {REQUIRED_RUNS} runs, found {len(grouped)}")

    runs, seen_runs, seen_attempts = [], set(), set()
    for (run_id, attempt), entries in grouped.items():
        if run_id in seen_runs or attempt in seen_attempts:
            raise ValueError(f"{path}: duplicate run or attempt ({run_id!r}, {attempt!r})")
        seen_runs.add(run_id)
        seen_attempts.add(attempt)
        commits, models, rates, phases = set(), set(), set(), {}
        for row_idx, row in entries:
            ctx = f"{path}:{row_idx}"
            commit, model = row["commit"].strip(), row["model"].strip()
            hz = _parse_opt_num(row["hz"], "hz", ctx)
            if not commit or not model or hz is None or hz <= 1:
                raise ValueError(f"{ctx}: missing or invalid commit/model/hz")
            commits.add(commit)
            models.add(model)
            rates.add(hz)
            phase_name = row["phase"].strip()
            if phase_name not in COMPARISON_PHASES or phase_name in phases:
                raise ValueError(f"{ctx}: unexpected or duplicate phase {phase_name!r} in run {attempt}")

            parsed = {m: _parse_opt_num(row[m], m, ctx, is_int=m in INT_METRICS) for m in METRIC_NAMES}
            parsed["failures"] = tuple(t.strip() for t in row["failures"].split(",") if t.strip())
            parsed["has_gate"] = phase_name not in CPU_ONLY_PHASES

            if phase_name in INTERACTIVE_PHASES or phase_name == "warm":
                if parsed["frames"] is None or parsed["frames"] <= 0:
                    raise ValueError(f"{ctx}: phase {phase_name} requires positive frames")
                if any(parsed[k] is None for k in FRAME_REQUIRED):
                    raise ValueError(f"{ctx}: phase {phase_name} is missing required frame metrics")
                if phase_name in INTERACTIVE_PHASES and parsed["cpu_mean"] is None:
                    raise ValueError(f"{ctx}: phase {phase_name} is missing cpu_mean")
            elif phase_name in IDLE_FRAME_PHASES:
                if any(parsed[k] is None for k in ("frames", "ui_misses", "raster_misses", "misses", "cpu_mean")):
                    raise ValueError(f"{ctx}: {phase_name} is missing required idle/CPU metrics")
            elif parsed["cpu_mean"] is None:
                raise ValueError(f"{ctx}: {phase_name} is missing cpu_mean")
            phases[phase_name] = parsed

        if len(commits) != 1 or len(models) != 1 or len(rates) != 1:
            raise ValueError(f"{path}: inconsistent commit/model/hz within run {attempt}")
        missing = sorted(set(COMPARISON_PHASES) - set(phases))
        if missing:
            raise ValueError(f"{path}: run {attempt} is missing phases: {', '.join(missing)}")
        if phases["warm"]["frames"] != phases["warm1"]["frames"] + phases["warm2"]["frames"]:
            raise ValueError(f"{path}: run {attempt} warm frame count disagrees with warm1 + warm2")

        runs.append({
            "attempt": attempt, "source": f"{path.resolve()}#run={run_id}", "source_kind": "csv",
            "commit": next(iter(commits)), "model": next(iter(models)),
            "refresh_rate_hz": next(iter(rates)), "phase_refresh_hz": None, "recorded_at": None,
            **dict.fromkeys(("dirty", "diff_sha256", *(f for f, _ in CROSS_SIDE_FIELDS))),
            "phases": phases,
        })
    return runs


def _check_expected_hz(side_name, runs, expected_hz):
    if not _is_number(expected_hz) or expected_hz <= 0:
        raise ValueError("expected_refresh_hz must be a positive finite number")
    for run in runs:
        if abs(run["refresh_rate_hz"] - expected_hz) > REFRESH_TOLERANCE_HZ:
            raise ValueError(
                f"{side_name}: run {run['attempt']} refresh_rate_hz={run['refresh_rate_hz']:.2f} Hz "
                f"does not match expected {expected_hz:.2f} Hz (+/-{REFRESH_TOLERANCE_HZ} Hz)"
            )
        for phase_name, rates in (run["phase_refresh_hz"] or {}).items():
            for rate in rates:
                if abs(rate - expected_hz) > REFRESH_TOLERANCE_HZ:
                    raise ValueError(
                        f"{side_name}: run {run['attempt']} phase {phase_name} refresh_hz={rate:.2f} Hz "
                        f"does not match expected {expected_hz:.2f} Hz (+/-{REFRESH_TOLERANCE_HZ} Hz)"
                    )


def load_side(paths, *, side_name, allow_dirty=False, allow_emulator=False, expected_refresh_hz=None):
    resolved = [Path(p) for p in paths]
    if len(resolved) == 1 and resolved[0].suffix.lower() == ".csv":
        runs = load_csv_series(resolved[0])
        if expected_refresh_hz is not None:
            _check_expected_hz(side_name, runs, expected_refresh_hz)
        return runs
    if len(resolved) != REQUIRED_RUNS:
        raise ValueError(
            f"{side_name}: expected either 1 measurements.csv file or "
            f"{REQUIRED_RUNS} run directories/scroll_frames.json files, got {len(resolved)}"
        )
    if any(p.suffix.lower() == ".csv" for p in resolved):
        raise ValueError(f"{side_name}: cannot mix .csv and JSON/run directory inputs")
    return [
        load_json_report(
            p, allow_dirty=allow_dirty, allow_emulator=allow_emulator, expected_refresh_hz=expected_refresh_hz,
        )
        for p in resolved
    ]


def validate_side(side_name, runs, *, expected_refresh_hz=None):
    if len(runs) != REQUIRED_RUNS:
        raise ValueError(f"{side_name}: expected exactly {REQUIRED_RUNS} reports, got {len(runs)}")
    if len({r["source"] for r in runs}) != REQUIRED_RUNS:
        raise ValueError(f"{side_name}: duplicate report paths are not allowed")
    if len({r["attempt"] for r in runs}) != REQUIRED_RUNS:
        raise ValueError(f"{side_name}: duplicate attempt identifiers within side")
    recorded = [r["recorded_at"] for r in runs if r["recorded_at"] is not None]
    if len(set(recorded)) != len(recorded):
        raise ValueError(f"{side_name}: duplicate recorded_at timestamps (same run copied multiple times)")
    for field, label in SIDE_FIELDS:
        values = {r[field] for r in runs}
        if len(values) != 1:
            raise ValueError(f"{side_name}: runs do not match on {label}: {sorted(repr(v) for v in values)}")
    for run in runs:
        if set(run["phases"]) != set(COMPARISON_PHASES):
            raise ValueError(f"{side_name}: run {run['attempt']} has mismatched phase set")
    rates = [r["refresh_rate_hz"] for r in runs]
    if max(rates) - min(rates) > REFRESH_TOLERANCE_HZ:
        raise ValueError(f"{side_name}: refresh rates differ by more than {REFRESH_TOLERANCE_HZ} Hz")
    if expected_refresh_hz is not None:
        _check_expected_hz(side_name, runs, expected_refresh_hz)


def validate_comparable(baseline_runs, candidate_runs, *, expected_refresh_hz=None):
    validate_side("baseline", baseline_runs, expected_refresh_hz=expected_refresh_hz)
    validate_side("candidate", candidate_runs, expected_refresh_hz=expected_refresh_hz)
    base, cand = baseline_runs[0], candidate_runs[0]
    if base["model"] != cand["model"]:
        raise ValueError(f"Device model mismatch: baseline={base['model']!r} vs candidate={cand['model']!r}")
    for field, label in CROSS_SIDE_FIELDS:
        if base[field] is not None and cand[field] is not None and base[field] != cand[field]:
            raise ValueError(f"Incomparable {label}: baseline={base[field]!r} vs candidate={cand[field]!r}")
    all_rates = [r["refresh_rate_hz"] for r in baseline_runs + candidate_runs]
    if max(all_rates) - min(all_rates) > REFRESH_TOLERANCE_HZ:
        raise ValueError(
            f"Refresh rate mismatch across sides: "
            f"baseline={statistics.median(r['refresh_rate_hz'] for r in baseline_runs):.2f} Hz vs "
            f"candidate={statistics.median(r['refresh_rate_hz'] for r in candidate_runs):.2f} Hz "
            f"(tolerance +/-{REFRESH_TOLERANCE_HZ} Hz)"
        )


def _median_or_none(values, *, as_int=False):
    if any(v is None for v in values):
        return None
    med = statistics.median(values)
    return int(med) if as_int else float(med)


def _side_metadata(runs):
    first, rates = runs[0], [r["refresh_rate_hz"] for r in runs]
    return {
        "source_kind": first["source_kind"], "commit": first["commit"],
        "short_commit": first["commit"][:8], "dirty": first["dirty"],
        "model": first["model"], "emulator": first["emulator"], "track_id": first["track_id"],
        "refresh_rate_hz_median": float(statistics.median(rates)),
        "refresh_rate_hz_min": float(min(rates)), "refresh_rate_hz_max": float(max(rates)),
        "runs": [
            {
                "run": idx, "attempt": r["attempt"], "short_commit": r["commit"][:8],
                "refresh_rate_hz": r["refresh_rate_hz"],
                "idle_paused_frames": r["phases"]["idle_paused"]["frames"],
                "failed_phases": sum(1 for p in GATED_PHASES if r["phases"][p]["failures"]),
                "total_gated_phases": len(GATED_PHASES),
            }
            for idx, r in enumerate(runs, start=1)
        ],
    }


def _gate_status(base_counts, cand_counts, new_failures, resolved_failures):
    if not base_counts and not cand_counts:
        return "pass"
    if base_counts == cand_counts:
        return "unchanged"
    parts = []
    if new_failures:
        parts.append("new: " + ", ".join(new_failures))
    if resolved_failures:
        parts.append("resolved: " + ", ".join(resolved_failures))
    changed = [
        f"{tag} {base_counts[tag]}/{REQUIRED_RUNS}->{cand_counts[tag]}/{REQUIRED_RUNS}"
        for tag in sorted(set(base_counts) & set(cand_counts))
        if base_counts[tag] != cand_counts[tag]
    ]
    if changed:
        parts.append("changed: " + ", ".join(changed))
    return "; ".join(parts)


def compare_sides(baseline_runs, candidate_runs, *, expected_refresh_hz=None):
    validate_comparable(baseline_runs, candidate_runs, expected_refresh_hz=expected_refresh_hz)
    phases_out, base_fail, cand_fail, new_fail, resolved_fail = {}, [], [], [], []
    for phase in COMPARISON_PHASES:
        metrics = {}
        for name in METRIC_NAMES:
            b_vals = [r["phases"][phase][name] for r in baseline_runs]
            c_vals = [r["phases"][phase][name] for r in candidate_runs]
            b_med = _median_or_none(b_vals, as_int=name in INT_METRICS)
            c_med = _median_or_none(c_vals, as_int=name in INT_METRICS)
            metrics[name] = {
                "baseline": b_med, "candidate": c_med,
                "delta": None if b_med is None or c_med is None else (c_med - b_med),
                "baseline_runs": b_vals, "candidate_runs": c_vals,
            }
        gate = None
        if baseline_runs[0]["phases"][phase]["has_gate"]:
            b_counts = dict(sorted(Counter(t for r in baseline_runs for t in set(r["phases"][phase]["failures"])).items()))
            c_counts = dict(sorted(Counter(t for r in candidate_runs for t in set(r["phases"][phase]["failures"])).items()))
            b_n = sum(bool(r["phases"][phase]["failures"]) for r in baseline_runs)
            c_n = sum(bool(r["phases"][phase]["failures"]) for r in candidate_runs)
            new_f = sorted(set(c_counts) - set(b_counts))
            res_f = sorted(set(b_counts) - set(c_counts))
            gate = {
                "baseline_failed_runs": b_n, "candidate_failed_runs": c_n,
                "baseline_failures": b_counts, "candidate_failures": c_counts,
                "new_failures": new_f, "resolved_failures": res_f,
                "status": _gate_status(b_counts, c_counts, new_f, res_f),
            }
            if b_n:
                base_fail.append(phase)
            if c_n:
                cand_fail.append(phase)
            if new_f:
                new_fail.append({"phase": phase, "failures": new_f})
            if res_f:
                resolved_fail.append({"phase": phase, "failures": res_f})
        phases_out[phase] = {"metrics": metrics, "gates": gate}

    return {
        "schema": 1, "expected_refresh_hz": expected_refresh_hz, "comparable": True,
        "same_commit": baseline_runs[0]["commit"] == candidate_runs[0]["commit"],
        "baseline": _side_metadata(baseline_runs), "candidate": _side_metadata(candidate_runs),
        "phases": phases_out,
        "gate_summary": {
            "baseline_all_pass": not base_fail, "candidate_all_pass": not cand_fail,
            "phases_with_baseline_failures": base_fail, "phases_with_candidate_failures": cand_fail,
            "new_failures": new_fail, "resolved_failures": resolved_fail,
        },
    }


def _fmt_pair(entry, *, is_int=False):
    b, c, d = entry["baseline"], entry["candidate"], entry["delta"]
    if b is None and c is None:
        return "-"
    fv = (lambda v: str(v)) if is_int else (lambda v: f"{v:.2f}")
    fd = (lambda v: f"{v:+d}") if is_int else (lambda v: f"{(0.0 if abs(v) < 1e-12 else v):+.2f}")
    return f"{'n/a' if b is None else fv(b)} -> {'n/a' if c is None else fv(c)} ({'n/a' if d is None else fd(d)})"


def _fmt_misses(metrics):
    items = (metrics["ui_misses"], metrics["raster_misses"], metrics["misses"])
    if all(m["baseline"] is None and m["candidate"] is None for m in items):
        return "-"
    join = lambda k, s=False: "/".join("n/a" if m[k] is None else (f"{m[k]:+d}" if s else str(m[k])) for m in items)
    return f"{join('baseline')} -> {join('candidate')} ({join('delta', True)})"


def _render_table(headers, rows):
    widths = [max(len(h), *(len(row[i]) for row in rows)) if rows else len(h) for i, h in enumerate(headers)]
    return ["  ".join(cell.ljust(widths[i]) for i, cell in enumerate(row)).rstrip() for row in [headers, *rows]]


def format_comparison(result):
    base, cand, gs = result["baseline"], result["candidate"], result["gate_summary"]
    same = "  (same commit)" if result["same_commit"] else ""
    exp = f", expected {result['expected_refresh_hz']:.1f} Hz" if result["expected_refresh_hz"] is not None else ""
    fmt_f = lambda counts: ", ".join(f"{t}({n}/{REQUIRED_RUNS})" for t, n in counts.items()) or "none"
    lines = [
        "L0/L9 Benchmark Comparison (3 runs per side; medians and candidate - baseline deltas)",
        f"Device: model={base['model']}  Refresh: baseline {base['refresh_rate_hz_median']:.2f} Hz vs "
        f"candidate {cand['refresh_rate_hz_median']:.2f} Hz (tol +/-{REFRESH_TOLERANCE_HZ:.1f} Hz{exp})",
        f"Baseline:  commit={base['short_commit']}  source={base['source_kind']}  runs={', '.join(r['attempt'] for r in base['runs'])}",
        f"Candidate: commit={cand['short_commit']}  source={cand['source_kind']}  runs={', '.join(r['attempt'] for r in cand['runs'])}{same}",
        "", "Per-run overview:",
        *_render_table(
            ["side", "run", "attempt", "commit", "hz", "idle_frames", "gate_failed_phases"],
            [[s, str(r["run"]), r["attempt"], r["short_commit"], f"{r['refresh_rate_hz']:.2f}",
              str(r["idle_paused_frames"]), f"{r['failed_phases']}/{r['total_gated_phases']}"]
             for s, m in (("baseline", base), ("candidate", cand)) for r in m["runs"]],
        ),
        "", "Frame timings and stage misses (medians: base -> cand (delta)):",
        *_render_table(
            ["phase", "frames", "ui_p95 ms", "ui_p99 ms", "raster_p95 ms", "raster_p99 ms", "misses (ui/rast/any)"],
            [[p, _fmt_pair(m["frames"], is_int=True), _fmt_pair(m["ui_p95"]), _fmt_pair(m["ui_p99"]),
              _fmt_pair(m["raster_p95"]), _fmt_pair(m["raster_p99"]), _fmt_misses(m)]
             for p in GATED_PHASES for m in (result["phases"][p]["metrics"],)],
        ),
        "", "Process CPU and idle frames (medians: base -> cand (delta)):",
        *_render_table(
            ["phase", "cpu_mean %", "cpu_p95 %", "idle_frames"],
            [[p, _fmt_pair(m["cpu_mean"]), _fmt_pair(m["cpu_p95"]),
              f"{_fmt_pair(m['frames'], is_int=True)} [runs {m['frames']['baseline_runs']} -> {m['frames']['candidate_runs']}]"
              if p in IDLE_FRAME_PHASES else "-"]
             for p in CPU_PHASES for m in (result["phases"][p]["metrics"],)],
        ),
        "", "Gate failures (baseline vs candidate, across 3 runs per side):",
        *_render_table(
            ["phase", "base", "cand", "baseline_failures", "candidate_failures", "status"],
            [[p, f"{g['baseline_failed_runs']}/{REQUIRED_RUNS}", f"{g['candidate_failed_runs']}/{REQUIRED_RUNS}",
              fmt_f(g["baseline_failures"]), fmt_f(g["candidate_failures"]), g["status"]]
             for p in GATED_PHASES for g in (result["phases"][p]["gates"],)],
        ),
    ]
    base_state = "PASS" if gs["baseline_all_pass"] else f"FAIL ({len(gs['phases_with_baseline_failures'])}/{len(GATED_PHASES)} phases)"
    cand_state = "PASS" if gs["candidate_all_pass"] else f"FAIL ({len(gs['phases_with_candidate_failures'])}/{len(GATED_PHASES)} phases)"
    new_str = "; ".join(f"{i['phase']}({','.join(i['failures'])})" for i in gs["new_failures"]) or "none"
    res_str = "; ".join(f"{i['phase']}({','.join(i['failures'])})" for i in gs["resolved_failures"]) or "none"
    lines.extend(["", f"Gate summary: baseline={base_state}, candidate={cand_state}, new_failures={new_str}, resolved_failures={res_str}"])
    return "\n".join(lines)


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", nargs="+", required=True, metavar="PATH",
                        help="Baseline measurements.csv or three baseline run directories / scroll_frames.json files")
    parser.add_argument("--candidate", nargs="+", required=True, metavar="PATH",
                        help="Candidate measurements.csv or three candidate run directories / scroll_frames.json files")
    parser.add_argument("--expected-refresh-hz", type=float, default=None, metavar="HZ",
                        help=f"Require reports (and per-phase JSON samples) to match HZ within +/-{REFRESH_TOLERANCE_HZ} Hz")
    parser.add_argument("--allow-dirty", action="store_true",
                        help="Allow dirty git trees in JSON reports (runs within a side must still share diff_sha256)")
    parser.add_argument("--allow-emulator", action="store_true",
                        help="Allow emulator JSON reports (both sides must still match)")
    parser.add_argument("--json", action="store_true", help="Emit the comparison report as structured JSON")
    parser.add_argument("--fail-on-gate", action="store_true",
                        help="Exit with code 1 when any candidate run fails a phase gate")
    return parser


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.expected_refresh_hz is not None and (not _is_number(args.expected_refresh_hz) or args.expected_refresh_hz <= 0):
        parser.error("--expected-refresh-hz must be a positive finite number")
    try:
        base = load_side(args.baseline, side_name="baseline", allow_dirty=args.allow_dirty,
                         allow_emulator=args.allow_emulator, expected_refresh_hz=args.expected_refresh_hz)
        cand = load_side(args.candidate, side_name="candidate", allow_dirty=args.allow_dirty,
                         allow_emulator=args.allow_emulator, expected_refresh_hz=args.expected_refresh_hz)
        result = compare_sides(base, cand, expected_refresh_hz=args.expected_refresh_hz)
    except (OSError, ValueError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(result, indent=2) if args.json else format_comparison(result))
    return 1 if args.fail_on_gate and not result["gate_summary"]["candidate_all_pass"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
