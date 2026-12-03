<!-- Generated from docs/components/radio-group.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# RadioGroup

## Usage

A radio group: exactly one of a small set of options, all visible (a plan, a sort order, how often to notify).

It is controlled: the app keeps `value` and sets it from `onChange`. A group given no `value` has nothing checked, and
a press only reports what it asks for (Decisions):

```tsx
const plan = signal("monthly");

<RadioGroup value={plan()} onChange={({ value }) => plan.set(value)} accessibilityLabel="Plan">
  <RadioGroupItem value="monthly">Monthly</RadioGroupItem>
  <RadioGroupItem value="yearly">Yearly</RadioGroupItem>
</RadioGroup>
```

## When not to use

| Case | Use instead |
|---|---|
| Many options (about five or more), or little room | `Select` |
| Several options, or none | `Checkbox`, or a later `ToggleGroup` |
| One setting on or off | `Switch` |
| Switching pages or views | `Tabs` |
| One of two or more as buttons (a segmented control) | A later `ToggleGroup` / segmented control; this component has no button variant |
| A whole card that is the option | `RadioGroupItem` inside a [Field](field.md)'s choice card; this component has no card variant |

## API

### `RadioGroup` props

| TSX | Rust | Type | Default | Notes |
|---|---|---|---|---|
| `value` | `value` | `string?` / `Prop<Option<SharedString>>` | none | Controlled; none checked when absent or matching no item |
| `disabled` | `disabled` | `boolean` / `Prop<bool>` | `false` | Disables every item (or-ed with each item's `disabled`); with all disabled the group is no stop of the focus |
| `invalid` | `invalid` | `boolean` / `Prop<bool>` | `false` | Every item's look (States); not announced (NSH gaps, 1) |
| `size` | `size` | `Size` | `"md"` | Every item; `xs` / `sm` / `md` / `lg` |
| `accessibilityLabel` | `accessibility_label` | `string?` | — | The group's name; give it always |
| `children` | `children` | elements | — | The items, and whatever the app lays out between them |
| `class` / `style` | `class` / `style` | | | The group's root, merged last; a row is `class="flex-row"` |

### `RadioGroupItem` props

| TSX | Rust | Type | Default | Notes |
|---|---|---|---|---|
| `value` | `value` | `string` / `Prop<SharedString>` | required | The value the item stands for, unique in the group |
| `disabled` | `disabled` | `boolean` / `Prop<bool>` | `false` | |
| `accessibilityLabel` | `accessibility_label` | `string?` | — | Required when `children` have no text |
| `hitSlop` | `hit_slop` | `EdgeInsets?` | automatic (Pointer and touch) | When given, used as is |
| `children` | `children` | string or elements | — | The label, inside the `label` part; a string is wrapped in a text |
| `class` / `style` | `class` / `style` | | | The item's root (the row: circle and label), merged last |
| `indicatorClass` / `indicatorStyle` | `indicator_class` / `indicator_style` | | | The circle |
| `dotClass` / `dotStyle` | `dot_class` / `dot_style` | | | The dot inside the circle, made only while checked |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The view around `children`; not made without `children` |

`invalid` and `size` are set on the group only and the items follow it (decided in review): a required choice and its
size belong to the whole set. A `RadioGroupItem` must be inside a `RadioGroup`; outside one, debug builds warn, the
item draws unchecked and its presses report nothing.

Not provided: `defaultValue` (controlled only); `orientation` (`nsh/base` takes both pairs of arrows, so the direction
is only layout, set with `class`); `required` / `name` (NSH has no form submission; the app validates and sets
`invalid`).

### Events

| Component | TSX | Rust | When |
|---|---|---|---|
| `RadioGroup` | `onChange({ value })` | `RadioGroupEvent::Change(SharedString)` (`#[args(value)]`); builder `.on_change(\|value: &SharedString\| ..)` | An item reports `Change(true)`: an unchecked item was pressed, or an arrow key moved the focus to it |

`RadioGroupItem` has no events. The name and payload follow NSH's value state (`value` with `onChange({ value })`),
not `onValueChange`.

### Inside a `Field`

A [Field](field.md) around the group hands it its `invalid` and `disabled` (or'ed with its own); its `FieldLabel`
presses no item. A `RadioGroupItem` that is a choice card's control (a `Field` inside a `FieldLabel`) takes that
field's `disabled`, and a press on the card checks it. The field's error while it shows, else its description,
describes the group: it goes to `nsh/base`'s `RadioGroup` as its `accessibilityDescribedBy`, which screen readers read
after each item's name as it takes the focus. Outside a `Field` nothing changes.

### Parts

```
RadioGroup root (nsh/base RadioGroup, flex-col, gap radio-group-gap)
└─ RadioGroupItem root (nsh/base Radio, flex-row items-start, group/nlb-radio)
    ├─ indicator (the circle, drawn by this library)
    │   └─ dot (made while checked)
    └─ label (a view of this library's, holding children)
```

## Examples

TSX:

```tsx
import { signal } from "nsh";
import { RadioGroup, RadioGroupItem } from "nsh-longbridge";

const plan = signal<string | undefined>("monthly");
const sort = signal("name");

<RadioGroup
  accessibilityLabel="Billing"
  value={plan()}
  invalid={plan() === undefined}
  onChange={({ value }) => plan.set(value)}
>
  <RadioGroupItem value="monthly">Monthly</RadioGroupItem>
  <RadioGroupItem value="yearly">Yearly</RadioGroupItem>
  <RadioGroupItem value="lifetime" disabled>Lifetime</RadioGroupItem>
</RadioGroup>

{/* A row, small */}
<RadioGroup class="flex-row" size="sm" accessibilityLabel="Sort by" value={sort()} onChange={({ value }) => sort.set(value)}>
  <RadioGroupItem value="name">Name</RadioGroupItem>
  <RadioGroupItem value="date">Date</RadioGroupItem>
</RadioGroup>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{radio_group, radio_group_item};

let plan = signal(Some(SharedString::from("monthly")));

radio_group()
    .accessibility_label("Billing")
    .value(move || plan.get())
    .invalid(move || plan.get().is_none())
    .on_change(move |value: &SharedString| plan.set(Some(value.clone())))
    .child(radio_group_item().value("monthly").child(text("Monthly")))
    .child(radio_group_item().value("yearly").child(text("Yearly")))
    .child(radio_group_item().value("lifetime").disabled(true).child(text("Lifetime")))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `radio-group-gap`, `radio-group-item-size-xs`, `radio-group-item-size-sm`, `radio-group-item-size-md`, `radio-group-item-size-lg`, `radio-group-item-gap`, `radio-group-item`, `radio-group-item-border`, `radio-group-item-checked-border`, `radio-group-item-border-focus`, `radio-group-item-border-invalid`, `radio-group-item-ring`, `radio-group-item-ring-invalid`, `radio-group-item-dot`, `radio-group-item-shadow`.

## Full spec

[docs/components/radio-group.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/radio-group.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
