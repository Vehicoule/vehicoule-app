---
name: adaptive
description: Use for requested changes to window size handling, folding, keyboard or pointer input in an existing Compose screen.
license: Complete terms in LICENSE.txt
metadata:
  upstream-author: Google LLC
  upstream-source: https://github.com/android/skills/tree/7f7b21730a605d112ca9f79b6e40105ce7b670ee/jetpack-compose
  refresh: Keep the source revision and LICENSE.txt with the references.
---

Start with the window layouts in the [design guide](../../../docs/DESIGN.md#layout-and-interaction). Test only the affected layouts and input modes. For resize changes, cross the affected breakpoint in both directions. Preserve the selected item, back stack and scroll position. A configuration change must leave the Rust queue and platform playback service running.

Use the reference that matches the change:

- Window constraints or posture — [MediaQuery](references/android/develop/ui/compose/layouts/adaptive/mediaquery/index.md) and [folding](references/foldable-tabletop.md).
- Navigation or multiple panes — [list/detail scenes](references/android/guide/navigation/navigation-3/recipes/material-listdetail.md) and [saving navigation state](references/android/guide/navigation/navigation-3/save-state.md).
- Content reflow — [Grid](references/android/develop/ui/compose/layouts/adaptive/grid/index.md) or [FlexBox](references/android/develop/ui/compose/layouts/adaptive/flexbox/index.md). Check availability on the target source set.
- Keyboard and pointer input — [keyboard shortcuts](references/keyboard_shortcuts.md), [pointers](references/custom_cursors.md) or [tooltips](references/tooltips.md).

For visual changes capture both themes with real content. Upstream examples illustrate individual techniques. Keep the existing navigation and component choices unless the task changes them.
