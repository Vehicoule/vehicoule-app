---
name: flutter-performance
description: Diagnose Flutter dropped frames, startup, memory or idle CPU on a measured interaction. Excludes Compose profiling.
---

Reproduce on the same device, refresh rate, media set and playback state. Separate cold and warm runs. Profile with [DevTools](https://docs.flutter.dev/tools/devtools/performance) in profile mode and confirm the result in release. Label emulator results separately.

Compare UI and raster frame times against the refresh budget. For rebuilds, trace subscriptions and playhead ticks. For raster costs, inspect decoded artwork size, clipping and offscreen layers. For idle CPU, check timers and bridge traffic while paused, hidden and detached.

Change one measured cause and replay the same gestures. Report sample size, frame misses and tail latency alongside resource costs. Distinguish presentation intervals from platform jank metrics. Recheck seek, queue identity and session restoration after optimization.
