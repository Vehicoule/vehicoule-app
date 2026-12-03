<!-- Generated from docs/components/avatar.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Avatar

## Usage

- The account in a header, the author of a comment, the members of a project, the people in a thread, an assignee
  in a table row.
- Search terms: avatar, profile picture, user picture, initials, avatar group, avatar stack, presence dot.

## When not to use

| Need | Use instead |
|---|---|
| A logo, a product image, a thumbnail of a file | NSH's `Image` with the app's classes |
| A status mark or a count on its own | `Badge` |
| A pressable avatar (an account menu) | The avatar inside a `Button variant="ghost" iconOnly` (the trigger of a `DropdownMenu`), not a pressable avatar |
| A presence that must be read out | Say it in `accessibilityLabel` ("Ada Lovelace, online"); the badge is only drawn |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `Avatar` | `<Avatar>` | `avatar()` | The picture or the initials |
| `AvatarBadge` | `<AvatarBadge>` | `avatar_badge()` | A dot or an icon at the avatar's bottom end, as its child |
| `AvatarGroup` | `<AvatarGroup>` | `avatar_group()` | A row of overlapping avatars, the first `limit` |
| `AvatarGroupCount` | `<AvatarGroupCount>` | `avatar_group_count()` | The circle for the people not shown ("+3", an icon), in `AvatarGroup`'s `overflow` |

`nsh/base` exports `Avatar` and `AvatarGroup` too; an app using both renames one.

### `Avatar` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `src` | `src` | `ImageSrc` (a URL, `asset:/`, `data:`, an imported image) | — | The picture |
| `name` | `name` | `string` | — | The person's name: what screen readers say, and the initials |
| `accessibilityLabel` | `accessibility_label` | `string` | — | Over `name` for screen readers; `""` makes the avatar decorative (beside the name it shows) |
| `size` | `size` | `Size?` | The group's, else `"md"` | `xs` / `sm` / `md` / `lg`; see Sizes |
| `fallback` | `fallback` | element (slot) | The initials | The fallback's content in place of the initials (an icon) |
| `fallbackDelay` | `fallback_delay` | `number` (ms) | `0` | How long the fallback waits while the image loads (`Infinity`: not while it loads) |
| `imageClass` / `imageStyle` | `image_class` / `image_style` | | — | The image, after its look |
| `fallbackClass` / `fallbackStyle` | `fallback_class` / `fallback_style` | | — | The fallback, after its look |
| `class` / `style` | `class` / `style` | | — | The root: size, shape (`rounded-lg`), merged last |
| `children` | `.child(..)` | elements | — | Over the picture: an `AvatarBadge`, or the app's own mark |

`size` is optional (Rust `Option<Size>`) so an avatar in a group follows the group unless it says otherwise.

### Events

| TSX | Rust (`AvatarEvent`) | Payload | When |
|---|---|---|---|
| `onStatusChange` | `StatusChange(AvatarStatus)` | `{ status }`: `"idle"` \| `"loading"` \| `"loaded"` \| `"error"` | The image's status changed (`nsh/base`'s, passed on; elsewhere often `onLoadingStatusChange`) |

### `AvatarBadge` props

`class`, `style`, `children` (an icon: `<Icon name="check" />`; hidden at `xs` and `sm`, where the dot is too small for it). No
size of its own: it follows the avatar's.

### `AvatarGroup` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `size` | `size` | `Size` | `"md"` | The size of its avatars (those without their own) and of the count |
| `limit` | `limit` | `number` | `3` | At most this many avatars show, the first ones |
| `total` | `total` | `number?` | Its children | How many people it stands for, when the app passes only the first ones |
| `overflow` | `overflow` | element (slot) | — | What stands for the rest (an `AvatarGroupCount`), shown while there are more than it shows; the app writes the count |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers say of the group ("Ada, Grace and 5 others") |
| `overflowAccessibilityLabel` | `overflow_accessibility_label` | `string` | — | What they say of the overflow ("5 more people") |
| `overflowClass` / `overflowStyle` | `overflow_class` / `overflow_style` | | — | The overflow's box (`nsh/base`'s) |
| `class` / `style` | `class` / `style` | | — | The row |
| `children` | `.child(..)` | `Avatar`s | — | The avatars, in order |

