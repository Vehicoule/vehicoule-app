<!-- Generated from docs/components/slider.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Slider

## Usage

- A value within known bounds where the position matters more than the exact number, applied as it moves: volume,
  zoom, opacity, a radius in a theme editor. Two thumbs: a range (a price from 20 to 80, a time window).
- A filter over a range of results: the histogram shows how many fall at each value, so the user sees where the
  results are before dragging (a price, a market cap, a duration); paired Min / Max fields below take an exact value
  (Examples).
- Named stops along a scale (0 / 25 / 50 / 75 / 100, Low / High): `marks`.
- Search terms: slider, range slider, range input, track bar, volume slider, scrubber (not for media), dual slider,
  histogram slider, price filter, distribution, ticks, value label, value tooltip.

## When not to use

| Need | Use instead |
|---|---|
| An exact number, typed or stepped by one | `nsh/base`'s `NumberInput` (wrapped by this library later); the gallery's `Stepper` is that |
| Progress the user does not change | `Progress` |
| A few named steps | [ToggleGroup](toggle-group.md), [RadioGroup](radio-group.md) |
| A media timeline with buffering and chapters | The app's own control on `nsh/base`'s `Slider` |
| A chart of the data to read on its own | A chart: the histogram is a guide to the slider, without axes or values |

## API

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `number \| [number, number]` / `Prop<Option<SliderValue>>` | Uncontrolled | The value (controlled); a pair makes two thumbs. The app sets it in `onChange` |
| `defaultValue` | `default_value` | `SliderValue` | `0` | The first value while uncontrolled |
| `min` / `max` | `min` / `max` | `number` | `0` / `100` | The bounds |
| `step` | `step` | `number` | `1` | The step values snap to; `0`: any |
| `scale` | `scale` | `"linear"` \| `"logarithmic"` (`SliderScale`) | `"linear"` | How values spread along the track |
| `axis` | `axis` | `"horizontal"` \| `"vertical"` (`Axis`) | `"horizontal"` | The direction (an orientation); read when made |
| `disabled` | `disabled` | `boolean` | `false` | No changes, dimmed |
| `histogram` | `histogram` | `number[]` / `Vec<f64>` | `[]` (none) | How many results fall in each of equal stretches of the track, from `min` to `max`: bars above the track, those between the thumbs (from `min` to a single thumb) in the range's color. Horizontal sliders only. Counts that come later: give zeros of the right length at first (Decisions 6) |
| `marks` | `marks` | `SliderMark[]` (`number \| { value, label? }`) / `Vec<SliderMark>` | `[]` (none) | Ticks below the track at these values, each with an optional label under it. Horizontal sliders only |
| `bubble` | `bubble` | `"none"` \| `"auto"` \| `"always"` (`SliderBubble`) | `"none"` | When the value shows in a bubble above its thumb: never; while the user is on a thumb (under the pointer, dragged, with the keyboard focus); or always. Horizontal sliders only |

