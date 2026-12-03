<!-- Generated from docs/components/field.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Field

## Usage

- Every labelled control of a form or a settings page: an `Input` with a label and a help line, a `Select`, a
  `Textarea` with a count, a `Switch` with a title and a description beside it, a set of `Checkbox`es under a legend,
  a `Slider`, a `Combobox`, a `RadioGroup`.
- Choice cards: a whole bordered card that is one option of a `RadioGroup` or a `Checkbox` (a plan, a delivery
  speed).
- Search terms: form field, form item, form row, label and help text, field description, error message, validation
  message, fieldset, legend, form section, settings row, choice card.

## When not to use

| Need | Use instead |
|---|---|
| A label alone beside a control, no description or error | [Label](label.md) is enough (or the control's children: `Checkbox`, `Switch`, `RadioGroupItem`) |
| The form's state, validation rules, submission | The app's own code (or a form library): `Field` draws, it does not validate. No `Form` part binds a form library; see Decisions 1 |
| A message about the whole form or page ("Could not save") | A `Toast`, or an [`Alert`](alert.md) above the form |
| A titled box around settings | [Card](card.md), with `Field`s in its content |
| A table of values to edit | `Table`, with controls in its cells |

## API

### Components

| Component | TSX | Rust | What it is |
|---|---|---|---|
| `Field` | `<Field>` | `field()` | One control with its label, description and error; holds the state |
| `FieldLabel` | `<FieldLabel>` | `field_label()` | The control's label: a `Label` that knows its field; around a `Field`, a choice card |
| `FieldDescription` | `<FieldDescription>` | `field_description()` | Muted help text under a label, a control or a legend |
| `FieldError` | `<FieldError>` | `field_error()` | The validation message(s), in `destructive`; shown only with content |
| `FieldContent` | `<FieldContent>` | `field_content()` | A column for a label (or title) and a description beside a control, in a horizontal field |
| `FieldTitle` | `<FieldTitle>` | `field_title()` | A label-looking title that is no label (inside a choice card, where the card is the label) |
| `FieldGroup` | `<FieldGroup>` | `field_group()` | A column of fields; the width responsive fields switch on |
| `FieldSet` | `<FieldSet>` | `field_set()` | A set of related fields under a legend (a browser's `<fieldset>`) |
| `FieldLegend` | `<FieldLegend>` | `field_legend()` | The set's title |
| `FieldSeparator` | `<FieldSeparator>` | `field_separator()` | A line between groups, optionally with a word on it ("Or continue with") |

### `Field`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `orientation` | `orientation` | `"vertical"` \| `"horizontal"` \| `"responsive"` (`FieldOrientation`) | `"vertical"` | Label above the control, beside it, or above it until the enclosing `FieldGroup` is at least `field-responsive-width` (448) wide |
| `invalid` | `invalid` | `boolean` / `Prop<bool>` | `false` | The value is rejected: the label turns `destructive`, the control takes its invalid look and state |
| `disabled` | `disabled` | `boolean` / `Prop<bool>` | `false` | The label and title dim; the control is disabled (or'ed with its own `disabled`) |
| `children` | `.child(..)` | elements | — | The parts and the control, in the order shown |
| `class` / `style` | `class` / `style` | | | The root, merged last |

No events: the control reports its own.

### `FieldLabel`

`Label`'s props ([label.md](label.md)): `children`, `htmlFor`, `disabled`, `class` / `style`. Inside a `Field`:

| TSX | Rust | Default inside a `Field` | Description |
|---|---|---|---|
| `htmlFor` | `html_for` | The field's control | What a press focuses (`focus` controls) or presses (`activate` controls: a checkbox toggles, as a browser's `<label>`). A ref given wins |
| `disabled` | `disabled` | The field's `disabled` | Or'ed with the field's |

A `FieldLabel` around a `Field` is a **choice card** (see Variants): a press anywhere on it presses that field's control,
and focuses it where a press focuses what it lands on (Windows, Linux, the web, Android; not macOS and iOS, where a
press moves no focus), so a radio group's arrows go on from the radio it checked. The pointer's focus draws no ring.

### `FieldDescription`, `FieldError`, `FieldContent`, `FieldTitle`

| Component | Props | Notes |
|---|---|---|
| `FieldDescription` | `children`, `class` / `style` | Registers its element as the field's description (the first one, if several) |
| `FieldError` | `children`, `errors`, `role`, `class` / `style` | Shows `children` if any, else `errors` (below); with neither it is hidden, taking no room and no gap. Registers its element as the field's error while it shows |
| `FieldContent` | `children`, `class` / `style` | Tells its `Field` it is there (the row aligns to the top) |
| `FieldTitle` | `children`, `class` / `style` | Follows the field's `invalid` and `disabled` as `FieldLabel` |

`errors` (for validation libraries): TSX `({ message?: string | null } | null | undefined)[]`, Rust `FieldErrors`
(`Vec<SharedString>`, from an iterator of messages). Messages are deduplicated in order and empty ones skipped; one
message shows as text, several as a bulleted list. A Zod issue list or a react-hook-form error passes as is.

`FieldError`'s role:

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `role` | `role` | `AccessibilityRole \| null` | `"alert"` | What it is for screen readers, and so how they hear it as it shows (ARIA's implied live regions): `"alert"` at once (an assertive live region); `"summary"` (ARIA's `status`) once the user is idle (a polite one); any other role, `"none"` among them, not by itself, only with the field's control (no live region). As `nsh/base`'s `Button`, `Checkbox` and `MenuItem` take `role` (R2); declared because the component sets its own root's role, which a host `role` does not override (Accessibility, Decisions 8) |

Its `accessibilityLabel` (a host prop, as on any view) is what screen readers hear in place of its text, both when it
is announced and when it is read with the control: the error with what only they need ("Name is required. Use the
name on your passport."), the shown text unchanged.

### `FieldGroup`, `FieldSet`, `FieldLegend`, `FieldSeparator`

| Component | Props | Notes |
|---|---|---|
| `FieldGroup` | `children`, `class` / `style` | Measures its width for responsive fields inside it (not through a nested `FieldGroup`, which measures its own) |
| `FieldSet` | `children`, `disabled`, `accessibilityLabel`, `class` / `style` | `disabled` disables every field inside it (a browser's `<fieldset disabled>`); `accessibilityLabel` names the set for screen readers (set it to the legend's text: NSH gaps 1) |
| `FieldLegend` | `children`, `variant`, `class` / `style` | `variant`: `"legend"` (16, the default) or `"label"` (14, for a set that reads as one field: a group of checkboxes) (`FieldLegendVariant`) |
| `FieldSeparator` | `children`, `class` / `style`, `contentClass` / `contentStyle` | `children`: the word on the line, optional |

### Parts

| Part | What | Customize with |
|---|---|---|
| Each component's root | A view (a text for `FieldDescription`, `FieldTitle`, `FieldLegend`) | Its `class` / `style` |
| `FieldError`'s items | The rows of a list of several errors | `FieldError`'s `class` / `style` (their text inherits it) |
| `FieldSeparator`'s content | The word on the line, on the page's fill | `contentClass` / `contentStyle` |

## Examples

TSX:

```tsx
import { signal } from "nsh";
import {
  Button, Checkbox, Field, FieldContent, FieldDescription, FieldError, FieldGroup, FieldLabel, FieldLegend,
  FieldSeparator, FieldSet, FieldTitle, Input, RadioGroup, RadioGroupItem, Switch,
} from "nsh-longbridge";

const name = signal("");
const nameError = () => (name().trim() === "" ? "Enter your name." : null);

<FieldSet accessibilityLabel="Payment method">
  <FieldLegend>Payment method</FieldLegend>
  <FieldDescription>All transactions are secure and encrypted.</FieldDescription>
  <FieldGroup>
    <Field invalid={nameError() !== null}>
      <FieldLabel>Name on card</FieldLabel>
      <Input value={name()} onChange={({ value }) => name.set(value)} placeholder="Evil Rabbit" accessibilityLabel="Name on card" />
      <FieldError>{nameError()}</FieldError>
    </Field>
    <Field>
      <FieldLabel>Card number</FieldLabel>
      <Input placeholder="1234 5678 9012 3456" accessibilityLabel="Card number" />
      <FieldDescription>Enter your 16-digit card number.</FieldDescription>
    </Field>
  </FieldGroup>
</FieldSet>

<FieldSeparator>Or</FieldSeparator>

// A setting beside its switch; the label's press toggles the switch.
<Field orientation="horizontal">
  <FieldContent>
    <FieldLabel>Share across devices</FieldLabel>
    <FieldDescription>Focus is shared across devices, and turns off when you leave the app.</FieldDescription>
  </FieldContent>
  <Switch checked={shared()} onChange={({ checked }) => shared.set(checked)} accessibilityLabel="Share across devices" />
</Field>

// A checkbox with its label after it.
<Field orientation="horizontal">
  <Checkbox checked={same()} onChange={({ checked }) => same.set(checked)} accessibilityLabel="Same as shipping address" />
  <FieldLabel>Same as shipping address</FieldLabel>
</Field>

// Choice cards: each card is the whole option.
<RadioGroup value={plan()} onChange={({ value }) => plan.set(value)} accessibilityLabel="Compute environment">
  <FieldLabel>
    <Field orientation="horizontal">
      <FieldContent>
        <FieldTitle>Kubernetes</FieldTitle>
        <FieldDescription>Run GPU workloads on a K8s cluster.</FieldDescription>
      </FieldContent>
      <RadioGroupItem value="kubernetes" accessibilityLabel="Kubernetes" />
    </Field>
  </FieldLabel>
</RadioGroup>

// Errors from a validation library.
<FieldError errors={issues()} />

// Responsive: label beside the control once the group is 448 wide.
<FieldGroup>
  <Field orientation="responsive">
    <FieldContent>
      <FieldLabel>Name</FieldLabel>
      <FieldDescription>Provide your full name for identification.</FieldDescription>
    </FieldContent>
    <Input placeholder="Evil Rabbit" accessibilityLabel="Name" />
  </Field>
  <Field orientation="horizontal">
    <Button>Submit</Button>
    <Button variant="outline">Cancel</Button>
  </Field>
</FieldGroup>
```

With NSH 0.7.0, a string child is written inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)). A
`FieldError` whose child is `null` (no error) makes nothing, and shows once the child is not: verified headless
(`tests/field.rs`, a TSX app whose `FieldError` child is `null` until the value is cleared).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    FieldErrors, FieldOrientation, field, field_description, field_error, field_group, field_label, input,
};

