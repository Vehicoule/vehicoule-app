<!-- Generated from docs/components/skeleton.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Skeleton

## Usage

- Placeholders for lists, cards, avatars and text on first load, so the layout does not jump.
- Search terms: skeleton, loading placeholder, shimmer placeholder.

## When not to use

- A button or a small area is waiting: use `Spinner` (a button's own `loading` already has one).
- The shape of the content is unknown, or loading is fast (< 300 ms): show nothing, or a `Spinner`; a skeleton far from
  the real shape makes the layout jump more, not less.
- Text that says what is loading ("Thinking…", "Generating…"): use `Shimmer`. A pulsing block says "loading" without
  drawing the eye; shimmering words say what the wait is for.

## API

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `class` / `style` | `class` / `style` | | | The root, which is the block; size and `rounded-full` go here |

No events, no children, no parts.

## Examples

```tsx
import { Skeleton } from "nsh-longbridge";

<View class="flex-row items-center gap-4" accessibilityLabel="Loading profile" accessibilityState={{ busy: true }}>
  <Skeleton class="size-12 rounded-full" />
  <View class="gap-2">
    <Skeleton class="h-4 w-[250px]" />
    <Skeleton class="h-4 w-[200px]" />
  </View>
</View>
```

```rust
use nsh_longbridge::skeleton;

view().flex_row().items_center().gap_4()
    .child(skeleton().size_12().rounded_full())
    .child(
        view().gap_2()
            .child(skeleton().h_4().w(px(250.0)))
            .child(skeleton().h_4().w(px(200.0))),
    )
```

In Rust `skeleton()` implements `Styled`: size and corners chain on it and win over the default corners, as TSX's
`class` does.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `skeleton`, `skeleton-radius`, `skeleton-animate`.

## Full spec

[docs/components/skeleton.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/skeleton.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
