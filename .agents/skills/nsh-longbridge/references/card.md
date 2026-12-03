<!-- Generated from docs/components/card.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Card

## Usage

- A group of settings, a block of a form, the summary of one object, a cell of a dashboard.
- Search terms: card, panel, surface, tile, group box.

## When not to use

- A bordered area without the title structure: give a `view` `class="rounded-xl border bg-card"`; no `Card` needed.
- Notices, warnings and errors: [`Alert`](alert.md), not a recolored card.
- A whole card that is pressed or selected: a card is not interactive (decided in
  review). Put pressable things in a `Button` inside `CardAction` or `CardFooter`.
- A panel that pops up: `Popover` / `Dialog`.

## API

| Component | TSX | Rust | Takes | Description |
|---|---|---|---|---|
| `Card` | `<Card>` | `card()` | `children`, `class`, `style` | The root |
| `CardHeader` | `<CardHeader>` | `card_header()` | Same | The title area |
| `CardTitle` | `<CardTitle>` | `card_title()` | Same | The title; string children are wrapped in a text |
| `CardDescription` | `<CardDescription>` | `card_description()` | Same | The description; string children are wrapped in a text |
| `CardAction` | `<CardAction>` | `card_action()` | Same | The action at the top right (a button, a menu trigger); only inside `CardHeader` |
| `CardContent` | `<CardContent>` | `card_content()` | Same | The body |
| `CardFooter` | `<CardFooter>` | `card_footer()` | Same | The bottom row (buttons, notes) |

No events, no controlled values. Every part is optional; the order is the children's order.

## Examples

```tsx
import { Button, Card, CardAction, CardContent, CardDescription, CardFooter, CardHeader, CardTitle } from "nsh-longbridge";

<Card class="w-[360px]">
  <CardHeader>
    <CardTitle>Login to your account</CardTitle>
    <CardDescription>Enter your email below to login to your account</CardDescription>
    <CardAction>
      <Button variant="link">Sign Up</Button>
    </CardAction>
  </CardHeader>
  <CardContent>
    {/* fields */}
  </CardContent>
  <CardFooter class="border-t pt-6 gap-2">
    <Button class="flex-1">Login</Button>
  </CardFooter>
</Card>
```

```rust
use nsh_longbridge::{button, card, card_action, card_content, card_description, card_footer, card_header, card_title, ButtonVariant};

card().w(px(360.0))
    .child(
        card_header()
            .child(card_title().child("Login to your account"))
            .child(card_description().child("Enter your email below to login to your account"))
            .child(card_action().child(button().variant(ButtonVariant::Link).child("Sign Up"))),
    )
    .child(card_content().child(/* fields */))
    .child(card_footer().app_class(Some("border-t pt-6 gap-2".into())).child(button().flex_1().child("Login")))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `card-border`, `card-description-foreground`, `card-radius`, `card-shadow`, `card-padding`, `card-gap`, `card-header-gap`, `card-title-font-size`, `card-description-font-size`.

## Full spec

[docs/components/card.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/card.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
