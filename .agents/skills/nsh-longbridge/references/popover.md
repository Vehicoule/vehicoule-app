<!-- Generated from docs/components/popover.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Popover

## Usage

- A small form or a few settings next to a button (dimensions, a filter, a share panel), a date picker's calendar
  of the app's own, a "more about this" panel that must work on touch screens.
- Search terms: popover, popup panel, flyout, dropdown panel.

## When not to use

| Need | Use instead |
|---|---|
| A hint on hover, no interaction | `Tooltip` |
| A list of actions or options | `DropdownMenu`, `Select`: their keys, typeahead and roles |
| Something that must be answered before going on | `Dialog`, `AlertDialog` |
| A preview shown while the pointer rests on a link | `nsh/base`'s `HoverCard` (this library's `HoverCard` later) |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `Popover` | `<Popover>` | `popover()` | The root: trigger, popup, state; children are the content |
| `PopoverHeader` | `<PopoverHeader>` | `popover_header()` | A column for a title and a description |
| `PopoverTitle` | `<PopoverTitle>` | `popover_title()` | The panel's title (`font-medium`) |
| `PopoverDescription` | `<PopoverDescription>` | `popover_description()` | Muted text under the title |

`nsh/base` exports a `Popover` too (`nsh_base::popover()`); an app using both renames one.

### `Popover` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `trigger` | `trigger` | element (slot) | — | What opens it and what it is placed against |
| `open` | `open` | `boolean?` | uncontrolled | Controlled open state |
| `defaultOpen` | `default_open` | `boolean` | `false` | Open at first, while `open` is not set |
| `placement` | `placement` | `"top"` \| `"bottom"` \| `"left"` \| `"right"` (`Placement`) | `"bottom"` | The side of the trigger (the side); flipped when only the other side has room |
| `align` | `align` | `"start"` \| `"center"` \| `"end"` (`Align`) | `"center"` | Alignment along that side; start / end follow the layout direction |
| `closeOnEscape` | `close_on_escape` | `boolean` | `true` | Escape and back close it; `onCancel` hears them either way |
| `closeOnPressOutside` | `close_on_press_outside` | `boolean` | `true` | A press outside closes it; `onCancel` hears it either way |
| `class` / `style` | `class` / `style` | | | The panel (the popup's box), merged after its own look (see "Implementation") |
| `children` | `.child(..)` | elements | — | The content, made on each opening |

`offset` and `margin` are not props: they are the `popover-offset` (4) and `popover-margin`
(4) tokens, the same across an app (as `Tooltip`'s). `popupStartingClass` / `popupEndingClass` are not exposed: the
motion is the library's look (`popover-animate: 0` turns it off).

### Events

All are `nsh/base`'s, passed on: `onOpenChange({ open, reason })` (`"triggerPress"`, `"pressOutside"`, `"cancel"`),
`onOpen`, `onClose`, `onCancel`, `onPosition({ placement, bounds, available })`. Rust: `PopoverEvent` with
`OpenChange(bool, OpenChangeReason)`, `Open`, `Close`, `Cancel`, `Position(Placement, Bounds<Points>,
Size<Points>)`. And the library's `onCloseAutoFocus` (`CloseAutoFocus`, no payload): the keyboard focus in the
popover goes back as it closes (Escape or back, a choice in it, the app closing it; not a press outside), to the
trigger unless a ref's `focus()` here moves it elsewhere; desktops only, where `nsh/base` gives the focus back. The
rules are [DropdownMenu](dropdown-menu.md)'s "Where the focus goes as it closes". Each request is reported once,
before the state changes (a library `Button` trigger's press too, and a second request before a controlling app
answers is not reported again), as `Dialog`'s.

### Parts

`PopoverHeader`, `PopoverTitle` and `PopoverDescription` take `children`, `class` and `style`; string children are
wrapped in a text that takes their styles. The popup is styled by `Popover`'s `class` / `style`.

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Button, Input, type InputRef, Label, Popover, PopoverDescription, PopoverHeader, PopoverTitle } from "nsh-longbridge";

const width = signal<InputRef>(); // read by the Label above it: kept in a signal
const open = signal(false);

<Popover trigger={<Button variant="outline">Open popover</Button>}>
  <View class="gap-4">
    <PopoverHeader>
      <PopoverTitle>Dimensions</PopoverTitle>
      <PopoverDescription>Set the dimensions for the layer.</PopoverDescription>
    </PopoverHeader>
    <View class="flex-row items-center gap-4">
      <Label htmlFor={width()}>Width</Label>
      <Input ref={width} size="sm" value="100%" />
    </View>
  </View>
</Popover>

// Above the trigger, aligned to its start, controlled.
<Popover
  placement="top"
  align="start"
  open={open()}
  onOpenChange={({ open: next }) => open.set(next)}
  trigger={<Button variant="ghost" iconOnly icon="plus" accessibilityLabel="Add" />}
>
  …
</Popover>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::{overlay::Placement, prelude::*};
use nsh_longbridge::{ButtonVariant, button, popover, popover_description, popover_header, popover_title};

popover()
    .placement(Placement::Bottom)
    .trigger(button().variant(ButtonVariant::Outline).child("Open popover"))
    .child(
        popover_header()
            .child(popover_title().child("Dimensions"))
            .child(popover_description().child("Set the dimensions for the layer.")),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `popover-border`, `popover-radius`, `popover-shadow`, `popover-offset`, `popover-margin`, `popover-animate`, `popover-width`, `popover-padding`, `popover-header-gap`, `popover-description-foreground`.

## Full spec

[docs/components/popover.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/popover.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
