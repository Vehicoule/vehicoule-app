<!-- Generated from docs/components/label.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Label

## Usage

The text naming a control: a form field's name, the words beside a Checkbox or a Switch. The look: 14, medium weight, a
line height of 1, in a row with icons or controls. Pressing a Label moves the focus to the field it names (`htmlFor`).

## When not to use

| Need | Use instead |
|---|---|
| The words beside a Checkbox, a Switch or a RadioGroup item | Their children (the `label` part of those components, in their specs): pressing the words toggles them and screen readers get the name; no separate Label beside them |
| A field's description, error, required mark, count | Form / Field (P3: FieldLabel, FieldDescription, FieldError); `Text` in P1 |
| Body text, headings, group titles | `Text` with Tailwind classes (`text-sm`, `font-semibold`, ...) |
| A small status or count | Badge |

## API

### Props

| TSX | Rust | Type | Default | Notes |
|---|---|---|---|---|
| `children` | `.child(..)` / `.children(..)` | elements / text | — | The label: text, possibly with an icon or a Badge (spaced by `gap`) |
| `htmlFor` | `html_for` | TSX: `InputRef \| TextareaRef \| SelectRef \| CheckboxRef \| SwitchRef`; Rust: `FieldRef`, from a `ComponentRef` of one of those | — | What a press focuses or presses. Named as React's `htmlFor`. A Label before its control gets the ref through a signal (below). Inside a [Field](field.md), `FieldLabel` names the field's control without it |
| `disabled` | `disabled` | `boolean` | `false` | Dimmed (`opacity-disabled`), presses do nothing. The Label is also dimmed while the control `htmlFor` names is disabled (by its own `disabled`, its `Field`'s or its `FieldSet`'s), as CSS's `peer-disabled` would do; NSH has no `peer-*`, so the control tells it (G3). Pass `disabled` for a label that names no control |
| `class` | `class` | `string` | — | The root's classes, merged last |
| `style` | `style` | `StyleProp<ViewStyle>` / `Style` | — | The root's style; a text `color` or `fontSize` here reaches the text inside |

**A ref made after the Label.** TSX makes elements in order, and reads a plain variable once: `htmlFor={field}` on a
Label above `<Input ref={field}>` reads it before the Input sets it, and stays empty. Keep the ref in a signal, which
`ref` fills and `htmlFor={field()}` follows:

```tsx
const field = signal<InputRef>();
<Label htmlFor={field()}>Email</Label>
<Input ref={field} accessibilityLabel="Email" />
```

A Label after its field may take a plain variable. Rust has no such order: a `ComponentRef` is found when the Label is
pressed.

No `size`, `variant`, `required` or `invalid`: a label is text, and those belong to the field. A required mark and red
text on errors belong to Field (P3; its label turns `text-destructive` when invalid).

### Events

None. (Focusing or pressing on a press is `htmlFor`'s built-in behavior and reports nothing; an app that wants something else uses
a `View` with `onPress`.)

### Parts

The root alone (a `view`, a row). The text styles (size, weight, color, line height) are set on the root and inherited
by the `Text` inside, so `class` / `style` on the root restyle the text; there is no `textClass`.

## Examples

TSX:

```tsx
import { signal, Text, View } from "nsh";
import { Badge, Checkbox, Input, type InputRef, Label } from "nsh-longbridge";

const name = signal<InputRef>();

<View class="gap-2">
  <Label htmlFor={name()}>Display name</Label>
  <Input ref={name} placeholder="Ada" accessibilityLabel="Display name" />
</View>

// With another element (Badge's API is its own spec's)
<Label htmlFor={name()}>
  API key <Badge variant="secondary">Beta</Badge>
</Label>

// Dimmed with the field it names: no `disabled` of its own needed
<Label htmlFor={name()}>Display name</Label>
<Input ref={name} disabled={locked()} accessibilityLabel="Display name" />

// No Label beside a Checkbox: the words are its children
<Checkbox checked={terms()} onChange={({ checked }) => terms.set(checked)}>
  <Text>Accept terms and conditions</Text>
</Checkbox>
```

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Input, input, label};

fn display_name(locked: Signal<bool>) -> impl IntoElement {
    let name = component_ref::<Input>();
    view()
        .gap_2()
        // Dimmed with the field it names.
        .child(label().html_for(name).child("Display name"))
        .child(
            input()
                .component_ref(&name)
                .placeholder("Ada")
                .disabled(locked)
                .accessibility_label("Display name"),
        )
}
```

With NSH 0.7.0, write a string child inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

(The Checkbox follows [checkbox.md](checkbox.md): its label is its children, its event NSH's `onChange({ checked })`.)

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `label-font-size`, `label-font-weight`, `label-foreground`, `label-gap`.

## Full spec

[docs/components/label.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/label.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
