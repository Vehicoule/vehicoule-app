# Design language

Android uses [Material 3 Expressive](ANDROID-M3E.md). Zinc and Graphite define the identity across platforms. Zinc is the light theme and Graphite is the dark theme. The appearance setting offers System, Light and Dark. Artwork supplies the color on screen. Chrome, controls, focus and selection use neutral tokens in both themes.

Use the existing [theme](../apps/shared/src/commonMain/kotlin/org/vehicoule/shared/theme/VehicouleTheme.kt). Apply the rules below to the controls in the current slice. Leave other controls and interactions at their framework defaults.

## Color tokens

Map these roles once in the shared theme. Components consume the semantic role even when two Material slots have the same value.

| Role | Zinc | Graphite | Material slot or use |
| --- | --- | --- | --- |
| `bg.canvas` | `#E9ECF1` | `#0B0C0E` | `surface` · page, search backdrop, gaps between rows |
| `bg.surface` | `#FFFFFF` | `#27292F` | `surfaceContainerLowest` (light), `surfaceContainerLow` (dark) · floating chrome and idle rows |
| `bg.tonal` | `#D3D8E2` | `#3E414A` | `surfaceContainer`, `surfaceContainerHigh`, `secondaryContainer` · selection and secondary controls |
| `bg.strong` | `#111215` | `#F4F6F9` | `primary`, `primaryContainer` · focal actions and active toggles |
| `fg.primary` | `#111215` | `#F4F6F9` | `onSurface` · titles, liked heart, active dot and progress |
| `fg.secondary` | `#454A54` | `#CCD1DC` | `onSurfaceVariant` · metadata, durations and idle icons |
| `fg.onStrong` | `#FFFFFF` | `#0B0C0E` | `onPrimary`, `onPrimaryContainer` · content on strong fills |
| `border.chrome` | `fg.primary` at 12% | `fg.primary` at 18% | 1 dp outline on floating surface containers |
| `border.subtle` | `#C4CAD6` | `#464A56` | `outlineVariant` · dividers |
| `track.inactive` | `#B8BFC9` | `#5D6270` | `surfaceContainerHighest` · scrub rail, ring track, drag handle |
| `backdrop.veil` | `bg.canvas` at 68% | `bg.canvas` at 72% | Full-screen drawer over a 56 dp blur, with the veil feathered across 90% of the swipe width |

Use only canvas and the three specified surface levels. In Zinc, keep the surface white, the canvas at or below `#E9ECF1` and the tonal fill at or below `#D3D8E2`. In Graphite, canvas to surface and surface to tonal each span about 11 or more CIELAB lightness units. On a tonal row, secondary text has a contrast ratio of 6.22:1 in Zinc and 6.66:1 in Graphite. Keep the respective floors at 6:1 and 6.5:1. Use `fg.onStrong` inside inverted controls.

## Compact Android shell

- Use a small extended FAB for the current universe and a medium split button for Search and Settings. Show the Search label beside the magnifier when it fits. Keep Settings icon-only. Keep the universe label on one line and drop its decorative icon if space runs out. Give each icon-only action an accessible name. Use surface fills for the FAB, Settings, Back and the search field. In Zinc, these controls are white on the grey canvas. Search keeps its strong fill in browse mode.
- The universe menu, Search and Settings share a standalone Back button at the same top-start position. The universe menu shows the current universe as the title and the other two as Material FAB menu items below the header.
- Search expands across the remaining width with a focused field and Clear when text is present. Returning restores the selected universe and destination.
- Inset the content by 12 dp on both sides and leave 12 dp below the header controls. Clip the viewport once with the large Material shape so all four corners stay rounded during scrolling. Use a single surface for the empty shell and let the canvas show through the gaps between segmented rows.
- Reserve space in the scaffold for an opaque, canvas-colored `ShortNavigationBar`. Content scrolls between the header and the bar. Distribute Home, Explore (nine dots) and Library evenly between side insets of up to 48 dp, shrinking the insets first on narrow windows. Use 28 dp icons with accessible names and no visible text. Keep the navigation surface free of blur and gradients.

## Android player and selection

- Show the mini-player above compact navigation in browse mode when a track is selected. Leave 12 dp of canvas above and on both sides. Put the artwork, title, artist and favorite toggle in a large rounded surface. A separate 56 dp play/pause button sits inside a 68 dp determinate progress ring. Use the Material medium pressed shape. At 200% font on a 320 dp screen, omit the artwork and allow two title lines.
- The mini-player and floating settings cards use `bg.surface` with `border.chrome`. List rows share that fill and use canvas gaps for separation.
- Use M3E `SegmentedListItem` rows with `ListItemDefaults.SegmentedGap`. The current track takes the selected shape, tonal fill, a bold primary title and a 6 dp primary dot.
- Play/pause and the selected Player/Queue or appearance segment use strong fill. In the full player, Previous, Next, Collapse and the heart use tonal fill. The compact favorite toggle sits directly on the mini-player surface. Shuffle and Repeat switch from tonal to strong when enabled.
- An unliked heart is outlined in secondary ink. A liked heart is filled in primary ink. Its player button retains the same tonal background. Keep progress and the mini-player ring monochrome.

## Type, artwork and spacing

Use platform-aware sans typography (Google Sans Flex or system sans, SF Pro or system sans on Apple). Distinguish page title, section, body, subhead and caption by size and weight. Use tabular numerals for time. Group related controls using the spacing scale 4, 6, 8, 12, 16, 20, 24 and 32 dp.

| Content | Artwork treatment |
| --- | --- |
| Album | Square, 10–14 dp corner radius |
| Artist | Circle |
| Playlist or mix | Square, 10–12 dp radius |
| Track | Compact square thumbnail, 6–8 dp radius |
| Video or book | 2:3 poster or cover, 10–14 dp radius. Widescreen video thumbnails use 16:9. |

Keep text off busy artwork. Use [Material Symbols Rounded](https://github.com/google/material-design-icons/tree/10ecc14790612ca8fd164e3f4ffe9c16fc50d5b7/symbols/android) on Android. Import only the 24 dp vectors in use and include the [Apache 2.0 license](../apps/android/app/src/main/assets/licenses/material-symbols.txt). Navigation uses filled Home, Apps and Newsstand.

## Layout and interaction

Use these Android layouts when adapting the requested screen.

| Window | Navigation and playback |
| --- | --- |
| Compact | Bottom navigation and mini-player. Expand the player in a modal sheet. |
| Medium | Navigation rail. Keep the current destination and queue as the window changes size. |
| Expanded | Rail or sidebar with a collapsible player/queue pane on the right. |

Use shared loading, empty, offline and error states. Offer Undo for reversible changes and confirm irreversible deletion. On Android, support edge-to-edge insets, predictive back and at least 48 dp touch targets. For future Desktop work, use a neutral layout with native titlebar behavior, keyboard focus and platform shortcuts.

For visual review, show both themes with real media. Include the states affected by the change, such as an idle row, the current track, a liked item or the expanded player. Check text legibility and control states at actual display size. The [contributor instructions](../AGENTS.md) define slice approval.
