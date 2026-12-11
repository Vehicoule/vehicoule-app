---
name: jetpack-compose-performance
description: Investigate reported or measured recomposition, missed frames or idle CPU in a Compose screen.
license: Complete terms in LICENSE.txt
metadata:
  upstream-author: Google LLC
  upstream-source: https://github.com/android/skills/tree/7f7b21730a605d112ca9f79b6e40105ce7b670ee/jetpack-compose
  refresh: Keep the source revision and LICENSE.txt with the references.
---

Measure the affected interaction before and after the change on the same target, build type, dataset and refresh rate. Use the current build as the baseline.

| Symptom | Inspect |
| --- | --- |
| A playhead tick recomposes the screen | Scope the snapshot subscription and defer animated reads to draw. [State and stability](references/state-and-stability.md) · [Drawing](references/graphics-performance.md) |
| List scroll drops frames | Use stable queue entry or media IDs and content types. Check work done during composition and measurement. [Lazy layouts](references/lazy-layouts.md) · [Layout](references/layouts.md) |
| Idle or paused UI keeps drawing | Check animation lifetime, cancellation and effect keys. [Animation](references/animation.md) · [Effects and threading](references/effects-and-threading.md) |

Keep bitmap and library caches in Rust. Recheck playback updates, item identity and navigation after optimizing. Report the measured change and any device coverage limits.
