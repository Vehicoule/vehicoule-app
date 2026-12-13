# Android Material 3 Expressive lookup

These entry points match `androidx.compose.material3:material3-android:1.5.0` on the app's release runtime classpath. [Design](DESIGN.md) defines the intended behavior. For shared code, check the desktop target separately.

| Control | Source file | What to look for |
| --- | --- | --- |
| Universe button | `FloatingActionButton.kt` | `SmallExtendedFloatingActionButton` has a `RowScope` content overload and a separate `text`, `icon`, `expanded` overload. |
| Universe menu | `FloatingActionButtonMenu.kt` | `FloatingActionButtonMenuItem` is an extension on `FloatingActionButtonMenuScope`. |
| Search and Settings | `SplitButton.kt` | `SplitButtonLayout` takes two slots. See `SplitButtonDefaults.LeadingButton`, `TrailingButton` and `MediumContainerHeight`. |
| Search field | `SearchBar.kt` | Find `SearchBarDefaults.InputField` by its `textFieldState` and `searchBarState` parameters. Legacy overloads have different opt-ins. |
| Compact navigation | `ShortNavigationBar.kt` | `ShortNavigationBar` and `ShortNavigationBarItem` expose separate bar and item defaults. |
| Track rows | `ListItem.kt`, `ListItemDefaults.kt` | `SegmentedListItem` has distinct `selected` and `checked` overloads. See `ListItemDefaults.segmentedShapes(index, count)` and `SegmentedGap`. |
| Playback actions | `IconButton.kt` | Look for `IconButton` with plural `shapes` for pressed feedback and `FilledIconToggleButton` for checked state. |
| Playback position | `ProgressIndicator.kt`, `Slider.kt` | The determinate `CircularProgressIndicator` takes a progress lambda. The `SliderState` overload of `Slider` exposes thumb and track slots. |
| Animated progress | `WavyProgressIndicator.kt` | `LinearWavyProgressIndicator` exposes amplitude and speed. Its gap separates progress from the remaining track. A seekable `Slider` uses `SliderDefaults.Track` with `thumbTrackGapSize`. Version 1.5.0 has no built-in wavy slider track. |

## Verify a component against the resolved sources

From the repository root in the [development shell](../README.md), check the selected Android artifact after any dependency change.

```sh
(cd apps/android && gradle :app:dependencyInsight \
  --configuration releaseRuntimeClasspath \
  --dependency androidx.compose.material3:material3-android)
```

Set `version` to the selected version in the report header. The Compose BOM and JetBrains Material versions use different numbering. This example extracts the matching Google Maven sources in a temporary directory and prints all segmented row signatures with their annotations.

```sh
(
  set -eu
  version=1.5.0
  base=https://dl.google.com/dl/android/maven2/androidx/compose/material3/material3-android
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cd "$tmp"
  curl -fsSL "$base/$version/material3-android-$version-sources.jar" -o sources.jar
  jar xf sources.jar
  grep -n -B 8 -A 16 'fun SegmentedListItem(' commonMain/androidx/compose/material3/ListItem.kt
)
```

For another component, change the file and function in the last command. Check the exact overload, its enclosing scope and its parameter types for opt-ins. Skip declarations marked `DeprecationLevel.HIDDEN`. The `@material3expressive` KDoc tag alone requires no opt-in. Follow default arguments into the corresponding `Defaults` object and check `androidMain` for platform implementations of `expect` declarations.
