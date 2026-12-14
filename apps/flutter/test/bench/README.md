# Music Home scroll benchmark

In `nix develop .#flutter`, from `apps/flutter` with an unlocked arm64 Android device:

```sh
flutter build apk --debug --target-platform android-arm64
python3 test/bench/scroll.py -d <device-id>
```

The runner stages the SDK integration test and prebuilt Rust library in a temporary
profile build. It installs or updates only `org.vehicoule.flutter.scrolltest`.
The test plays fixture audio, checks progress and pauses on exit.

Compare the first round trip separately from the six warm ones. The test then
performs four synthetic flings and four paused legs. All non-fling legs scroll
the full feed linearly over 900 ms. The summary uses Flutter build and raster
durations inside the motion windows, excluding 16 ms at either end. The span
row measures time from vsync start through raster finish. Consecutive frames
can overlap, so a span above one refresh period need not mean a missed frame.
Raw timings
are in `build/bench/scroll_frames.json`. These measure pipeline work, not display
presentation, cold launch or physical touch latency.
