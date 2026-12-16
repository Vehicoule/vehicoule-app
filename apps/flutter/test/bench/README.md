# Music Home and player gesture benchmark

In `nix develop .#flutter`, from `apps/flutter` with an unlocked arm64 Android device:

```sh
flutter build apk --debug --target-platform android-arm64
python3 test/bench/scroll.py -d <device-id>
```

To re-print the summary of an existing recording offline:

```sh
python3 test/bench/scroll.py --summarize build/bench/scroll_frames.json
```

Offline unit checks:

```sh
flutter test test/bench/scroll_window_test.dart
python3 -m unittest discover -s test/bench -p '*_test.py'
```

The runner stages the SDK integration test and prebuilt Rust library in a temporary
profile build. It installs or updates only `org.vehicoule.flutter.scrolltest`.
The test plays fixture audio, checks progress and pauses on exit.

Compare the first round trip separately from the six warm ones. The test then
performs four synthetic flings, six 600 ms drags between Music and Books, and
reloads a fresh track for opening and closing the sheet (mini-player tap, sheet
drag, mini-player drag up, collapse tap), forward and backward timeline seek
drags, and four paused legs. Linear feed scrolls take 900 ms each. Playback stays
on the same load and advances through active interactions; each timeline drag
checks its live preview and confirmed position.

Timing windows are half-open `(start, end]` from the trigger frame through the
final motion frame, without 16 ms edge trimming and without post-motion settle
or seek-confirmation idle tails. The summary reports `UI`, `raster`, and
combined `frame` (`max(UI, raster)`) stage budget misses separately from `span`
(`vsyncStart` through `rasterFinish`) counts over one refresh period, because
pipelined frames can overlap without missing a frame. Raw timings and
reproducibility metadata (git SHA/dirty state, device model/API/emulator label,
build mode, UTC timestamp, and per-phase track) are saved in
`build/bench/scroll_frames.json`. These measure pipeline work, not display
presentation, cold launch or physical touch latency.
