<!-- Generated from docs/components/spinner.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Spinner

## Usage

- A small area, a row or a panel is loading or submitting.
- Search terms: spinner, loading indicator, activity indicator, loader.

## When not to use

- A button is submitting: use `Button`'s `loading` (it uses this spinner and also blocks presses).
- First load of a block whose shape is known: use `Skeleton`.
- The progress is known (a percentage): use a progress bar (`nsh/base`'s `Progress`; this library's `Progress` comes
  later), not a spinner.

## API

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `size` | `size` | `Size`: `"xs"` \| `"sm"` \| `"md"` \| `"lg"` | From context, else `"md"` | The icon's edge; see below |
| `accessibilityLabel` | `accessibility_label` | `string` | `"Loading"` (translated with `setTranslator` in TSX, `labels::set_translator` in Rust) | Screen reader label |
| `class` / `style` | `class` / `style` | | | The root, which is the arc's canvas; `class="size-8"` goes beyond the four sizes |

No events, no children, no parts.

## Examples

```tsx
import { Spinner, Button } from "nsh-longbridge";

<View class="flex-row items-center gap-2">
  <Spinner size="sm" />
  <Text class="text-sm text-muted-foreground">Syncing…</Text>
</View>

<Spinner class="size-8 text-primary" accessibilityLabel="Loading orders" />
```

```rust
use nsh_longbridge::{spinner, Size};

view().flex_row().items_center().gap_2()
    .child(spinner().size(Size::Sm))
    .child(text("Syncing…").app_class(Some("text-sm text-muted-foreground".into())))

spinner().app_class(Some("size-8 text-primary".into())).accessibility_label("Loading orders")
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `spinner-animate`.

## Full spec

[docs/components/spinner.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/spinner.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
