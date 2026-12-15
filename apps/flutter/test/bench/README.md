# Music Home and player gesture benchmark

In `nix develop .#flutter`, from `apps/flutter` with an unlocked arm64 Android device:

```sh
flutter build apk --debug --target-platform android-arm64
python3 test/bench/scroll.py -d <device-id>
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
checks its live preview and confirmed position. The summary uses Flutter build
and raster durations inside the motion windows, excluding 16 ms at either end.
The span row measures time from vsync start through raster finish. Consecutive
frames can overlap, so a span above one refresh period need not mean a missed
frame. Raw timings are in `build/bench/scroll_frames.json`. These measure
pipeline work, not display presentation, cold launch or physical touch latency.
