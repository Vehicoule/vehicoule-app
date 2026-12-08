---
name: jetpack-compose-performance
description: Diagnose recomposition, missed frames or idle CPU in a Vehicoule Compose screen.
license: Complete terms in LICENSE.txt
metadata:
  upstream-author: Google LLC
---

Measure the affected interaction before and after the change on the same target, build type, dataset and refresh rate. For the desktop baseline, see the [UI decision record](../../../docs/UI-DECISION.md#measurements-behind-the-decision).

| Symptom | Inspect |
| --- | --- |
| A playhead tick recomposes the screen | Scope the snapshot subscription and defer animated reads to draw. [State and stability](references/state-and-stability.md) · [Drawing](references/graphics-performance.md) |
| List scroll drops frames | Use stable queue entry or media IDs and content types. Check work done during composition and measurement. [Lazy layouts](references/lazy-layouts.md) · [Layout](references/layouts.md) |
| Idle or paused UI keeps drawing | Check animation lifetime, cancellation and effect keys. [Animation](references/animation.md) · [Effects and threading](references/effects-and-threading.md) |

Keep bitmap and library caches in Rust. Recheck playback updates, item identity and navigation after optimizing. Report the measured change and any device coverage limits.
