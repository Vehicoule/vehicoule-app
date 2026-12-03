<!-- Generated from docs/components/badge.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Badge

## Usage

- A status next to a list row or a card title ("Published", "Draft"), a category, a version, a count.
- Search terms: badge, status badge, pill, label, count.

## When not to use

- Tags that can be pressed, removed or selected (filters, entered keywords): a badge is not interactive, and in a
  pressable view it shows no hover, press or focus. A filter that is on or off is a [Toggle](toggle.md)
  (`variant="outline" size="xs"`), one or several of a row of filters a [ToggleGroup](toggle-group.md); an entered
  keyword with an "×" is a `Button` with `size="xs"` and the icon at its end.
- Shortcut keys: use `Kbd`.
- A lone dot (online, unread): a round `view`, not an empty badge.
- Market colors such as gains and losses: business components, not in this library. Do not add badge variants for them
  (use scoped tokens or `class`).

## API

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `variant` | `variant` | `"default"` \| `"secondary"` \| `"destructive"` \| `"outline"` (`BadgeVariant`) | `"default"` | Colors |
| `children` | `.child(..)` | Text, icons | | Content: strings, and the library's `Icon` before or after the text |
| `class` / `style` | `class` / `style` | | | The root |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | The text made from string children |

No events.

Each string child is wrapped in a `text` (one line, no wrapping, truncated when too long): the `label` part, whose
text takes `labelClass` / `labelStyle`. An element child is placed as it is, its own classes alone.

With NSH 0.7.0, write a string child inside `<Text>` for now (`Button`'s G0).

## Examples

```tsx
import { Badge, Icon } from "nsh-longbridge";

<View class="flex-row gap-2">
  <Badge>Badge</Badge>
  <Badge variant="secondary">Secondary</Badge>
  <Badge variant="destructive">Destructive</Badge>
  <Badge variant="outline">Outline</Badge>
  <Badge variant="secondary">
    <Icon name="plus" />
    New
  </Badge>
  <Badge class="px-1 tabular-nums">8</Badge>
</View>
```

```rust
use nsh_longbridge::{badge, icon, BadgeVariant, IconName};

view().flex_row().gap_2()
    .child(badge().child("Badge"))
    .child(badge().variant(BadgeVariant::Secondary).child("Secondary"))
    .child(badge().variant(BadgeVariant::Destructive).child("Destructive"))
    .child(badge().variant(BadgeVariant::Outline).child("Outline"))
    .child(
        badge().variant(BadgeVariant::Secondary)
            .child(icon().name(IconName::Plus))
            .child("New"),
    )
```

The count badge (`px-1 tabular-nums`) is a `class`, not a variant; the least width already makes a single digit round.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `badge-default`, `badge-default-foreground`, `badge-secondary`, `badge-secondary-foreground`, `badge-destructive`, `badge-destructive-foreground`, `badge-outline-border`, `badge-outline-foreground`, `badge-radius`, `badge-padding-x`, `badge-padding-y`, `badge-gap`, `badge-font-size`.

## Full spec

[docs/components/badge.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/badge.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
