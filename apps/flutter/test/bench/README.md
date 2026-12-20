# Music Home and player gesture benchmark

Enter `nix develop .#flutter`, then switch to an **already installed** Android
SDK before building. The Nix SDK alone lacks platform 36 for Flutter 3.50.1's
integration plugin and CMake 3.22.1 for the APK build. Keep platform 37.1,
Build Tools 37.0.0 and NDK 30.0.16248370 in the same SDK. For example, on macOS:

```sh
export ANDROID_HOME="$HOME/Library/Android/sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/30.0.16248370"
export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
```

From `apps/flutter`, with an unlocked arm64 Android device for the last step:

```sh
flutter pub get --enforce-lockfile
flutter build apk --debug --target-platform android-arm64 --no-pub
python3 test/bench/scroll.py --stage-check
python3 test/bench/scroll.py -d <device-id>
```

To re-print the summary of an existing recording offline (optionally with custom
UI/raster gates, JSON output, or non-zero exit on gate failure):

```sh
python3 test/bench/scroll.py --summarize build/bench/runs/<attempt>/scroll_frames.json
python3 test/bench/scroll.py --summarize build/bench/runs/<attempt>/scroll_frames.json --ui-gate-ms 1.0 --json --fail-on-gate
```

`--summarize` requires all expected benchmark phases to be present; a partial
report fails the gate with a `Missing phases:` list instead of passing silently.
Emulator devices are rejected by default; pass `--allow-emulator` to opt in
(results are not representative of physical hardware).

Offline unit checks:

```sh
flutter test --no-pub test/bench
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s test/bench -p '*_test.py'
```

The runner rejects a missing, replaced or stale JNI build receipt **before**
staging, including changes to tracked or new source files. Rebuild the debug
APK after editing. Only the recorded ARM64 library is copied into the temporary
profile app. The SDK integration test adds dependencies only to that copy;
the result records the checked-in and effective stage lock digests. The
`--stage-check` gate analyzes the assembled test and driver without a device;
`--offline` uses cached packages for staged pub resolution. Only the device
run requires the full SDK preflight; `--stage-check` does not build the APK.

A live run verifies the profile manifest, AOT payload, fixture bytes and JNI
provenance before drive. It installs or updates only `org.vehicoule.flutter.scrolltest`.
The test plays fixture audio, checks progress and pauses on exit.

Compare the first round trip separately from the six warm ones. The test then
performs four synthetic flings, six 600 ms selector drags (Music → Books →
Video → Music → Video → Books → Music), six Home ↔ Explore navigation bar tab
switches (`tab_switch`), four vertical flings across `ExploreHub`
(`explore_scroll`), and four horizontal flings across the hero
`WeightedCardCarousel` (`carousel_fling`). Each selector leg checks the
selected button, not just whether the Music feed disappeared. The selector frame
window measures finger travel through the first pump after release, not the
subsequent fade settling. This route differs from schema 1. The runner reloads a
fresh track for opening and closing the sheet (mini-player tap, sheet drag,
mini-player drag up, collapse tap), forward and backward timeline seek drags,
four paused legs, and a zero-input `idle_paused` frame window (flagging more
than two stray frames by default via `--idle-max-frames`). Linear feed scrolls
take 900 ms each. Playback stays on the same load and advances through active
interactions; each timeline drag checks its live preview and a host position
jump on the same load that exceeds ordinary 1× progress plus one second of
sampling slack. The recorded jumps are evidence of a discontinuity near the
target, not a correlated seek-ID ack.

Timing windows are half-open `(start, end]` from the trigger frame through the
final motion frame, without 16 ms edge trimming and without post-motion settle
or seek-confirmation idle tails. Sheet open/close legs and `tab_switch` legs
use `MotionSettleTracker` to find the final motion frame: the window ends at
the last frame with value motion or target arrival, confirmed stable for 120 ms,
rather than a fixed sleep. `validate_run` rejects reports with non-monotonic
frame timestamps, frames falling outside their phase's declared `windows_us`,
or leg windows with zero frames (truncated legs); `idle_paused` may have zero
frames. The summary reports `UI`, `raster`, and
combined `frame` (`max(UI, raster)`) means, quantiles, and stage budget misses
separately from `span` (`vsyncStart` through `rasterFinish`) counts over one
refresh period, because pipelined frames can overlap without missing a frame.
It also prints a per-phase gate table (`frames`, `ui_mean_ms`, `ui_p95_ms`,
`raster_mean_ms`, `raster_p95_ms`, `misses`, and PASS/FAIL) and stores
`gate_summary` in `scroll_frames.json`. Gates per interactive phase:

