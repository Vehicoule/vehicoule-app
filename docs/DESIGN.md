# Design

Zinc (light) and Graphite (dark) share neutral controls and let media supply color. Follow the system or choose either theme. G6s is the player reference. The compact Home preview follows HomeStudy option D, with integrated controls and a scrolling feature image.

## Color tokens

Use semantic roles. These values come from the [Compose theme](../apps/shared/src/commonMain/kotlin/org/vehicoule/shared/theme/VehicouleTheme.kt). Check them against the reference on a device before freezing Flutter tokens.

| Role | Zinc | Graphite |
| --- | --- | --- |
| Canvas | #E9ECF1 | #0B0C0E |
| Surface | #FFFFFF | #27292F |
| Tonal | #D3D8E2 | #3E414A |
| Strong / primary ink | #111215 | #F4F6F9 |
| On strong | #FFFFFF | #0B0C0E |
| Secondary ink | #454A54 | #CCD1DC |
| Inactive track | #B8BFC9 | #5D6270 |

The Flutter preview follows G6s with a white Zinc and tonal Graphite mini-player, a stronger inactive track (#858B95 / #767C89) and a selected row (#DFE3EA / #3E414A). These overrides await visual approval.

Keep white controls distinct from the Zinc canvas. Check pressed, selected and disabled states together. Reserve strong contrast for playback and active actions. Use the same interaction treatment for equivalent controls.

## Layout and interaction

- Android first. Use Material 3 Expressive selectively, including shape changes for play/pause. Prefer existing widgets and natural composition. Discuss a custom control replacement before building it. Keep touch targets at least 48 dp, label icons and test large text, system insets and Back.
- Home offers an immediate playable choice, familiar favorites and discovery. An immersive banner scrolls away at its natural size. Content passes behind invisible rounded boundaries aligned with the controls. Explore is intentional browsing by theme. Library retrieves saved media.
- Compact navigation places Home, Explore and Library below the mini-player. Search expands in the header. Keep Back in a consistent top-start position.
- Mini-player metadata and favorite sit beside a separate play/pause control. Progress follows its shape. Drag up to expand, down to stop, sideways to change tracks. Expansion and collapse follow the finger through pauses and reversals. Keep artwork and controls continuous.
- Full player keeps artwork visible with lyrics, gives synced lines tap-to-seek and auto-follow, and reveals the queue through a partial next row. Let the queue settle before scrolling its rows. Back closes lyrics or queue first. Suspend lyric tracking during manual scroll. No horizontal track swipe on full artwork.
- Desktop can use a denser sidebar and persistent player with keyboard focus and platform shortcuts. Preserve selection and playback across layout changes.

Review both themes with local or signed plugin media. Use video for gestures, including a slow reversal and an interrupted drag. Confirm that tapping and queue scrolling still work afterward.
