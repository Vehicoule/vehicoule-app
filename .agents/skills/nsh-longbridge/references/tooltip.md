<!-- Generated from docs/components/tooltip.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Tooltip

## Usage

- The name of an icon button ("Refresh"), the full text of a truncated label, a control's shortcut (with `Kbd`).
- Search terms: tooltip, hint, hover hint.

## When not to use

- **Information the user must see**: tooltips hardly ever show on touch screens (see "Pointer and touch"), and screen
  readers may not read them. Write it in the interface, or use `Popover` for "tap to see more".
- Content with something pressable (a link, a button): a tooltip takes no pointer events, so it cannot be pressed. Use
  `Popover` or the later `HoverCard`.
- Several paragraphs, images, preview cards: the later `HoverCard`.
- Form validation errors: under the field (P3's Field), not in a tooltip.
- As the accessible name: an icon button's name goes in its own `accessibilityLabel`; the tooltip is for sighted users.

## API

### Attaching

```tsx
<Button variant="ghost" size="sm" iconOnly icon="plus" accessibilityLabel="Add" tooltip={<Tooltip>Add</Tooltip>} />
```

```rust
view()
    .tooltip(tooltip().child("Add"))
    .child(
        button().variant(ButtonVariant::Ghost).size(Size::Sm).icon_only(true).icon(IconName::Plus)
            .accessibility_label("Add"),
    )
```

In TSX `tooltip` is a host prop every component and every `View` has (`ComponentHostProps`). In Rust it is
`Interactive::tooltip`, and the library's `TooltipElement` implements `IntoTooltip` (see "Implementation"); a Rust
component's element (`button()`) is not `Interactive` in NSH 0.7.0, so a Rust app attaches the tooltip to a `view()`
around the component (see "NSH gaps" 6).

**Attach it to the focusable layer**: the tooltip follows the focus being on the element or inside it. On a `View`
around a button that works; on the icon **inside** a button it does not show when the button gets the keyboard focus
(the focus is outside the icon).

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `children` | `.child(..)` | Text, `Kbd`, elements | | What it says; each child sits in a `label` part |
| `placement` | `placement` | `"top"` \| `"bottom"` \| `"left"` \| `"right"` (`nsh_core::overlay::Placement`) | `"top"` | The side it goes on; flipped when it does not fit |
| `align` | `align` | `"start"` \| `"center"` \| `"end"` (`Align`) | `"center"` | Alignment along that side; `start` / `end` follow the layout direction (reversed in RTL) |
| `delay` | `delay` | `number` (ms) | `tooltip-delay` (500) | How long the pointer rests before it shows; `0` at once; `Infinity`: neither the pointer nor the focus shows it, only the app's `open`. The keyboard focus always shows it at once regardless (except with `Infinity`) |
| `open` | `open` | `boolean` | Uncontrolled | Controlled: the app owns it and changes it in `onOpenChange` |
| `defaultOpen` | `default_open` | `boolean` | `false` | Shown at first while uncontrolled |
| `disabled` | `disabled` | `boolean` | `false` | No tooltip and no `onOpenChange` |
| `class` / `style` | `class` / `style` | | | The bubble (the root) |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The text made from string children |

`offset` (distance from the element) and `margin` (distance from the screen's edges) are not props: they are the
`tooltip-offset` token and `nsh/base`'s default of 4. They should be the same across an
app; change the token.

`startingClass` / `endingClass` are not exposed: the entrance and exit are this library's look (see "Motion"). To turn
the motion off, set `tooltip-animate: 0` in a scope (see "Tokens").

### Events

| TSX | Rust (`TooltipEvent`) | Payload | When |
|---|---|---|---|
| `onOpenChange` | `OpenChange(open, reason)` | `{ open: boolean, reason: "hover" \| "focus" }` (the type is `nsh/base`'s `OpenChangeReason`, which names every popup's reasons; a tooltip reports these two) | The user asks to open or close: the pointer rested long enough, left or pressed (`"hover"`); the keyboard focus came or went (`"focus"`). Escape is not reported: it does not hide a tooltip (Decisions 6). The app changing `open` itself is not reported |
| `onOpen` | `Open` | | It is shown |
| `onClose` | `Close` | | It is entirely gone (after its exit), whoever closed it |

All are `nsh/base` `Tooltip`'s events, passed through.

### Parts

| Part | Props | What it is |
|---|---|---|
| Bubble | `class` / `style` | The root: fill, edge, shadow, corners, padding |
| Label | `labelClass` / `labelStyle` | The `text` each child is wrapped in (as `Button`'s, its NSH gap G1): a string child's text takes these; an element child sits in it unchanged |

No arrow part (decided in review; see "Decisions" 1).

## Examples

```tsx
import { keymap } from "nsh";
import { Button, Icon, Kbd, Tooltip } from "nsh-longbridge";

// An icon button
<Button variant="ghost" size="sm" accessibilityLabel="Add to favorites" tooltip={<Tooltip>Add to favorites</Tooltip>}>
  <Icon name="plus" />
</Button>

// With a shortcut, below the trigger
<Button
  variant="outline"
  tooltip={
    <Tooltip placement="bottom">
      Save <Kbd>{keymap.label("mod+s")}</Kbd>
    </Tooltip>
  }
>
  Save
</Button>

// The full text of a truncated label, at once
<Text class="truncate" tooltip={<Tooltip delay={0}>{fullName}</Tooltip>}>{fullName}</Text>

// Controlled
const [open, setOpen] = useState(false);
<View tooltip={<Tooltip open={open} onOpenChange={(e) => setOpen(e.open)}>Synced 2 min ago</Tooltip>}>…</View>
```

```rust
use nsh_core::{element::key_label, overlay::Placement};
use nsh_longbridge::{button, kbd, tooltip, ButtonVariant, TooltipEvent};

// A Rust component takes no `tooltip`: a view around it does (gap 6).
view()
    .tooltip(
        tooltip().placement(Placement::Bottom)
            .child("Save")
            .child(kbd().child(key_label("mod+s"))),
    )
    .child(button().variant(ButtonVariant::Outline).child("Save"))

let open = signal(false);
view().tooltip(
    tooltip().open(move || Some(open.get()))
        .on_open_change(move |e: &TooltipEvent| {
            if let TooltipEvent::OpenChange(next, _reason) = e {
                open.set(*next);
            }
        })
        .child("Synced 2 min ago"),
)
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `tooltip`, `tooltip-foreground`, `tooltip-border`, `tooltip-border-width`, `tooltip-shadow`, `tooltip-radius`, `tooltip-padding-x`, `tooltip-padding-y`, `tooltip-font-size`, `tooltip-max-width`, `tooltip-offset`, `tooltip-delay`, `tooltip-animate`.

## Full spec

[docs/components/tooltip.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/tooltip.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