let name = signal(String::new());
let error = move || name.with(|n| n.trim().is_empty()).then_some("Enter your name.");

field_group()
    .child(
        field()
            .invalid(move || error().is_some())
            .child(field_label().child("Name on card"))
            .child(
                input()
                    .value(move || Some(name.get().into()))
                    .on_change(move |value: &String| name.set(value.clone()))
                    .accessibility_label("Name on card"),
            )
            // Empty while there is no error: the part makes nothing.
            .child(field_error().errors(move || FieldErrors::from_iter(error()))),
    )
    .child(
        field()
            .orientation(FieldOrientation::Responsive)
            .child(field_label().child("Card number"))
            .child(input().accessibility_label("Card number"))
            .child(field_description().child("Enter your 16-digit card number.")),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `field-gap`, `field-content-gap`, `field-group-gap`, `field-group-nested-gap`, `field-set-gap`, `field-set-header-gap`, `field-responsive-width`, `field-legend-margin-bottom`, `field-legend-font-size`, `field-legend-foreground`, `field-label-foreground-invalid`, `field-description-font-size`, `field-description-foreground`, `field-error-font-size`, `field-error-foreground`, `field-separator-content-foreground`, `field-separator-content-background`, `field-choice-card-radius`, `field-choice-card-padding`, `field-choice-card-border`, `field-choice-card-checked`, `field-choice-card-checked-border`.

## Full spec

[docs/components/field.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/field.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
