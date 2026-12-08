---
name: adaptive
description: Adapt a Vehicoule Compose screen to window size, folding, keyboard or pointer input while preserving navigation and playback.
license: Complete terms in LICENSE.txt
metadata:
  upstream-author: Google LLC
---

Start with the window layouts in the [design guide](../../../docs/DESIGN.md#layout-and-interaction). Resize the current destination from compact to expanded and back. Preserve the selected item, back stack and scroll position. A configuration change must leave the Rust queue and platform playback service running.

Use the reference that matches the change:

- Window constraints or posture — [MediaQuery](references/android/develop/ui/compose/layouts/adaptive/mediaquery/index.md) and [folding](references/foldable-tabletop.md).
- Navigation or multiple panes — [list/detail scenes](references/android/guide/navigation/navigation-3/recipes/material-listdetail.md) and [saving navigation state](references/android/guide/navigation/navigation-3/save-state.md).
- Content reflow — [Grid](references/android/develop/ui/compose/layouts/adaptive/grid/index.md) or [FlexBox](references/android/develop/ui/compose/layouts/adaptive/flexbox/index.md). Check availability on the target source set.
- Desktop input — [keyboard shortcuts](references/keyboard_shortcuts.md), [pointers](references/custom_cursors.md) or [tooltips](references/tooltips.md).

Check the affected layouts with real content and keyboard or touch input as appropriate. Capture both themes for visual sign-off.
