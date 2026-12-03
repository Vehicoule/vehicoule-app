<!-- Generated from docs/components/context-menu.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# ContextMenu

## Usage

- The actions of a list row, a file, a message or a tab, beside the pointer; what can be done to a canvas or an
  editor's selection; a desktop app's rows, which are expected to answer the secondary button.
- Search terms: context menu, right-click menu, secondary click menu, long-press menu, contextual menu, popup menu.

A context menu is hidden until asked for: what it offers must also be reachable another way (a row's "…" button
with the same items in a `DropdownMenu`, a toolbar, the keys).

## When not to use

| Need | Use instead |
|---|---|
| A menu a visible button opens | [DropdownMenu](dropdown-menu.md) |
| The system's own context menu (iOS's lifted preview, Android's popup menu) | `nsh/base`'s `ContextMenu` with `items` |
| A data table's rows and cells | [DataTable](data-table.md)'s `onContextMenu`, with the app's menu |
| Content that is not a list of commands | [Popover](popover.md) |
| A text field's Cut / Copy / Paste | Nothing: the platform's own menu is kept |

## API

| Component | TSX | Rust | What it is |
|---|---|---|---|
| `ContextMenu` | `<ContextMenu>` | `context_menu()` | The menu: what it is about (`trigger`), its popup, its items |

Its items are [DropdownMenu](dropdown-menu.md)'s parts, unchanged: `DropdownMenuItem`,
`DropdownMenuCheckboxItem`, `DropdownMenuRadioGroup`, `DropdownMenuRadioItem`, `DropdownMenuLabel`,
`DropdownMenuSeparator`, `DropdownMenuShortcut`, `DropdownMenuGroup`, `DropdownMenuSub`,
`DropdownMenuSubTrigger` (Decisions 1). Coming from a part-based API: `<ContextMenuTrigger>{x}</ContextMenuTrigger>`
is `trigger={x}`, `<ContextMenuContent className>`'s children are `ContextMenu`'s and its class `contentClass`, and
`ContextMenuItem` and the other items are the `DropdownMenu…` parts.

### `ContextMenu`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `trigger` | `trigger` | element (slot) | — | What the menu is about: any element (a row, a card, an area). The secondary button on it or a finger held on it opens the menu; its own presses go on |
| `children` | `.child(..)` | items | — | The items (`DropdownMenu`'s parts, and the app's own views), made on each opening |
| `open` | `open` | `boolean` / `Prop<Option<bool>>` | Uncontrolled | Controlled: the app owns it and changes it in `onOpenChange`. Set true by the app with no request from the trigger, the menu opens below the trigger with its first enabled item focused |
| `disabled` | `disabled` | `boolean` | `false` | No menu: the secondary button and a held finger do nothing here (on the web the browser's own menu shows) |
| `size` | `size` | `Size` | `"md"` | The items' height, type, icon and padding ([DropdownMenu](dropdown-menu.md)'s sizes) |
| `contentClass` / `contentStyle` | `content_class` / `content_style` | | | The popup (or sheet) surface, as `DropdownMenu`'s: `contentStyle` is merged after the library's look and wins (`{ width: 224 }`); `contentClass` adds (`w-56`) but does not override the surface's fill, edge, corners, padding and shadow, an inline look (Decisions 5) |
| `class` / `style` | `class` / `style` | | | The root (`nsh/base`'s wrapper around the trigger): layout only |

There is no `placement` or `align`: the popup goes where the pointer is.

### Events

| TSX | Rust (`ContextMenuEvents`) | Payload | When |
|---|---|---|---|
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }` (`nsh/base`'s `OpenChangeReason`: `"contextMenu"`, `"longPress"`, `"pressOutside"`, `"backdropPress"`, `"cancel"`, `"select"`) | The user asks to open or close it, before the state changes |
| `onOpen` | `Open` | — | It is shown (a sheet once it came in) |
| `onClose` | `Close` | — | It is gone (after its exit), whoever closed it |
| `onCancel` | `Cancel` | — | The user tried to close it without choosing (Escape or back, a press outside or on the backdrop), whether or not it closed |
| `onPosition` | `Position(placement, bounds, available)` | `{ placement, bounds, available }` | As a popup, it was placed: the side of the pointer it went on (`Placement`), its frame in the root view, the room on that side. Not sent for a sheet |
| `onCloseAutoFocus` | `CloseAutoFocus` | — | The keyboard focus in it goes back as it closes (Escape or back, an item chosen, the app closing it; not a press outside): to the trigger, unless a ref's `focus()` here moves it elsewhere. The library's, as `DropdownMenu`'s (dropdown-menu.md, "Where the focus goes as it closes") |

`onCancel` and `onPosition` are `nsh/base`'s `ContextMenu`'s, under their names, with their payloads and timing
(api-design.md A1, E6), as `Popover` passes on its own. `nsh/base`'s iOS-only `onSelect({ id })` and
`onPreviewPress` belong to the system menu, which this component does not show (NSH gaps 2).

The Rust enum is `ContextMenuEvents`, as `nsh/base`'s: `ContextMenuEvent` is NSH's own `onContextMenu` payload.

### Parts

| Part | On | Customize with |
|---|---|---|
| content | The popup or sheet | `contentClass` / `contentStyle` |
| items | Each item | The item's own `class` / `style` and parts ([DropdownMenu](dropdown-menu.md)) |

## Examples

```tsx
import { keymap, Text, View } from "nsh";
import {
  ContextMenu, DropdownMenuItem, DropdownMenuSeparator, DropdownMenuShortcut, DropdownMenuSub,
  DropdownMenuSubTrigger,
} from "nsh-longbridge";

<ContextMenu
  contentClass="w-52"
  trigger={
    <View class="rounded-md border border-border p-3">
      <Text>Q3 roadmap.pdf</Text>
    </View>
  }
>
  <DropdownMenuItem icon="tag" onSelect={rename}>Rename</DropdownMenuItem>
  <DropdownMenuItem icon="copy" onSelect={duplicate}>
    Duplicate
    <DropdownMenuShortcut>{keymap.label("mod+d")}</DropdownMenuShortcut>
  </DropdownMenuItem>
  <DropdownMenuSub trigger={<DropdownMenuSubTrigger>Move to</DropdownMenuSubTrigger>}>
    <DropdownMenuItem onSelect={() => moveTo("design")}>Design</DropdownMenuItem>
    <DropdownMenuItem onSelect={() => moveTo("archive")}>Archive</DropdownMenuItem>
  </DropdownMenuSub>
  <DropdownMenuSeparator />
  <DropdownMenuItem variant="destructive" icon="trash-2" onSelect={remove}>Delete</DropdownMenuItem>
</ContextMenu>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (Button's G0).

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    MenuItemVariant, context_menu, dropdown_menu_item, dropdown_menu_separator,
};

context_menu()
    .trigger(view().p(px(12.0)).child(text("Q3 roadmap.pdf")))
    .child(dropdown_menu_item().on_select(move || rename()).child("Rename"))
    .child(dropdown_menu_separator())
    .child(
        dropdown_menu_item()
            .variant(MenuItemVariant::Destructive)
            .on_select(move || remove())
            .child("Delete"),
    )
```

## Full spec

[docs/components/context-menu.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/context-menu.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
