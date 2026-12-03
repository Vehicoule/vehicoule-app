<!-- Generated from docs/components/input-group.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Input Group

## Usage

- A search field: a leading search icon, a trailing clear button and a key hint (`⌘K`).
- A password with a button that shows it.
- A URL or an email with fixed words before or after it (`https://`, `@example.com`), an amount with its currency and
  unit (`$` … `USD`), a price filter with `$` before each bound.
- A field with an action on its edge: Copy, Send, Generate.
- A field checking itself (a user name's availability): a spinner while it checks, a check mark after.
- A message box: a `Textarea` with a toolbar under it (attach, a count of characters, Send) or a header over it.
- A search field inside a frame something else draws (a floating search bar, a panel's header): `variant="unstyled"`
  keeps the addons and their buttons and leaves the frame to it.
- Search terms: input group, input addon, prefix, suffix, adornment, leading icon, trailing icon, inline button,
  password toggle, show password, reveal password, search field, clearable input, input with button.

## When not to use

| Need | Use instead |
|---|---|
| A field alone | [Input](input.md) / [Textarea](textarea.md) |
| A field and a button side by side, each with its own edge | A row (`flex-row gap-2`) of an `Input` and a `Button` |
| A choice from a list with an icon in the field | [Select](select.md) / [Combobox](combobox.md): they draw their own field; one inside a group draws a field in a field |
| A number with steps | `nsh/base`'s `NumberInput` (its own `prefix` / `suffix`) |
| The label, help and error of the field | [Field](field.md) around the group |
| Formatting what is typed (thousands separators, a mask) | The app's own code on `onChange`; an addon only shows fixed words |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `InputGroup` | `<InputGroup>` | `input_group()` | The frame: the field look around its children |
| `InputGroupAddon` | `<InputGroupAddon>` | `input_group_addon()` | Icons, words, key caps, a spinner or buttons at one edge; a press on it (not on a button) focuses the field |
| `InputGroupButton` | `<InputGroupButton>` | `input_group_button()` | A small button sized to the field, in an addon |
| `InputGroupPasswordToggle` | `<InputGroupPasswordToggle>` | `input_group_password_toggle()` | The eye button that shows and hides the group's masked `Input` |

The field is this library's `Input` or `Textarea`, a child of the group.

### `InputGroup` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `size` | `size` | `"xs" \| "sm" \| "md" \| "lg"` / `Size` | `"md"` | The size of the field, its addons, icons and buttons together ([Sizes](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input-group.md#sizes)). The field's own `size` is not read inside a group |
| `variant` | `variant` | `"default" \| "unstyled"` / `InputVariant` | `"default"` | Who draws the frame: `default`, the group (the field look); `unstyled`, what is around it ([Variants](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input-group.md#variants-and-sizes)). As `Input`'s; read when made (the group's parts read it from the group's context, and the frame is drawn or left out once) |
| `class` / `style` | `class` / `style` | | | The frame (the root): width (`max-w-80`), merged last |
| `children` | `.child(..)` | elements | | The field and its addons, in the order they show |

No `invalid`, `disabled` or `readonly`: the field's (or its `Field`'s) say it, and the group follows them. Set them
once, on the `Input`.

### `InputGroupAddon` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `align` | `align` | `"inlineStart" \| "inlineEnd" \| "blockStart" \| "blockEnd"` / `InputGroupAlign` | `"inlineStart"` | Which edge it sits at: before or after the field in its row, or a row over or under it (the group becomes a column) |
| `class` / `style` | `class` / `style` | | | The addon, merged last |
| `children` | `.child(..)` | elements | | Its content: words, an `Icon`, a `Kbd`, a `Spinner`, `InputGroupButton`s. The addon sets the text style its words inherit; its children are not wrapped in a text part, so a button stays the addon's own child (its `first:` / `last:` place) |

Its words and icons are `input-group-addon-foreground` (muted) at the group's text and icon size, `input-group-gap`
apart. It is no control: no Tab stop, no press feedback, read by screen readers as text; a press on it moves the focus
into the field (as a `Label`), except while the field is disabled.

### `InputGroupButton` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `variant` | `variant` | `ButtonVariant` | `"ghost"` | As `Button`'s; `ghost` takes the addon's muted color at rest |
| `iconOnly` | `icon_only` | `boolean` | `false` | A square showing `icon` alone (without `icon`, its element children: an icon of the app's own set, as `Button`'s); give it an `accessibilityLabel` |
| `icon` | `icon` | `IconName` | — | An icon before the content |
| `disabled` | `disabled` | `boolean` | `false` | No presses; also while the field is disabled |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers say (an icon-only button's name) |
| `accessibilityHint` | `accessibility_hint` | `string` | — | What pressing it does |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The text part around each string child (an element child is placed as it is) |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The icon |
| `class` / `style` | `class` / `style` | | | The button, merged last |
| `children` | `.child(..)` | elements | | Its label ("Copy") |

Event: `onPress(e)` (Rust `InputGroupButtonEvent::Press(PressEvent)`, `.on_press(move |_: &_| ..)`), never while
disabled, with [Button](button.md)'s `PressEvent` (`clickCount`, `pointerType`: `null` from the keyboard, ...).

### `InputGroupPasswordToggle` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `shown` | `shown` | `boolean` (Rust `Option<bool>`) | — | Controlled: whether the password shows. Unset, the toggle keeps its own state, hidden at first. Followed when given or taken away later (the toggle holds no text, unlike a field): controlled while given, its own state otherwise |
| `disabled` | `disabled` | `boolean` | `false` | No presses; also while the field is disabled |
| `accessibilityLabel` | `accessibility_label` | `string` | "Show password" (`show-password`, translatable) | What screen readers say |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The eye |
| `class` / `style` | `class` / `style` | | | The button, merged last |

Event: `onChange({ shown })` (Rust `InputGroupPasswordToggleEvent::Change(bool)`): the state a press asks for, before
anything changes; an uncontrolled toggle then shows it, a controlled one waits for the app's `shown`.

While shown, the group's `Input` with `masked` shows its text: the toggle overrides `masked` through the group, so the
app keeps `masked` as it is. When the toggle goes away, the password is hidden again.

## Examples

TSX:

```tsx
import { keymap, signal } from "nsh";
import {
  Icon, Input, InputGroup, InputGroupAddon, InputGroupButton, InputGroupPasswordToggle, Kbd, Spinner, Textarea,
} from "nsh-longbridge";

// A password with its eye
<InputGroup>
  <Input masked autoComplete="password" accessibilityLabel="Password" />
  <InputGroupAddon align="inlineEnd">
    <InputGroupPasswordToggle />
  </InputGroupAddon>
</InputGroup>

// A search: icon, clear button while it has text, key hint
const query = signal("");
<InputGroup>
  <InputGroupAddon>
    <Icon name="search" />
  </InputGroupAddon>
  <Input value={query()} onChange={({ value }) => query.set(value)} placeholder="Search" accessibilityLabel="Search" />
  <InputGroupAddon align="inlineEnd">
    {query() ? <InputGroupButton iconOnly icon="x" accessibilityLabel="Clear" onPress={() => query.set("")} /> : null}
    <Kbd>{keymap.label("mod+k")}</Kbd>
  </InputGroupAddon>
</InputGroup>

// Words before and after
<InputGroup>
  <InputGroupAddon>https://</InputGroupAddon>
  <Input placeholder="example.com" keyboardType="url" accessibilityLabel="Website address" />
</InputGroup>
<InputGroup>
  <InputGroupAddon>$</InputGroupAddon>
  <Input placeholder="0.00" keyboardType="decimal-pad" accessibilityLabel="Amount in US dollars" />
  <InputGroupAddon align="inlineEnd">USD</InputGroupAddon>
</InputGroup>

// An action, a check in progress
<InputGroup>
  <Input readonly value={apiKey} accessibilityLabel="API key" />
  <InputGroupAddon align="inlineEnd">
    <InputGroupButton icon="copy" onPress={copy}>Copy</InputGroupButton>
  </InputGroupAddon>
</InputGroup>
<InputGroup>
  <Input value={name()} onChange={check} accessibilityLabel="User name" />
  <InputGroupAddon align="inlineEnd">{checking() ? <Spinner /> : <Icon name="check" />}</InputGroupAddon>
</InputGroup>

// A message box with a toolbar
<InputGroup>
  <Textarea placeholder="Write a message" accessibilityLabel="Message" />
  <InputGroupAddon align="blockEnd">
    <Text class="flex-1">{count()} / 280</Text>
    <InputGroupButton variant="default" iconOnly icon="arrow-right" accessibilityLabel="Send" />
  </InputGroupAddon>
</InputGroup>
```

With NSH 0.7.0, a string child of a Rust component is written inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)):
`<InputGroupAddon><Text>https://</Text></InputGroupAddon>`.

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    InputGroupAlign, IconName, input, input_group, input_group_addon, input_group_password_toggle,
};

input_group()
    .child(input().masked(true).accessibility_label("Password"))
    .child(
        input_group_addon()
            .align(InputGroupAlign::InlineEnd)
            .child(input_group_password_toggle()),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `input-group-addon-foreground`, `input-group-gap`.

## Full spec

[docs/components/input-group.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input-group.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