### `AvatarGroupCount` props

`class`, `style`, `children`: the count ("+3") or an icon. It takes the group's size.

### Parts

| Part | What | Customize with |
|---|---|---|
| root | The circle: size, radius, clip | `class` / `style` |
| image | The picture, covering the circle | `imageClass` / `imageStyle` |
| fallback | The initials or `fallback`, on the muted fill | `fallbackClass` / `fallbackStyle` |
| `AvatarBadge` | The dot at the bottom end | its `class` / `style` |
| `AvatarGroup` | The row | its `class` / `style` |
| `AvatarGroupCount` | The count's circle | its `class` / `style` |

## Examples

TSX:

```tsx
import { Text, View } from "nsh";
import { Avatar, AvatarBadge, AvatarGroup, AvatarGroupCount, Button, DropdownMenu } from "nsh-longbridge";

<Avatar src={user.photoUrl} name={user.name} />
<Avatar name="Ada Lovelace" size="lg" />                                   {/* "AL" */}
<Avatar src={photo} name="Ada Lovelace" imageClass="rounded-lg" fallbackClass="rounded-lg" />

// Online: the badge is drawn; the label says it.
<Avatar src={photo} name="Ada Lovelace" accessibilityLabel="Ada Lovelace, online">
  <AvatarBadge class="bg-success" />
</Avatar>

// Beside the name it shows: decorative.
<View class="flex-row items-center gap-3">
  <Avatar src={photo} name="Olivia Martin" accessibilityLabel="" />
  <Text>Olivia Martin</Text>
</View>

// The first three of eight members, then "+5".
<AvatarGroup
  size="sm"
  limit={3}
  total={members.length}
  accessibilityLabel={`${members[0].name}, ${members[1].name} and ${members.length - 2} others`}
  overflow={<AvatarGroupCount>{`+${members.length - 3}`}</AvatarGroupCount>}
  overflowAccessibilityLabel={`${members.length - 3} more people`}
>
  {members.slice(0, 3).map((m) => <Avatar src={m.photo} name={m.name} />)}
</AvatarGroup>

// An account menu: the avatar in a ghost icon button.
<DropdownMenu trigger={<Button variant="ghost" iconOnly class="rounded-full" accessibilityLabel="Account"><Avatar name="Ada Lovelace" accessibilityLabel="" /></Button>}>
  …
</DropdownMenu>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, avatar, avatar_badge, avatar_group, avatar_group_count};

avatar().src(photo_url).name("Ada Lovelace").size(Size::Lg)

avatar_group()
    .size(Size::Sm)
    .total(8)
    .overflow(avatar_group_count().child("+5"))
    .child(avatar().name("Ada Lovelace"))
    .child(avatar().name("Grace Hopper"))
    .child(avatar().name("Alan Turing"))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `avatar-size-xs`, `avatar-size-sm`, `avatar-size-md`, `avatar-size-lg`, `avatar-radius`, `avatar-fallback`, `avatar-fallback-foreground`, `avatar-fallback-font-size-xs`, `avatar-fallback-font-size-sm`, `avatar-fallback-font-size-md`, `avatar-fallback-font-size-lg`, `avatar-badge`, `avatar-badge-foreground`, `avatar-badge-size-xs`, `avatar-badge-size-sm`, `avatar-badge-size-md`, `avatar-badge-size-lg`, `avatar-ring`, `avatar-ring-width`, `avatar-group-overlap-xs`, `avatar-group-overlap-sm`, `avatar-group-overlap-md`, `avatar-group-overlap-lg`.

## Full spec

[docs/components/avatar.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/avatar.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
