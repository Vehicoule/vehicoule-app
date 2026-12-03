<!-- Generated from docs/components/checkbox.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Checkbox

## Usage

A checkbox: accepting terms in a form, an item of a multiple selection, a "select all" row (indeterminate). The value
takes effect when the form is submitted or confirmed.

It is controlled: the app keeps `checked` and sets it from `onChange`. A checkbox given no `checked` stays unchecked,
and a press only reports what it asks for (Decisions):

```tsx
const agreed = signal(false);

<Checkbox checked={agreed()} onChange={({ checked }) => agreed.set(checked)}>Accept terms</Checkbox>
```

## When not to use

| Case | Use instead |
|---|---|
| A setting that takes effect at once (on / off) | `Switch` |
| Exactly one of a set | `RadioGroup`; `Select` for a long set |
| A toggle or formatting button in a toolbar | `Toggle` / `ToggleGroup` |
| A checkable menu item | `DropdownMenu`'s checkbox item; never a `Checkbox` inside a menu |
| A whole card that is the option, a form item with a description and an error line | `Checkbox` inside a [Field](field.md); this component has no card variant |

## API

### Props

| TSX | Rust | Type | Default | Notes |
|---|---|---|---|---|
| `checked` | `checked` | `boolean` / `Prop<bool>` | `false` | Controlled value |
| `indeterminate` | `indeterminate` | `boolean` / `Prop<bool>` | `false` | Wins over `checked`; a press asks for `true` |
| `disabled` | `disabled` | `boolean` / `Prop<bool>` | `false` | |
| `invalid` | `invalid` | `boolean` / `Prop<bool>` | `false` | Look in States; announced as invalid |
| `size` | `size` | `Size` | `"md"` | `xs` / `sm` / `md` / `lg` |
| `accessibilityLabel` | `accessibility_label` | `string?` / `Prop<Option<SharedString>>` | — | Required when `children` have no text |
| `accessibilityHint` | `accessibility_hint` | `string?` | — | Passed to `nsh/base` |
| `accessibilityDescribedBy` | `accessibility_described_by` | `ElementTarget?` | — | Error / help line, passed to `nsh/base` |
| `hitSlop` | `hit_slop` | `EdgeInsets?` | automatic (Pointer and touch) | When given, used as is |
| `children` | `children` | string or elements | — | The label, inside the `label` part; a string is wrapped in a text |
| `class` / `style` | `class` / `style` | | | The root (the row: box and label), merged last |
| `indicatorClass` / `indicatorStyle` | `indicator_class` / `indicator_style` | | | The box |
| `markClass` / `markStyle` | `mark_class` / `mark_style` | | | The check / dash icon inside the box |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The view around `children`; not made without `children` |

Controlled only: no `defaultChecked` (the app owns the value). `nsh/base`'s `role`, `indicator` slot, `checkedStyle`
and `indeterminateStyle` are not exposed: checkable menu items are `DropdownMenu`'s; the mark is drawn here, sized and
colored with `markClass` / `markStyle`, and the state colors are the tokens in Tokens.

### Events

| TSX | Rust | When |
|---|---|---|
| `onChange({ checked })` | `CheckboxEvent::Change(bool)` (`#[args(checked)]`); builder `.on_change(\|checked: &bool\| ..)` | `nsh/base` reports `Change(next)`, forwarded as is |

The name and payload are NSH's (conventions, "Controlled"), the same as `nsh/base`'s `Checkbox`.

### Ref

TSX: `ref={terms}` gives a `CheckboxRef`; Rust: a `ComponentRef<Checkbox>` (`api::<CheckboxApi>()`), with `focus()`
(nothing while `disabled`). A [Label](label.md)'s `htmlFor` takes it: a press on the label toggles the checkbox and
reports `onChange`, as a browser's `<label>` does.

### Inside a `Field`

A [Field](field.md) around it hands it its `invalid` and `disabled` (or'ed with its own) and its error or description,
which describes it for screen readers unless the app's `accessibilityDescribedBy` is set; its `FieldLabel` toggles it.
Outside a `Field` nothing changes.

### Parts

```
Checkbox root (nsh/base Checkbox, flex-row items-start, group/nlb-checkbox)
├─ nsh/base's indicator view (unstyled, flex-shrink 0)
│   └─ indicator (the box: a view of this library's, in nsh/base's `indicator` slot)
│       └─ mark (check or minus icon, made only while checked or indeterminate)
└─ label (a view of this library's, holding children)
```

The box is a view of this library's placed in `nsh/base`'s `indicator` slot, not `nsh/base`'s indicator view itself:
`nsh/base`'s `indicatorStyle` setter takes a fixed style in Rust, so it could not carry the app's `indicatorStyle` (a
prop that changes) after the library's own (NSH gaps, 3). `indicatorClass` and `indicatorStyle` go on the box.

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Checkbox } from "nsh-longbridge";

const agreed = signal(false);
const items = signal<string[]>(["mentions"]);
const all = ["mentions", "approvals", "summary"];

<View class="gap-3">
  <Checkbox checked={agreed()} invalid={!agreed()} onChange={({ checked }) => agreed.set(checked)}>
    Accept terms and conditions
  </Checkbox>

  {/* Select all: indeterminate while only some are selected */}
  <Checkbox
    checked={items().length === all.length}
    indeterminate={items().length > 0 && items().length < all.length}
    onChange={({ checked }) => items.set(checked ? all : [])}
  >
    All notifications
  </Checkbox>

  {/* A box alone needs a name */}
  <Checkbox size="sm" checked={agreed()} onChange={({ checked }) => agreed.set(checked)} accessibilityLabel="Select row" />

  <Checkbox disabled checked>Locked option</Checkbox>
</View>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, checkbox};

let agreed = signal(false);

view()
    .gap_3()
    .child(
        checkbox()
            .checked(move || agreed.get())
            .invalid(move || !agreed.get())
            .on_change(move |checked: &bool| agreed.set(*checked))
            .child(text("Accept terms and conditions")),
    )
    .child(
        checkbox()
            .size(Size::Sm)
            .checked(move || agreed.get())
            .on_change(move |checked: &bool| agreed.set(*checked))
            .accessibility_label("Select row"),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `checkbox-size-xs`, `checkbox-size-sm`, `checkbox-size-md`, `checkbox-size-lg`, `checkbox-radius`, `checkbox-gap`, `checkbox`, `checkbox-border`, `checkbox-checked`, `checkbox-checked-border`, `checkbox-checked-foreground`, `checkbox-border-focus`, `checkbox-border-invalid`, `checkbox-ring`, `checkbox-ring-invalid`, `checkbox-shadow`.

## Full spec

[docs/components/checkbox.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/checkbox.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