- **UI gate** (`--ui-gate-ms`, default `1.0`): UI mean and p95 must stay under.
- **Raster gate** (`--raster-gate-ms`, default: the frame budget derived from
  the refresh rate, e.g. `8.33 ms` at 120 Hz): raster mean and p95 must stay
  under. A raster-only regression (fast UI, slow raster) fails the phase.
- **Frame misses** (`--max-frame-misses`, default `0`): frames where UI or
  raster exceeds `budget_us` are counted; any miss fails the phase by default.
- **Idle gate** (`--idle-max-frames`, default `2`): `idle_paused` allows up to
  this many stray frames.

These timings describe pipeline work, not CPU, display presentation, cold
launch or physical touch latency.

## Library baseline

Before changing the runtime, run the existing Home, Explore and player
workload three times from one clean commit on the same physical phone.
Keep the SDK, fixture set, playback volume and display mode fixed. Use the
debug APK and stage check above. Set `ANDROID_SERIAL` to the phone's serial
and run from `apps/flutter` in the Flutter shell:

```sh
(
  set -eu
  for pass in 1 2 3; do
    echo "Baseline run $pass of 3"
    python3 test/bench/scroll.py -d "${ANDROID_SERIAL:?}" --expected-refresh-hz 120
  done
)
```

The requested rate checks the reported rate and available phase readings
within 0.5 Hz. It does not configure the phone.
Use a separate series for each refresh mode. Check a completed run with
`python3 test/bench/scroll.py --summarize <path>/scroll_frames.json --expected-refresh-hz 120`.
On a rate mismatch, inspect `attempt.json` and use the same command with
`scroll_raw.json`. An interrupted run may lack a complete raw report.
Keep mismatches and interrupted attempts out of the three comparable runs.
Retain complete runs that fail a performance gate and report those failures.

Record commit, device model, reported Hz, sample counts, UI and raster p95
and p99, stage misses, process CPU and paused idle frames per phase. Keep
each run visible and compare medians across runs with the same phase names.
Separate first visits from warm repetitions. A Home result cannot establish
Library performance. Add Library scenarios when their interactions exist,
including empty, sparse and large collections, density changes and a
concurrent update. Track first content latency and retained memory separately.

## Library scenarios

Run the isolated Library workload from `apps/flutter` after the ARM64 debug
build. It uses the same staging process as the reference workload and writes
separate reports in `build/bench/library_runs/`.

```sh
python3 test/bench/library_profile.py --stage-check
python3 test/bench/library_profile.py -d "${ANDROID_SERIAL:?}" --expected-refresh-hz 120
```

The scenarios cover the empty hub, a sparse library, a large album grid,
density changes and a revision during scrolling. They use Flutter widgets
with in-memory data. First-content timings exclude native storage and playback.
Process RSS includes native memory and does not measure retained Dart objects.
Use these measurements for comparisons between Library runs only.

## Comparing L0 and L9 runs

Use `test/bench/compare.py` (Python stdlib, calling sibling `test/bench/scroll.py`
directly) to compare three comparable baseline runs against three comparable
candidate runs from `apps/flutter` in the Flutter shell. Each side accepts
either three complete attempt directories / `scroll_frames.json` reports under
`build/bench/runs/` or a three-run `measurements.csv` series:

```sh
python3 test/bench/compare.py \
  --baseline build/bench/<baseline-dir>/measurements.csv \
  --candidate \
    build/bench/runs/<candidate-1> \
    build/bench/runs/<candidate-2> \
    build/bench/runs/<candidate-3> \
  --expected-refresh-hz 120
```

When raw runs exist on both sides (preferred, because full JSON metadata is
checked), pass three attempt directories for each side. You can also self-check
a `measurements.csv` export against its own three raw runs (expecting zero
deltas across all 14 phases and unchanged prior gate failures):

