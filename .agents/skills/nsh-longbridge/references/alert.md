<!-- Generated from docs/components/alert.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Alert

## Usage

- A lasting state of the page or of what it shows: offline, read-only, a trial ending, a plan's limit reached, a
  payment that failed and how to fix it.
- A note before a form or a step ("Changes apply to every member"), an error a page shows in place of its content.
- Search terms: alert, callout, notice, banner, inline message, admonition, info box, warning box, error box.

## When not to use

| Need | Use instead |
|---|---|
| A question that must be answered before going on | `AlertDialog` |
| A passing message after an action (saved, copied, deleted with Undo) | `toast()` |
| A field's validation message | `FieldError` |
| A status mark beside a row or a title | `Badge` |
| A whole section with its own content and actions | `Card` |

## API

| Component | TSX | Rust | Takes | Description |
|---|---|---|---|---|
| `Alert` | `<Alert>` | `alert()` | The props below, `children`, `class`, `style` | The root: the surface, the icon and the grid |
| `AlertTitle` | `<AlertTitle>` | `alert_title()` | `children`, `class`, `style` | The title, one line |
| `AlertDescription` | `<AlertDescription>` | `alert_description()` | Same | The description: text, paragraphs, a list, a link |
| `AlertAction` | `<AlertAction>` | `alert_action()` | Same | An action at the end (a `Button`, a close button); only inside `Alert` |

### `Alert`'s props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `variant` | `variant` | `"default"` \| `"destructive"` (`AlertVariant`) | `"default"` | Its colors: `destructive` for an error or a failure (Variants) |
| `icon` | `icon` | `IconName \| null` | — | An icon at its start, beside the title (the library's names: `"info"`, `"circle-check"`, `"triangle-alert"`, `"octagon-x"`, …), in the alert's text color; decorative (hidden from screen readers) |
| `role` | `role` | `AccessibilityRole \| null` | `"alert"` | What it is for screen readers, and so how they hear it as it shows (ARIA's implied live regions): `"alert"` at once (an assertive live region); `"summary"` (ARIA's `status`) once the user is idle (a polite one); any other role, `"none"` among them, not by itself (no live region), read where the reader reaches it. As `FieldError`'s (R2); declared because the component sets its own root's role, which a host `role` does not override |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | `string` / `StyleProp<ViewStyle>` | — | The `icon` part: the icon's `svg` |
| `children` | `.child(..)` | `AlertTitle`, `AlertDescription`, `AlertAction` | | Its parts, in any order |
| `class` / `style` | `class` / `style` | | | The root |

No events, no controlled values, no ref. Every part is optional, `AlertTitle` at most once. The parts are the alert's
children; anything else (the app's own text, a list) goes inside `AlertDescription`; placed beside the parts, it goes
in the text's column, under them, in the alert's text styles but without the description's color. With NSH 0.7.0, write a string child inside `<Text>`
(`Button`'s G0).

### Parts

| Part | Element | Styled by |
|---|---|---|
| root | The surface and grid | `class` / `style` |
| `icon` | The icon's `svg`, in its box at the start | `iconClass` / `iconStyle` |
| `AlertTitle`, `AlertDescription`, `AlertAction` | Components of their own | Their `class` / `style` |

## Examples

```tsx
import { Alert, AlertAction, AlertDescription, AlertTitle, Button, ThemeScope } from "nsh-longbridge";

<Alert icon="circle-check">
  <AlertTitle>Your changes have been saved</AlertTitle>
  <AlertDescription>They apply to every member of the workspace.</AlertDescription>
</Alert>

<Alert variant="destructive" icon="octagon-x">
  <AlertTitle>Payment failed</AlertTitle>
  <AlertDescription>
    Your card was declined. Update your billing details to keep your plan.
  </AlertDescription>
  <AlertAction>
    <Button size="xs" variant="outline">Update</Button>
  </AlertAction>
</Alert>

// A notice there from the start: read where the reader reaches it, not announced.
<Alert icon="info" role="none">
  <AlertTitle>This project is read-only</AlertTitle>
</Alert>

// A warning look for one alert: scoped tokens, not a variant. A value applies in both appearances unless it is
// given per appearance: amber-700 is 5:1 on white but too dark on the dark `card`, so dark takes amber-400.
<ThemeScope
  tokens={{
    "alert-foreground": { light: "#b45309", dark: "#fbbf24" },
    "alert-border": { light: "#fcd34d", dark: "#92400e" },
  }}
>
  <Alert icon="triangle-alert">
    <AlertTitle>Your trial ends in 3 days</AlertTitle>
  </Alert>
</ThemeScope>
```

```rust
use nsh_longbridge::{
    AlertVariant, ButtonVariant, IconName, Size, alert, alert_action, alert_description, alert_title, button,
};

alert()
    .variant(AlertVariant::Destructive)
    .icon(Some(IconName::OctagonX))
    .child(alert_title().child("Payment failed"))
    .child(alert_description().child("Your card was declined. Update your billing details to keep your plan."))
    .child(alert_action().child(button().size(Size::Xs).variant(ButtonVariant::Outline).child("Update")))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `alert`, `alert-foreground`, `alert-border`, `alert-description-foreground`, `alert-destructive-foreground`, `alert-destructive-description-foreground`, `alert-radius`, `alert-padding-x`, `alert-padding-y`, `alert-gap`, `alert-title-gap`, `alert-description-gap`, `alert-title-font-size`, `alert-description-font-size`.

## Full spec

[docs/components/alert.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/alert.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
