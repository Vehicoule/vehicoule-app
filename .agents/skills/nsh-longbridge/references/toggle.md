<!-- Generated from docs/components/toggle.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Toggle

## Usage

- A formatting or view option that stays on until pressed again: bold, italic, underline; show grid; word wrap; a
  favorite or a pin in a toolbar.
- Search terms: toggle, toggle button, pressed button, on/off button, toolbar toggle, icon toggle, star, bookmark.

## When not to use

| Need | Use instead |
|---|---|
| A setting on or off that reads as a setting (a row in a settings page) | [Switch](switch.md) |
| An option a form submits, with a label beside a box | [Checkbox](checkbox.md) |
| One of a few options, or several, as a row of buttons | [ToggleGroup](toggle-group.md) |
| An action (it does something, it holds no state) | [Button](button.md) |
| Switching the views of a page | [Tabs](tabs.md) |

## API

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `pressed` | `pressed` | `boolean` / `Prop<bool>` | `false` | On or off (controlled) |
| `variant` | `variant` | `"default"` \| `"outline"` (`ToggleVariant`) | `"default"` | See Variants |
| `size` | `size` | `Size` | `"md"` | Height, type, icon and padding together |
| `disabled` | `disabled` | `boolean` | `false` | No presses, no hover or press feedback, at `opacity-disabled` |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What it turns on, when its content has no text (an icon alone): required then |
| `hitSlop` | `hit_slop` | `EdgeInsets` | automatic (Pointer and touch) | Given: used as is |
| `children` | `.child(..)` | string, elements | — | The content: an icon (the app's, or the library's `Icon`), a word, or both; each string in a `label` part, an icon as it is |
| `class` / `style` | `class` / `style` | | | The root, merged last |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The `label` parts |

Controlled only, as `nsh/base`'s and the library's other on/off controls (`Checkbox`, `Switch`): no `defaultPressed`.
`nsh/base`'s `pressedStyle` is not exposed (the pressed colors are tokens), nor `onPressDown` / `onPressUp` (the
library draws the press feedback).

### Events

| TSX | Rust | When |
|---|---|---|
| `onChange({ pressed })` | `ToggleEvent::Change(bool)` (`#[args(pressed)]`); `.on_change(\|pressed: &bool\| ..)` | Pressed: the value it asks for |
| `onPress(e)` | `ToggleEvent::Press(PressEvent)`; `.on_press(move \|e: &PressEvent\| ..)` | Pressed, after each `onChange`, with [Button](button.md)'s `PressEvent` (`clickCount`, `pointerType`: `null` from the keyboard, ...). For what a press does besides the value (a toolbar's toggle pressed again) |
| `onFocus` / `onBlur` | `ToggleEvent::Focus` / `Blur`; `.on_focus(..)` / `.on_blur(..)` | It took the keyboard focus (Tab, or an arrow in its group or toolbar) / lost it |

`onPress`, `onFocus` and `onBlur` are heard on the root, as Button's (button.md, NSH gaps G4). A
`ToggleGroupItem` reports none of them: its group reports the value. A toggle's state is `pressed`, so it has no
`selected`, `expanded` or `role` prop (`nsh/base`'s `Toggle` is a toggle button for screen readers).

### Parts

| Part | What | Customize with |
|---|---|---|
| root | `nsh/base`'s `Toggle`: a row, centered, `gap` by `size` | `class` / `style` |
| `label` | A text wrapping each string child | `labelClass` / `labelStyle` |

## Examples

TSX:

```tsx
import { signal } from "nsh";
import { Icon } from "nsh-icon";
import { Bold, Bookmark, Italic, Underline } from "nsh-icon-lucide";
import { Toggle } from "nsh-longbridge";

const bold = signal(false);

<Toggle pressed={bold()} onChange={({ pressed }) => bold.set(pressed)} accessibilityLabel="Toggle bold">
  <Icon icon={Bold} size={16} />
</Toggle>

<Toggle variant="outline" size="sm" pressed={italic()} onChange={({ pressed }) => italic.set(pressed)} accessibilityLabel="Toggle italic">
  <Icon icon={Italic} size={14} />
</Toggle>

// With text
<Toggle pressed={saved()} onChange={({ pressed }) => saved.set(pressed)}>
  <Icon icon={Bookmark} size={16} />
  Bookmark
</Toggle>

<Toggle disabled accessibilityLabel="Toggle underline">
  <Icon icon={Underline} size={16} />
</Toggle>
```

With NSH 0.7.0, write a string child inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, ToggleVariant, toggle};

let bold = signal(false);

toggle()
    .child(bold_icon()) // the app's icon element, 14 at `sm`
    .variant(ToggleVariant::Outline)
    .size(Size::Sm)
    .pressed(move || bold.get())
    .on_change(move |pressed: &bool| bold.set(*pressed))
    .accessibility_label("Toggle bold")
```

`nsh/base` exports a `Toggle` too; an app using both renames one (`import { Toggle as BaseToggle } from "nsh/base"`).

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `toggle-radius`, `toggle-height-xs`, `toggle-height-sm`, `toggle-height-md`, `toggle-height-lg`, `toggle-padding-x-xs`, `toggle-padding-x-sm`, `toggle-padding-x-md`, `toggle-padding-x-lg`, `toggle-foreground`, `toggle-hover`, `toggle-hover-foreground`, `toggle-pressed`, `toggle-pressed-foreground`, `toggle-outline-border`, `toggle-outline-hover`, `toggle-outline-hover-foreground`, `toggle-outline-shadow`, `toggle-border-focus`, `toggle-ring`, `toggle-border-invalid`, `toggle-ring-invalid`.

## Full spec

[docs/components/toggle.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/toggle.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
