# Design

Zinc (light) and Graphite (dark) share neutral controls and let media supply color. Follow the system or choose either theme. Use HomeStudy option D for Home and G6s for the mini-player, full player and transitions. Judge the experience in motion as well as at rest.

## Product direction

- Music, Video and Books share three destinations. Home offers an immediate choice, familiar media and discovery. Explore supports deliberate browsing by theme or intent. Library helps people retrieve saved media. Adapt artwork proportions, metadata and actions to each medium.
- Make frequent switches between universes easy. Keep the current destination when switching and remember each universe's place within it. Someone moving from Music Library to Video should land in Video Library and find their previous position when they return to Music.
- Playback belongs to the whole app. Music continues while browsing videos or reading a book. Starting video playback suspends music. Keep the active media identifiable and its controls accessible across universes.
- Keep the interface quiet at rest. Use typography and spacing to establish hierarchy, then use expressive motion to show what changed. Design the mini-player and full player together so artwork and controls have a clear path between them.
- Preserve a recognizable layout and visual identity across platforms. On desktop, integrate native window controls into the shell and retain platform window behavior, shortcuts and keyboard navigation.

## Compact direction

Keep all three universes one tap away. Label the active one when space allows. Floating top-bar capsules use translucent monochrome surfaces over immersive artwork (Zinc 0.70, Graphite 0.78) and turn solid as the artwork leaves. Avoid `BackdropFilter` to keep offscreen blur passes at zero within the 120 Hz raster budget. Keep the active pill, mini-player and navigation opaque. Use continuous corners and inset the inner curve by the surrounding padding. Carry this relationship through the top and bottom scroll boundaries.

Give the feature title the strongest weight and scale. Pair a wide discovery cover with a narrower one. Use quiet, grouped rows for familiar media and a monochrome surface for the persistent player. Reserve the strongest monochrome contrast for playback.

The exact curves, Explore layouts and music resumption after video remain open.

## Music Library

The compact hub pairs a large Liked tracks cover with three grouped rows for Downloads, History and My Top 50. Below it, place Playlists, Albums, Artists and Local files in a two-by-two group with artwork from the collection. Put playlist creation beside the section heading. Liked tracks is the only dedicated track list on the hub. Search can reach any saved track.

Follow with a horizontal pinned shelf and grouped recent additions. Omit empty shelves. When little is saved, use rows for available categories. On first use, offer folder tracking and individual imports. Keep loading, failed reads and revoked folder access distinguishable from an empty collection.

Use the existing feed boundaries, press feedback, top bar and persistent player. Preserve the active destination, scroll anchor and any local filter when returning from details. Open the same album, artist and playlist details from Explore and Library.

- Use an immersive album cover, a compact heading on scroll and disc navigation for multi-disc releases. Choose column count from available width, text scale and preferred density. Pinch and explicit controls should preserve the album in focus.
- Offer an indexed artist directory with favorites and a portrait grid. Use artwork or the standard artist fallback when a portrait is absent.
- Offer playlist grid and list views. Show drag handles in edit mode. Keep ordinary scrolling independent of reordering.
- Reuse track rows for likes, dated listening history and ranked results. A repeated listen has its own occurrence, while the favorite belongs to the track. Use the Explore podium for the personal chart.
- Separate watched folders from individual imports. Keep transfers collapsible above playable downloads and show the space reclaimed before removing a copy.

Validate compact and expanded constraints, long English and French labels, large text and reduced motion. Review real Zinc and Graphite captures for each implemented UI slice.

## Flutter color tokens

| Role | Zinc | Graphite |
| --- | --- | --- |
| Canvas | #ECEEF2 | #0D0E11 |
| Surface | #FFFFFF | #23252B |
| Mini-player | #FFFFFF | #3E414A |
| Strong / primary ink | #101114 | #F6F7FA |
| On strong | #FFFFFF | #0D0E11 |
| Secondary ink | #464A54 | #C7CBD4 |
| Inactive track | #707783 | #8A919C |

Keep white controls distinct from the Zinc canvas. Check pressed, selected and disabled states together. Reserve strong contrast for playback and active actions. Use the same interaction treatment for equivalent controls.

## Layout and interaction

These are product targets. The [current Android slice](../apps/flutter/README.md) supports System, Zinc and Graphite themes plus System, English and French language choices in Settings, and supports tapping or dragging up to expand. Swipe-to-stop and sideways track changes are deferred. Queue, shuffle, repeat and lyrics reflect live Rust playback state in release builds; the header add-to-playlist and download toggles remain debug-only until wired.

- Android first. Use Material 3 Expressive selectively, including shape changes for play/pause. Prefer existing widgets and natural composition. Discuss a custom control replacement before building it. Keep touch targets at least 48 dp, label icons and test large text, system insets and Back.
- The immersive Home banner scrolls away at its natural size. Keep image, title and action moving together. Align the invisible rounded scrolling boundaries with adjacent controls. Check the spacing between nested corners as content passes through those boundaries.
- Compact navigation places Home, Explore and Library below the mini-player. Reserve search and settings for dedicated pages. Keep Back in a consistent top-start position.
- Mini-player metadata and favorite sit beside a separate play/pause control. Progress follows its shape. Drag up to expand, down to stop, sideways to change tracks. Expansion and collapse follow the finger through pauses and reversals. Keep artwork and controls continuous.
- Full player keeps artwork visible with lyrics, gives synced lines tap-to-seek and auto-follow, and reveals the queue through a partial next row. Let the queue settle before scrolling its rows. Back closes lyrics or queue first. Suspend lyric tracking during manual scroll. No horizontal track swipe on full artwork.
- Desktop can use a denser sidebar and persistent player with keyboard focus and platform shortcuts. Preserve selection and playback across layout changes.

Review both themes with local or signed plugin media. Use video for gestures, including a slow reversal and an interrupted drag. Confirm that tapping and queue scrolling still work afterward.
