<!-- Generated from docs/components/separator.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Separator

## Usage

- Between sections of a card, panel or form (horizontal); between the items of a toolbar or a row of text links
  (vertical).
- Search terms: separator, divider, hr, rule.

## When not to use

- In a menu, use the separator item of P2's `DropdownMenu` (`nsh/base`'s `MenuSeparator`); in a toolbar, `nsh/base`'s
  `ToolbarSeparator`. Those mean something to screen readers and keyboard movement.
- To give a block an edge, use that block's `class` (`border-b`) rather than a `Separator` under it.
- A labelled divider ("line · or · line"): this library has none; put a `text` between two
  `Separator`s.

## API

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `orientation` | `orientation` | `"horizontal"` \| `"vertical"` (`nsh_core::geometry::Axis`) | `"horizontal"` | Direction |
| `class` / `style` | `class` / `style` | | | The root, which is the line itself |

No events, no children, no parts (`*Class` / `*Style`).

## Examples

```tsx
import { Separator } from "nsh-longbridge";

<View class="gap-4">
  <Text>Primitives</Text>
  <Separator />
  <View class="flex-row h-5 items-center gap-4">
    <Text>Blog</Text>
    <Separator orientation="vertical" />
    <Text>Docs</Text>
  </View>
</View>
```

```rust
use nsh_core::geometry::Axis;
use nsh_longbridge::separator;

view().gap_4()
    .child(text("Primitives"))
    .child(separator())
    .child(
        view().flex_row().h_5().items_center().gap_4()
            .child(text("Blog"))
            .child(separator().orientation(Axis::Vertical))
            .child(text("Docs")),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `separator`, `separator-thickness`.

## Full spec

[docs/components/separator.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/separator.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
