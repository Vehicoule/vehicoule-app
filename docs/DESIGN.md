# Design language

The shared Music UI uses Material 3 Expressive. Zinc is the light theme and Graphite is the dark theme. The appearance setting offers System, Light and Dark. Artwork supplies the color on screen. Chrome, controls, focus and selection use neutral tokens in both themes.

This is the specification for the shared M2 Shell and Player.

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

## Player and selection

- The mini-player, collapsed search bar and floating settings cards use `bg.surface` with `border.chrome`. List rows share that fill and use canvas gaps for separation.
- Use M3E `SegmentedListItem` rows with `ListItemDefaults.SegmentedGap`. The current track takes the selected shape, tonal fill, a bold primary title and a 6 dp primary dot.
- Play/pause, the selected compact navigation item and the selected appearance segment use strong fill. Previous, Next, Collapse and the heart use unfilled 48 dp targets on touch layouts. Keep inactive utility actions unfilled and use foreground emphasis to indicate an active state.
- An unliked heart is outlined in secondary ink. A liked heart is filled in primary ink. Keep progress and the mini-player ring monochrome. The ring follows the mini-player thumbnail and the separate Play/Pause action sits to the right of the mini-player.

## Type, artwork and spacing

Use platform-aware sans typography (Google Sans Flex or system sans, SF Pro or system sans on Apple). Distinguish page title, section, body, subhead and caption by size and weight. Use tabular numerals for time. Group related controls using the spacing scale 4, 6, 8, 12, 16, 20, 24 and 32 dp.

| Content | Artwork treatment |
| --- | --- |
| Album | Square, 10–14 dp corner radius |
| Artist | Circle |
| Playlist or mix | Square, 10–12 dp radius |
| Track | Compact square thumbnail, 6–8 dp radius |
| Video or book | 2:3 poster or cover, 10–14 dp radius. Widescreen video thumbnails use 16:9. |

Keep text off busy artwork. Import only the shared vector glyphs a slice uses and include the MIT notice. Use Home, Grid and the quarter-turned Stack glyph for Home, Explore and Library. Player controls use Google Material Icons Rounded. [Pinned icon source](https://github.com/openai/apps-sdk-ui/tree/0f00143c7a639906f1621fe58e1b6be7b5bea46d/src/components/Icon/svg) · [License](https://github.com/openai/apps-sdk-ui/blob/0f00143c7a639906f1621fe58e1b6be7b5bea46d/LICENSE)

## Layout and interaction

| Window | Navigation and playback |
| --- | --- |
| Compact | Icon-only ShortNavigationBar with localized accessibility names and a floating mini-player. Expand the player in a modal sheet. Queue and Lyrics replace artwork inside the sheet. Keep transport visible when the window has room and allow scrolling in shorter windows. |
| Medium | Expandable WideNavigationRail and mini-player. Keep the current destination and queue as the window changes size. |
| Expanded | Expandable WideNavigationRail and a central floating surface with continuous corners. Place the player and queue directly on the canvas at right. The player collapses into a narrow column. Show lyrics in the central surface. |

The universe picker occupies the mobile header or the rail header. It opens an anchored list of Music, Video and Books, with Music available in M2. Browse navigation leaves playback running.

Use shared loading, empty, offline and error states. Offer Undo for reversible changes and confirm irreversible deletion. On Android, support edge-to-edge insets, predictive back and at least 48 dp touch targets. On desktop, preserve the native titlebar and keyboard focus. Space controls playback, Ctrl or Command with the left or right arrow skips, and F11 toggles fullscreen. Ctrl or Command with comma opens Settings, I opens track information, and F opens Explore, where search ships in M3.

For visual review, show both themes with real media, including an idle row, the current track, a liked item and the expanded player. Check text legibility and control states at actual display size. The [contributor instructions](../AGENTS.md) define slice approval.
