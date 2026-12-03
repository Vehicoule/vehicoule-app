<!-- Generated from docs/components/switch.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Switch

## Usage

A switch: a setting that takes effect at once (notifications, dark mode, auto-renew).

It is controlled: the app keeps `checked` and sets it from `onChange`. A switch given no `checked` stays off, and a
press only reports what it asks for (Decisions):

```tsx
const notify = signal(true);

<Switch checked={notify()} onChange={({ checked }) => notify.set(checked)}>Notifications</Switch>
```

## When not to use

| Case | Use instead |
|---|---|
| An option that takes effect on submit, accepting terms, a required item | `Checkbox` |
| One of a set | `RadioGroup` / `Select` |
| A toolbar button that stays pressed | `Toggle` |
| The system switch in a phone's grouped list | A later list row component; this `Switch` draws the library's look on touch too and never becomes the system control |

## API

### Props

| TSX | Rust | Type | Default | Notes |
|---|---|---|---|---|
| `checked` | `checked` | `boolean` / `Prop<bool>` | `false` | Controlled value |
| `disabled` | `disabled` | `boolean` / `Prop<bool>` | `false` | |
| `size` | `size` | `Size` | `"md"` | `xs` / `sm` / `md` / `lg` |
| `accessibilityLabel` | `accessibility_label` | `string?` | — | Required when `children` have no text |
| `accessibilityHint` | `accessibility_hint` | `string?` | — | Passed to `nsh/base` |
| `hitSlop` | `hit_slop` | `EdgeInsets?` | automatic (Pointer and touch) | When given, used as is |
| `children` | `children` | string or elements | — | The label, inside the `label` part; a string is wrapped in a text |
| `class` / `style` | `class` / `style` | | | The root (the row: track and label), merged last |
| `trackClass` / `trackStyle` | `track_class` / `track_style` | | | The track |
| `thumbClass` / `thumbStyle` | `thumb_class` / `thumb_style` | | | The thumb |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The view around `children`; not made without `children` |

Controlled only: no `defaultChecked`. No `invalid` (decided in review): a switch takes effect at once, so there is
nothing to validate on submit; it has no invalid look, and `nsh/base`'s `Switch` has no `invalid`. An option that
needs validating is a `Checkbox`.

### Events

| TSX | Rust | When |
|---|---|---|
| `onChange({ checked })` | `SwitchEvent::Change(bool)` (`#[args(checked)]`); builder `.on_change(\|checked: &bool\| ..)` | `nsh/base` reports `Change(next)`, forwarded as is |

The name and payload are NSH's, the same as `nsh/base`'s `Switch` and this library's `Checkbox`.

### Ref

TSX: `ref={wifi}` gives a `SwitchRef`; Rust: a `ComponentRef<Switch>` (`api::<SwitchApi>()`), with `focus()` (nothing
while `disabled`). A [Label](label.md)'s `htmlFor` takes it: a press on the label toggles the switch.

### Inside a `Field`

A [Field](field.md) around it hands it its `disabled` (or'ed with its own); its `FieldLabel` toggles it. The field's
`FieldError` while it shows, else its `FieldDescription`, describes it: it goes to `nsh/base`'s `Switch` as its
`accessibilityDescribedBy`, which screen readers read after the switch's name ([Field's NSH
gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/field.md#nsh-gaps), 5). Outside a `Field` nothing changes.

### Parts

```
Switch root (nsh/base Switch, flex-row items-start, group/nlb-switch)
├─ nsh/base's track and thumb (hidden: display none)
├─ track (a view of this library's)
│   └─ thumb
└─ label (a view of this library's, holding children)
```

The track and thumb are views of this library's, placed first among `nsh/base`'s children (in its press target), and
`nsh/base`'s own are hidden: `nsh/base`'s `trackStyle` / `thumbStyle` setters take a fixed style in Rust, so they could
not carry the app's `trackStyle` / `thumbStyle` after the library's own (NSH gaps, 4). In a terminal the library's
track is not made and `nsh/base`'s terminal switch shows.

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Switch } from "nsh-longbridge";

const airplane = signal(false);

<View class="gap-3">
  <Switch checked={airplane()} onChange={({ checked }) => airplane.set(checked)}>
    Airplane mode
  </Switch>

  {/* The label is elsewhere: a track alone needs a name */}
  <Switch size="xs" checked={airplane()} onChange={({ checked }) => airplane.set(checked)} accessibilityLabel="Airplane mode" />

  <Switch disabled checked>Managed by your organization</Switch>
</View>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, switch};

let airplane = signal(false);

view()
    .gap_3()
    .child(
        switch()
            .checked(move || airplane.get())
            .on_change(move |checked: &bool| airplane.set(*checked))
            .child(text("Airplane mode")),
    )
    .child(
        switch()
            .size(Size::Xs)
            .checked(move || airplane.get())
            .on_change(move |checked: &bool| airplane.set(*checked))
            .accessibility_label("Airplane mode"),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `switch-thumb-size-xs`, `switch-thumb-size-sm`, `switch-thumb-size-md`, `switch-thumb-size-lg`, `switch-radius`, `switch-gap`, `switch`, `switch-checked`, `switch-thumb`, `switch-checked-thumb`, `switch-border-focus`, `switch-ring`, `switch-shadow`.

## Full spec

[docs/components/switch.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/switch.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
