<!-- Generated from docs/components/kbd.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Kbd

## Usage

- Shortcuts in menu items, buttons (`Button`: it takes the button's colors) and tooltips (`Tooltip`); a key mentioned in
  help text.
- Search terms: kbd, keyboard shortcut, hotkey, key hint.

## When not to use

- A read-only status mark: use `Badge`.
- Monospaced code that is not a key: the app's own `text` (`font-mono`), not `Kbd`.
- Keys of an on-screen keyboard are buttons: use `Button`.

## API

### `Kbd`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `children` | `.child(..)` | Text or an icon | | The key's name; may be a library icon (`⌘`, arrow keys) |
| `class` / `style` | `class` / `style` | | | The root, which is the cap |

### `KbdGroup`

Lays several `Kbd`s out in a row (`Ctrl` `+` `B`), `kbd-group-gap` apart.

| TSX | Rust | Type | Description |
|---|---|---|---|
| `children` | `.child(..)` | `Kbd`, text | Words between keys (`+`, `then`) are the app's own `text` |
| `class` / `style` | `class` / `style` | | The root |

Neither has events or other parts (the cap is the root and the text is the children; no `textClass`).

## Examples

```tsx
import { keymap } from "nsh";
import { Kbd, KbdGroup } from "nsh-longbridge";

<KbdGroup>
  <Kbd>{keymap.label("mod")}</Kbd>
  <Kbd>K</Kbd>
</KbdGroup>

<KbdGroup>
  <Kbd>Ctrl</Kbd>
  <Text class="text-xs text-muted-foreground">+</Text>
  <Kbd>B</Kbd>
</KbdGroup>

<Button tooltip={<Tooltip>Save <Kbd>{keymap.label("mod+s")}</Kbd></Tooltip>}>Save</Button>
```

Each child of a cap sits in a text that takes the cap's text styles. With NSH 0.7.0, write a string child inside
`<Text>` for now (`Button`'s G0).

```rust
use nsh_core::element::key_label;
use nsh_longbridge::{kbd, kbd_group};

kbd_group()
    .child(kbd().child(key_label("mod")))
    .child(kbd().child("K"))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `kbd`, `kbd-foreground`, `kbd-tooltip`, `kbd-tooltip-foreground`, `kbd-button-opacity`, `kbd-radius`, `kbd-tooltip-radius`, `kbd-height`, `kbd-padding-x`, `kbd-font-size`, `kbd-group-gap`.

## Full spec

[docs/components/kbd.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/kbd.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