Whether a slider has a histogram, marks or a bubble at all is read when made: a slider made with none of them is
`nsh/base`'s slider itself (Implementation), and shows none given later (debug builds warn). One made with any of them
follows every change of the three, `[]` and `"none"` included. Counts that come later start as zeros of the right
length.
| `formatValue` | `format_value` | `(value: number) => string` / `Option<SliderFormat>` | The value with the step's decimals | The bubble's text for a value (`v => "$" + v`, `v => v + "%"`) |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call the thumb (a range's end thumb). Set it even beside a label (Input's G1) |
| `startAccessibilityLabel` | `start_accessibility_label` | `string` | `accessibilityLabel` | A range's start thumb ("Minimum price") |
| `class` / `style` | `class` / `style` | | | The root, merged last |
| `trackClass` / `trackStyle` | `track_class` / `track_style` | | | The rail (`nsh/base`'s indicator) |
| `rangeClass` / `rangeStyle` | `range_class` / `range_style` | | | The filled stretch |
| `thumbClass` / `thumbStyle` | `thumb_class` / `thumb_style` | | | Each thumb |
| `histogramClass` / `histogramStyle` | `histogram_class` / `histogram_style` | | | The histogram's box (its height: `h-16`) |
| `marksClass` / `marksStyle` | `marks_class` / `marks_style` | | | The row of ticks and labels |
| `bubbleClass` / `bubbleStyle` | `bubble_class` / `bubble_style` | | | Each bubble |

A part's `<part>Class` follows the library's generated class and overrides it (`trackClass="bg-secondary"`); its
`<part>Style` is merged last. `nsh/base`'s `children` (content after the track) is not exposed: a value label is the
app's, beside the slider, where it lines up with the form's other labels; `marks` and `bubble` cover the labels that
belong to the track itself.

`SliderMark` is a number (a tick without a label) or `{ value: number; label?: string }`; Rust:
`SliderMark::new(25.0)`, `SliderMark::new(0.0).label("Low")`, or `25.0.into()`. A mark outside `min`..`max` is not
drawn.

`SliderFormat` is the app's function: in TSX any `(value: number) => string`; in Rust
`SliderFormat::new(|v| format!("{v}%").into())`. A TSX function answers in the next JS turn (NSH's functions from
Rust): the library asks it ahead for the values shown and their neighbors a step away, keeps its answers while it is
the same function, and shows a value's last answer until a new one comes (NSH gaps 7).

### Events

| TSX | Rust (`SliderEvent`) | Payload | When |
|---|---|---|---|
| `onChange` | `Change(SliderValue)` | `{ value }` | The user changed the value (a press, a drag, a key, a screen reader), each time it changes |
| `onChangeEnd` | `ChangeEnd(SliderValue)` | `{ value }` | The change ended (released, a key's step done): the time to save it |

`nsh/base`'s events, forwarded, under NSH's names (conventions).

### Parts

| Part | What | Customize with |
|---|---|---|
| root | `nsh/base`'s slider; with parts, the column around the histogram, the slider and the marks | `class` / `style` |
| `track` | The rail | `trackClass` / `trackStyle` |
| `range` | From `min` to the thumb, or between two thumbs | `rangeClass` / `rangeStyle` |
| `thumb` | Each thumb | `thumbClass` / `thumbStyle` |
| `histogram` | The bars' box, above the track | `histogramClass` / `histogramStyle`; the bars by the `slider-histogram-*` tokens |
| `marks` | The ticks and labels' row, below the track | `marksClass` / `marksStyle`; ticks and labels by the `slider-mark-*` tokens |
| `bubble` | Each value bubble | `bubbleClass` / `bubbleStyle` |

## Examples

TSX:

```tsx
import { signal, Text, View } from "nsh";
import { Slider } from "nsh-longbridge";

const volume = signal(50);
const price = signal<[number, number]>([20, 80]);

<Slider value={volume()} onChange={({ value }) => volume.set(value as number)} max={100} step={1} accessibilityLabel="Volume" />

// A range: two thumbs.
<View class="gap-2">
  <View class="flex-row justify-between">
    <Text class="text-sm font-medium">Price</Text>
    <Text class="text-sm text-muted-foreground tabular-nums">{`$${price()[0]} – $${price()[1]}`}</Text>
  </View>
  <Slider
    value={price()}
    onChange={({ value }) => price.set(value as [number, number])}
    step={5}
    startAccessibilityLabel="Minimum price"
    accessibilityLabel="Maximum price"
  />
</View>

// A price filter: how the results spread, the range's bars in its color.
<Slider
  min={0}
  max={1000}
  step={10}
  histogram={counts}            // e.g. 40 buckets of 25 each
  value={price()}
  onChange={({ value }) => price.set(value as [number, number])}
  startAccessibilityLabel="Minimum price"
  accessibilityLabel="Maximum price"
/>

// Marks with labels; the step makes the thumb stop on them.
<Slider step={25} marks={[{ value: 0, label: "0" }, 25, { value: 50, label: "50" }, 75, { value: 100, label: "100" }]} accessibilityLabel="Volume" />

// The value in a bubble while the user is on the thumb.
<Slider bubble="auto" formatValue={(v) => `${v}%`} defaultValue={80} accessibilityLabel="Opacity" />

// Uncontrolled, vertical, applied when released.
<Slider axis="vertical" defaultValue={30} onChangeEnd={({ value }) => save(value as number)} accessibilityLabel="Brightness" />

<Slider disabled value={40} accessibilityLabel="Locked" />
```

Paired Min / Max fields (the gallery's recipe): two [Input](input.md)s below a range slider, synced both ways. The
slider sets both fields' text as it moves; a field's text sets its end of the slider while it is a number within the
bounds (on the step's grid or not), and on Return or when the field is left it is held to the bounds and to the other
end (the minimum never past the maximum) and written back as the value.

```tsx
const range = signal<[number, number]>([200, 750]);
const minText = signal("200");
const maxText = signal("750");
const setRange = (v: [number, number]) => { range.set(v); minText.set(String(v[0])); maxText.set(String(v[1])); };
// Typing: follow while it is a number in reach; Return or leaving: hold it and write it back.
const typed = (end: 0 | 1, text: string, commit: boolean) => {
  const n = Number(text.replace(/[^\d.]/g, ""));
  const [lo, hi] = range();
  if (text.trim() === "" || !Number.isFinite(n)) { if (commit) setRange([lo, hi]); return; }
  const next: [number, number] = end === 0 ? [Math.min(Math.max(n, 0), hi), hi] : [lo, Math.max(Math.min(n, 1000), lo)];
  if (commit) setRange(next); else range.set(next);
};

<Slider min={0} max={1000} step={10} histogram={counts} value={range()} onChange={({ value }) => setRange(value as [number, number])} … />
<View class="flex-row gap-3">
  <Input value={minText()} onChange={({ value }) => { minText.set(value); typed(0, value, false); }}
         onSubmit={({ value }) => typed(0, value, true)} onBlur={() => typed(0, minText(), true)} keyboardType="numeric" accessibilityLabel="Minimum price" />
  <Input value={maxText()} … accessibilityLabel="Maximum price" />
</View>
```

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{SliderBubble, SliderFormat, SliderMark, SliderValue, slider};

let volume = signal(50.0);

slider()
    .value(move || Some(SliderValue::Single(volume.get())))
    .on_change(move |value: &SliderValue| volume.set(value.end()))
    .max(100.0)
    .step(25.0)
    .marks(vec![SliderMark::new(0.0).label("0"), 25.0.into(), SliderMark::new(50.0).label("50")])
    .bubble(SliderBubble::Auto)
    .format_value(Some(SliderFormat::new(|v| format!("{v}%").into())))
    .accessibility_label("Volume")
```

`SliderValue` and `SliderScale` are `nsh/base`'s types, re-exported (the generated TypeScript declares `SliderValue`
too). `nsh/base` exports a `Slider` as well; an app using both renames one.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `slider-thickness`, `slider-vertical-min-height`, `slider-track-thickness`, `slider-track`, `slider-range`, `slider-thumb-size`, `slider-thumb`, `slider-thumb-border`, `slider-thumb-shadow`, `slider-thumb-ring`, `slider-thumb-ring-width`, `slider-histogram-height`, `slider-histogram-gap`, `slider-histogram-min-bar`, `slider-histogram-radius`, `slider-histogram-bar`, `slider-histogram-bar-active`, `slider-mark`, `slider-mark-active`, `slider-mark-size`, `slider-mark-gap`, `slider-mark-label`, `slider-mark-font-size`, `slider-bubble`, `slider-bubble-foreground`, `slider-bubble-border`, `slider-bubble-border-width`, `slider-bubble-shadow`, `slider-bubble-font-size`, `slider-bubble-radius`, `slider-bubble-padding-x`, `slider-bubble-padding-y`, `slider-bubble-offset`, `slider-bubble-animate`.

## Full spec

[docs/components/slider.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/slider.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
