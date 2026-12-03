<!-- Generated from docs/components/progress.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Progress

## Usage

- A task with a known extent: an upload, a download, an import, the steps of a setup, a quota used.
- With an unknown extent (connecting, preparing), the indeterminate form.
- Search terms: progress, progress bar, loading bar, upload progress, meter, quota bar.

## When not to use

| Need | Use instead |
|---|---|
| A short wait of unknown length in a control or a small place | [Spinner](spinner.md); a button's own wait is `Button`'s `loading` |
| Content still loading, in its shape | [Skeleton](skeleton.md) |
| A value the user sets | `Slider` |
| A level in a range that is not progress (disk use, a score) | Still `Progress` for a simple bar (screen readers say a percentage); a gauge of the app's own for more |
| Steps with their names | A stepper of the app's own; `Progress` shows only how far |

## API

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `number` | `0` | How far, from 0 to 100 (clamped) |
| `indeterminate` | `indeterminate` | `boolean` | `false` | The extent is unknown: the moving segment, no value for screen readers |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What is in progress ("Uploading report.pdf"), when the children do not say it |
| `trackClass` / `trackStyle` | `track_class` / `track_style` | | — | The track: height (`h-1`), radius, fill; after its look |
| `indicatorClass` / `indicatorStyle` | `indicator_class` / `indicator_style` | | — | The indicator: its fill (`bg-success`); after its look |
| `class` / `style` | `class` / `style` | | — | The root: width (`w-[60%]`), margins; merged last |
| `children` | `.child(..)` | string, elements | — | Under the track: a label, the value as text; screen readers read them as the name |

No events: the app owns the value. No `size` and no variants: one 8-point bar, its height a token or `trackClass`.
Coming from a web progress bar whose root is its track: `<Progress value={33} className="w-[60%]" />` is the same
here; a class that styles the track (`h-1`) is `trackClass="h-1"` here, and `w-[60%]` is `class`.

### Parts

| Part | What | Customize with |
|---|---|---|
| root | A column: the track, then the children | `class` / `style` |
| track | The bar's background, clipping the indicator | `trackClass` / `trackStyle` |
| indicator | The filled share, or the moving segment | `indicatorClass` / `indicatorStyle` |

## Examples

TSX:

```tsx
import { signal, Text } from "nsh";
import { Progress } from "nsh-longbridge";

const uploaded = signal(13);

<Progress value={uploaded()} class="w-[60%]" accessibilityLabel="Uploading report.pdf" />

// With its value under it: read as the name.
<Progress value={66}>
  <Text class="text-sm text-muted-foreground">66% · 2 of 3 files</Text>
</Progress>

// Unknown extent.
<Progress indeterminate accessibilityLabel="Connecting" />

// Thinner, another color.
<Progress value={90} trackClass="h-1" indicatorClass="bg-destructive" accessibilityLabel="Storage used" />
```

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::progress;

let uploaded = signal(13.0_f32);

progress()
    .value(move || uploaded.get())
    .accessibility_label("Uploading report.pdf")

progress().indeterminate(true).accessibility_label("Connecting")
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `progress`, `progress-indicator`, `progress-height`, `progress-radius`, `progress-gap`, `progress-indeterminate-width`, `progress-indeterminate-duration`, `progress-animate`.

## Full spec

[docs/components/progress.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/progress.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
