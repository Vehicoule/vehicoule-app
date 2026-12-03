<!-- Generated from docs/components/button.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Button

## Usage

A button runs one action when pressed: submit, save, confirm, cancel, delete, open a menu or a dialog.

Search terms: button, primary button, secondary button, outline button, ghost button, destructive button, link button,
icon button, loading button.

## When not to use

| Need | Use instead |
|---|---|
| Open a URL or an external page | `nsh/base`'s `Link` (the system's link handling; screen readers say "link"). Not a `variant="link"` button |
| Turn a state on or off (bold, mute) | `Toggle` or `Switch` |
| Pick one of a set | `ToggleGroup` or `RadioGroup` |
| A row of icon buttons in a toolbar | Still Button (`variant="ghost" iconOnly`), inside `nsh/base`'s `Toolbar` for arrow-key navigation |
| Say why an action is unavailable | A disabled button takes no focus, so the keyboard never reaches what explains it. A `Tooltip` on it shows under the pointer only ([Tooltip](tooltip.md), "States": no wrapper needed); say it in text beside the button too, or keep it enabled and explain on press |

## API

### Props

| TSX | Rust (field / setter) | Type | Default | Description |
|---|---|---|---|---|
| `variant` | `variant` | `"default"` \| `"secondary"` \| `"outline"` \| `"ghost"` \| `"destructive"` \| `"link"` (`ButtonVariant`) | `"default"` | The look; see Variants |
| `size` | `size` | `"xs"` \| `"sm"` \| `"md"` \| `"lg"` (`Size`) | `"md"` | Height, type, icon and padding together; see Sizes |
| `iconOnly` | `icon_only` | `boolean` | `false` | A square showing only its icon (`icon`, or the spinner while loading); string children are not shown. Without `icon`, its element children are the icon (one of the app's own set), until a spinner takes their place while loading. Its side is the height of its `size`. Needs an `accessibilityLabel` |
| `icon` | `icon` | `IconName` | — | An icon before the content (the library's names: `"plus"`, `"arrow-right"`, …) |
| `iconEnd` | `icon_end` | `IconName` | — | An icon after the content (a menu's `chevron-down`, a next step's `arrow-right`) |
| `loading` | `loading` | `boolean` | `false` | The action is running: a spinner replaces `icon` (or comes first without one), no presses, no hover or press feedback, **not dimmed**, announced as busy |
| `disabled` | `disabled` | `boolean` | `false` | No presses, no hover or press feedback, at `opacity-disabled`; the cursor stays an arrow |
| `invalid` | `invalid` | `boolean` | `false` | The app's checks fail (a form's submit with errors): the outline variant's edge turns `destructive`; the focus ring uses `button-ring-invalid` |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers say when the content is not enough (always for icon-only). Icon-only and loading without one: "Loading" (`labels`) |
| `accessibilityHint` | `accessibility_hint` | `string` | — | What pressing it does, for screen readers |
| `selected` | `selected` | `boolean` | `false` | The chosen one of a set, or one that stays on (the current view's button in a toolbar): drawn as under the pointer, announced as selected. The app owns the value |
| `expanded` | `expanded` | `boolean` | `false` | What it opens is open (a menu or a panel the app shows itself): drawn as under the pointer until it closes; with `hasPopup`, announced as expanded or collapsed. Not needed in a `trigger` slot, whose popup lights its button and announces it |
| `hasPopup` | `has_popup` | `boolean` | `false` | It opens a popup the app shows itself (a menu, a popover): announced as opening one, with `expanded` as whether it is open (`nsh/base`'s `hasPopup`). Not needed in a `trigger` slot, whose popup says both |
| `expandable` | `expandable` | `boolean` | `false` | It shows and hides content in place (a collapsible section's trigger, a "Show more"): announced as expanded or collapsed by `expanded`, without a popup (Radix's `CollapsibleTrigger`). Drawn as at rest either way: its content (a chevron, its words) shows the state |
| `role` | `role` | `AccessibilityRole` | `"button"` | What it is for screen readers when not a button: `"link"` for one that opens a page, `"menuitem"`, `"tab"` |
| `hitSlop` | `hit_slop` | `number` \| `Partial<Edges>` \| `null` (`Option<EdgeInsets>`) | `null`: automatic (Pointer and touch) | How far outside its bounds presses count. Given: used as is |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | `string` / `StyleProp<TextStyle>` | — | The `label` part; see Parts |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | `string` / `StyleProp<ViewStyle>` | — | The `icon` part: `icon`, `iconEnd` and the spinner |
| `class` / `style` | `class` / `style` | | — | The root, merged last, over the component's own |
| `children` | `.child(..)` | string, elements | — | The content: usually its label (a string), or any element (the library's `Icon`, a badge) |

### Events

| TSX | Rust (`ButtonEvent` variant / setter) | Data | Description |
|---|---|---|---|
| `onPress` | `Press(PressEvent)` / `.on_press(move \|e: &PressEvent\| ..)` | `PressEvent` | Pressed (never while `disabled` or `loading`) |
| `onFocus` | `Focus` / `.on_focus(move \|\| ..)` | — | It took the keyboard focus (Tab, or `focus()`) |
| `onBlur` | `Blur` / `.on_blur(move \|\| ..)` | — | It lost the keyboard focus |

`PressEvent` (`foundation::press`, exported at the root; `#[non_exhaustive]`): the fields of NSH's `PressEvent`,
which NSH's elements pass to their `onPress`, and the pointer type, which NSH's does not carry yet (G6). Every press
event of the library passes it (api-design.md, E4).

| Field (TSX / Rust) | Type | |
|---|---|---|
| `position` | `Point` | Where, in the button (its transforms undone); 0, 0 when no pointer made it |
| `pagePosition` / `page_position` | `Point` | Where, in the root view the button is in (the surface or its modal) |
| `modifiers` | `Modifiers` | The modifier keys held when the press began |
| `clickCount` / `click_count` | number (`u32`) | Consecutive clicks at the same place: 1 for a click, 2 for a double click; 0 when no pointer made it (Enter or Space while focused, an assistive technology's activation), as the DOM's `detail` |
| `pointerType` / `pointer_type` | `"mouse"` \| `"pen"` \| `"touch"` \| `null` (`Option<PointerType>`) | The pointer that made it; `null` when none did (`clickCount` 0). See G6 |

A menu the app opens from `onPress` puts the keyboard focus on its first item when `pointerType` is `null` and leaves
it alone otherwise; `clickCount` tells a double click from a click, `modifiers` a Shift-click from a click.
`DialogClose`, `AlertDialogCancel` and `AlertDialogAction` report the same events.

In Rust the listener takes the event: `.on_press(move |e: &PressEvent| ..)`, or `.on_press(move |_: &_| ..)` when it
does not read it (`move |_| ..` does not compile: the closure's argument must be a reference to be general over its
lifetime). An app that glob-imports NSH's prelude as well, which has a `PressEvent` of its own, names this one by
its path or renames it on import (G7).

No `onPressDown` / `onPressUp`: the library draws the press feedback itself. They can be added later under
`nsh/base`'s names.

### Parts

| Part | What | Customize with |
|---|---|---|
| root | `nsh/base`'s `Button`: a row, centered, `gap` by `size` | `class` / `style` |
| `label` | A text wrapping each string child: its text inherits the label's type, weight and color | `labelClass` / `labelStyle` |
| `icon` | `icon` and `iconEnd` (lucide) and the spinner ([Spinner](spinner.md)'s arc), in `currentColor`: the button's text color | `iconClass` / `iconStyle` |

Each string child (or `Text`) gets its own `label`: its text takes the label's text styles
(`labelClass="text-base underline"` works). An element child (the library's `Icon`, a badge) is placed as it is, beside
the labels, `gap` apart and centered on the button, never in a label: a text's line height is its line's on every
platform, so an element in it would sit on that line (see NSH gaps, G1). An icon-only button shows no string children,
and its element children only without `icon`: then they are its icon, centered in the square (an icon of the app's own
set; the library's `Icon` takes the button's icon size and color by itself, another one is sized by the app).

## Examples

TSX:

```tsx
import { Button } from "nsh-longbridge";

<Button onPress={save}>Save</Button>
<Button variant="outline" icon="plus">New file</Button>
<Button variant="secondary" size="sm" iconEnd="chevron-down">Options</Button>
<Button variant="destructive" icon="trash-2" onPress={remove}>Delete</Button>
<Button variant="ghost" iconOnly icon="plus" accessibilityLabel="Add" />
// An icon of the app's own set (`CheckCheck`, one of its components): the element child is the square's icon.
<Button variant="ghost" iconOnly accessibilityLabel="Mark all as read"><CheckCheck size={14} /></Button>
<Button loading={saving()} onPress={save}>Saving…</Button>
<Button variant="link" onPress={showTerms}>Terms of use</Button>

// The current view's button stays lit; the app's own menu takes the focus when the keyboard opened it.
<Button variant="ghost" iconOnly icon="plus" selected={view() === "grid"} accessibilityLabel="Grid" onPress={showGrid} />
<Button variant="outline" iconEnd="chevron-down" hasPopup expanded={open()}
  onPress={(e) => openMenu({ focusFirst: e.pointerType === null })}>Sort</Button>

// Parts: a semibold label, a blue icon.
<Button variant="outline" labelClass="font-semibold" iconClass="text-primary" icon="arrow-right">Next</Button>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{ButtonVariant, IconName, PressEvent, Size, button};

button()
    .variant(ButtonVariant::Outline)
    .size(Size::Sm)
    .icon(IconName::Plus)
    .on_press(move |_: &_| add())
    .child("New file")

button().variant(ButtonVariant::Ghost).icon_only(true).icon(IconName::Plus).accessibility_label("Add")

// A button that opens the app's own menu: lit and announced as expanded while it is open, the focus on the first item
// from the keyboard.
button()
    .variant(ButtonVariant::Outline)
    .icon_end(IconName::ChevronDown)
    .has_popup(true)
    .expanded(move || open.get())
    .on_press(move |e: &PressEvent| open_menu(e.pointer_type.is_none()))
    .child("Sort")
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `button-radius`, `button-height-xs`, `button-height-sm`, `button-height-md`, `button-height-lg`, `button-padding-x-xs`, `button-padding-x-sm`, `button-padding-x-md`, `button-padding-x-lg`, `button-default`, `button-default-foreground`, `button-default-hover`, `button-secondary`, `button-secondary-foreground`, `button-secondary-hover`, `button-outline`, `button-outline-foreground`, `button-outline-border`, `button-outline-hover`, `button-outline-hover-foreground`, `button-outline-shadow`, `button-ghost-foreground`, `button-ghost-hover`, `button-ghost-hover-foreground`, `button-destructive`, `button-destructive-foreground`, `button-destructive-hover`, `button-destructive-ring`, `button-link-foreground`, `button-border-focus`, `button-border-invalid`, `button-ring`, `button-ring-invalid`.

## Full spec

[docs/components/button.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