```sh
python3 test/bench/compare.py \
  --baseline \
    build/bench/runs/<baseline-1> \
    build/bench/runs/<baseline-2> \
    build/bench/runs/<baseline-3> \
  --candidate \
    build/bench/runs/<candidate-1> \
    build/bench/runs/<candidate-2> \
    build/bench/runs/<candidate-3> \
  --expected-refresh-hz 120
```

For JSON inputs, `compare.py` delegates schema-2 frame, CPU, gate, and per-phase
refresh-rate validation to `scroll.validate_run` (including
`--expected-refresh-hz`), rejects incomplete `attempt.json` records, dirty
working trees, and emulators by default (`--allow-dirty`, `--allow-emulator`),
and checks matching commit per side plus matching `device.model`,
`manufacturer`, `abi`, `sdk_int`, `emulator`, `mode`, fixture track/count, and
refresh rate within 0.5 Hz across runs.

CSV and comparability limitations:

- **Model equality does not prove the same physical device.** `compare.py`
  compares `device.model` and omits device serials from all output; two
  different phones of the same model will pass, so keep both series on the same
  physical unit yourself.
- **Metadata absent in CSV cannot be validated.** A `measurements.csv` side
  records only per-run `commit`, `model`, `hz`, aggregated metrics, and failure
  tags. Schema version, `mode`, `attempt.json` status, `dirty`/`diff_sha256`,
  `emulator`, `manufacturer`, `abi`, `sdk_int`, fixture track/count,
  `recorded_at`, raw frame/CPU integrity, and per-phase `refresh_hz` samples are
  not present in CSV and cannot be verified for a CSV side.

Output reports per-run summaries, per-phase medians, and `candidate - baseline`
deltas across all 14 phases (11 interactive phases, combined `warm`,
`idle_paused`, and CPU-only `idle_playing`) for frame timings, stage misses,
process CPU, `idle_paused` stray frames, and existing/new/resolved gate
failures, while omitting device serials. Pass `--json` for structured output and
`--fail-on-gate` to exit 1 when any candidate run fails a phase gate.

## Process CPU (schema 2)

An Android ARM64 test-only isolate reads Bionic
[`clock()`](https://android.googlesource.com/platform/bionic/+/master/libc/bionic/clock.cpp)
(`CLOCK_PROCESS_CPUTIME_ID`, microseconds in NDK 30) for **all threads in
the app process**, including the sampler. This is neither system-wide CPU nor
energy consumption. No sampler runs in the standard APK.

- `process_cpu.phases.<name>.samples` contains cumulative
  `[elapsed_us, process_cpu_us]` at start, nominally every 100 ms and at stop.
  CPU spans the entire interaction body, including inter-leg waits and seek
  confirmation, not just the narrower frame windows. The separate three-second
  `idle_playing` and `idle_paused` phases have no gestures. The `paused` phase
  still scrolls.
- `process_cpu_summary` reports wall-weighted mean (100 × total CPU delta /
  total elapsed), nearest-rank p95 of periodic interval percentages, interval
  count and largest sample gap. The trailing partial interval contributes only
  to the mean and gap check. 100% is one CPU core; multithreaded work can exceed
  it. Below five periodic intervals or above a 200 ms gap, p95 is reported as
  unavailable. Inspect sample counts before comparing tails. An idle phase
  shorter than 2.9 s fails the run. Legacy files have no CPU measurements.
- Compare only the same device, media, volume, refresh mode and build profile
  without screen recording. Verify the starting refresh rate against the
  intended mode. The test records the rate at both ends of each phase and
  fails on missing rates or drift above 0.5 Hz. These are reported display
  rates, not a continuous panel trace or presented-frame counts.

## Evidence

Each attempt creates a unique `build/bench/runs/<UTC>-<suffix>/` directory.
`attempt.json` records state, device, Git SHA and diff digest, APK and native
hashes as available. Only `complete` plus `scroll_frames.json` is a success.
Failures and interruptions retain their own attempt and any driver output
(`scroll_raw.json`); a hard-killed process can leave a non-final status.
The local records include the device serial; redact it before sharing.
