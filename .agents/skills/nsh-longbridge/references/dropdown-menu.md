<!-- Generated from docs/components/dropdown-menu.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# DropdownMenu

## Usage

- The actions of an object behind a "More" (`…`) button, an account menu, a "New" button with kinds to create, view
  options (checkbox items), a sort order (radio items), a short list of commands with their shortcuts.
- Search terms: dropdown menu, menu button, overflow menu, more menu, actions menu, kebab menu, popup menu, pull-down
  menu.

## When not to use

| Need | Use instead |
|---|---|
| Choosing a value a form submits, shown in the trigger | [Select](select.md) (its trigger shows the value; the menu's does not) |
| Searching many commands | [Command](command.md) |
| A menu opened by the secondary button or a held finger | [ContextMenu](context-menu.md), with these items |
| Content that is not a list of commands (a form, a preview) | `Popover` |
| The system's own menu (native look, drawn by the OS) | `nsh/base`'s `MenuButton` (iOS and Android draw the system menu; desktops the platform's context menu) |
| The app's menu bar | `nsh/desktop`'s menus |
| Switching views of one page | [Tabs](tabs.md) |

## API

Coming from a part-based API: `<DropdownMenuTrigger asChild>{x}</DropdownMenuTrigger>` is `trigger={x}`;
`<DropdownMenuContent side align className>` is `DropdownMenu`'s `placement`, `align` and `contentClass`, its children
`DropdownMenu`'s; `<DropdownMenuSubTrigger>` goes in `DropdownMenuSub`'s `trigger`, and `<DropdownMenuSubContent>`'s
children are `DropdownMenuSub`'s; `onCheckedChange` / `onValueChange` are `onChange`. Every other part is written as a
child.

### Components

| Component | TSX | Rust | What it is |
|---|---|---|---|
| `DropdownMenu` | `<DropdownMenu>` | `dropdown_menu()` | The menu: its trigger, its popup, its items |
| `DropdownMenuItem` | `<DropdownMenuItem>` | `dropdown_menu_item()` | A command |
| `DropdownMenuCheckboxItem` | `<DropdownMenuCheckboxItem>` | `dropdown_menu_checkbox_item()` | A setting on or off, with a check |
| `DropdownMenuRadioGroup` | `<DropdownMenuRadioGroup>` | `dropdown_menu_radio_group()` | Holds the value of the radio items inside it |
| `DropdownMenuRadioItem` | `<DropdownMenuRadioItem>` | `dropdown_menu_radio_item()` | One choice of its group, with a check |
| `DropdownMenuLabel` | `<DropdownMenuLabel>` | `dropdown_menu_label()` | A heading over a group of items; not an item |
| `DropdownMenuSeparator` | `<DropdownMenuSeparator>` | `dropdown_menu_separator()` | A line between groups |
| `DropdownMenuShortcut` | `<DropdownMenuShortcut>` | `dropdown_menu_shortcut()` | The shortcut at the end of an item: text or `Kbd`s |
| `DropdownMenuGroup` | `<DropdownMenuGroup>` | `dropdown_menu_group()` | A plain view around items, for structure |
| `DropdownMenuSub` | `<DropdownMenuSub>` | `dropdown_menu_sub()` | A submenu: its trigger and its items |
| `DropdownMenuSubTrigger` | `<DropdownMenuSubTrigger>` | `dropdown_menu_sub_trigger()` | The item that opens a submenu, with a chevron |

Every component takes `class` and `style` on its root, merged last.

### `DropdownMenu`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `trigger` | `trigger` | element (slot) | — | What opens it: usually a `Button`. The menu sets its `expanded` / `hasPopup` states, its press and keys, and places the popup against it |
| `children` | `.child(..)` | items | — | The items (any of the parts above, and the app's own views); made on each opening |
| `open` | `open` | `boolean` / `Prop<Option<bool>>` | Uncontrolled | Controlled: the app owns it and changes it in `onOpenChange` |
| `defaultOpen` | `default_open` | `boolean` | `false` | Open at first while uncontrolled |
| `placement` | `placement` | `"top"` \| `"bottom"` \| `"left"` \| `"right"` (`Placement`) | `"bottom"` | The side of the trigger; the other side when only that one has room |
| `align` | `align` | `"start"` \| `"center"` \| `"end"` (`Align`) | `"start"` | Alignment along that side (`nsh/base`'s default; the desktops' pull-down menus start at the trigger's edge) |
| `size` | `size` | `Size` | `"md"` | The items' height, type, icon and padding; see [Variants and sizes](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/dropdown-menu.md#variants-and-sizes) |
| `contentClass` / `contentStyle` | `content_class` / `content_style` | | | The popup (or sheet) surface. `contentStyle` is merged after the library's look and wins (a width, `{ width: 224 }`); `contentClass` is applied before the library's inline look, so it can add (`w-56`) but not override what the look sets (fill, edge, corners, padding, shadow): change those with tokens or `contentStyle` (NSH gaps 1) |
| `class` / `style` | `class` / `style` | | | The root (`nsh/base`'s wrapper around the trigger): layout only |

The distance to the trigger is the `popover-offset` token, not a prop, as Tooltip's.

### `DropdownMenu` events

| TSX | Rust (`DropdownMenuEvent`) | Payload | When |
|---|---|---|---|
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }` (`nsh/base`'s `OpenChangeReason`: `"triggerPress"`, `"pressOutside"`, `"backdropPress"`, `"cancel"`, `"select"`, `"hover"`) | The user asks to open or close it: once per request, before the state changes |
| `onOpen` | `Open` | — | It is shown (a sheet once it came in) |
| `onClose` | `Close` | — | It is gone (after its exit), whoever closed it |
| `onCloseAutoFocus` | `CloseAutoFocus` | — | The keyboard focus in it goes back as it closes (Escape or back, an item chosen, the app closing it; not a press outside): to the trigger, unless a ref's `focus()` here moves it elsewhere (see [Where the focus goes as it closes](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/dropdown-menu.md#where-the-focus-goes-as-it-closes)) |

Passed through from `nsh/base`'s `Menu`, except `onCloseAutoFocus`, the library's (Radix's name, api-design.md A3;
Decisions 16). `onCancel` and `onPosition` are not exposed in P2 (no need yet); they are added under these names when
a need comes.

### `DropdownMenuItem`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `children` | `.child(..)` | text, elements | — | Its content, in order (see [A row's content](#a-rows-content)): an element before the label (an icon, a logo) at the row's start, the label (a string, in a `label` part), then what sits at its end (a `DropdownMenuShortcut`, a `Badge`) |
| `variant` | `variant` | `"default"` \| `"destructive"` (`MenuItemVariant`) | `"default"` | `destructive`: red text and highlight, for deleting or leaving |
| `icon` | `icon` | `IconName` | — | An icon before the label, in `menu-item-icon-foreground` (`destructive` in the destructive variant) |
| `inset` | `inset` | `boolean` | `false` | The label starts where an icon's label would, lining up with the rows that have an icon (checkable ones too) |
| `description` | `description` | `string` / `Prop<Option<SharedString>>` | — | A line under the label that says more about it (what a choice does): muted, smaller, one line cut with an ellipsis. The row grows to its two lines; screen readers read it with the label |
| `disabled` | `disabled` | `boolean` | `false` | Not chosen, skipped by the keys, dimmed |
| `closeOnSelect` | `close_on_select` | `boolean` | `true` | Choosing it closes the menu; `false` keeps it open |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers say and typeahead matches, when the text is not enough |
| `accessibilityDescription` | `accessibility_description` | `string` | — | Read after the name |
| `role` | `role` | `AccessibilityRole` | `"menuitem"` | What it is for screen readers when not a menu item (`nsh/base`'s): `"link"` for one that opens a page |
| `labelClass` / `labelStyle`, `iconClass` / `iconStyle`, `descriptionClass` / `descriptionStyle` | `label_class` …, `icon_class` …, `description_class` … | | | The `label`, `icon` and `description` parts |

Event: `onSelect` (`DropdownMenuItemEvent::Select`, `.on_select(..)`), `nsh/base`'s, when it is chosen (a press,
Return or Space).

#### A row's content

An item's children are its content, placed in their order as Radix places an item's (`<Icon /> Label
<DropdownMenuShortcut />`); every item kind and `DropdownMenuSubTrigger` takes them so:

| Child | Where it goes |
|---|---|
| The label: the first string (or `Text`) child | The `label` part: it takes the room left, one line cut with an ellipsis; the `description`, if any, goes under it, in one column. Without a string child, the first child takes the room left |
| An element before the label | The row's leading part: as large as it is, `menu-item-gap` (4) from the label, centered on the row. It sits in the leading icon's color (`menu-item-icon-foreground`, lit with the row; `destructive` in the destructive variant), which an `Icon` and an app's icon drawn in `currentColor` take, as the `icon` prop's: an icon of the app's own set (`nsh-icon`), a brand or model logo, an `Avatar` |
| What comes after the label | At the row's end, `menu-item-end-gap` (8) from it, in the row's text color: a `DropdownMenuShortcut`, a `Badge`, a `Kbd`, an `Icon`. A later string child sits there too |

An element is placed as it is, in a view of its own (its lane), never in a text, whose line would be the element's
line. `icon` stays the short way to the library's own icons; an icon the library does not draw goes in as a child.

### `DropdownMenuCheckboxItem`

As `DropdownMenuItem` without `variant` and `inset`, plus:

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `checked` | `checked` | `boolean` | `false` | Controlled: the check shows the app's value |
| `description` | `description` | `string` | — | A line under the label, as an item's |
| `icon` | `icon` | `IconName` | — | An icon before the label, at the row's start (as an item's) |
| `indicatorClass` / `indicatorStyle` | `indicator_class` / `indicator_style` | | | The box at the row's end that holds the check |

Event: `onChange({ checked })` (`DropdownMenuCheckboxItemEvent::Change(bool)`, `#[args(checked)]`), the value it asks
for (the opposite of `checked`), as the library's `Checkbox`. `nsh/base` reports `onSelect`; the library turns it into
the requested value. Choosing it closes the menu unless `closeOnSelect={false}`.

### `DropdownMenuRadioGroup` and `DropdownMenuRadioItem`

| Component | TSX | Rust | Type | Description |
|---|---|---|---|---|
| Group | `value` | `value` | `string` | The value of the checked item (controlled) |
| Group | `children` | `.child(..)` | radio items, labels, separators | |
| Item | `value` | `value` | `string` | What choosing it sets the group's value to |
| Item | `disabled`, `closeOnSelect`, `accessibilityLabel`, `icon`, `iconClass` / `iconStyle`, `indicatorClass` / `indicatorStyle` | | | As the checkbox item's |
| Item | `description`, `descriptionClass` / `descriptionStyle` | `description` … | `string` | A line under the label, as an item's: what the choice does (a mode, a model, a plan) |

Event: the group's `onChange({ value })` (`DropdownMenuRadioGroupEvent::Change(SharedString)`), each time an item is
chosen, the checked one too (as Radix's `onValueChange`: choosing the current value again is an answer the app may act
on, a sort applied again). The group provides its value and change through context; each item is `nsh/base`'s
`MenuItem` with `role="menuitemradio"` and `checked = value == group.value`. A radio item outside a group is drawn
unchecked and logs a warning in development builds.

### `DropdownMenuLabel`, `DropdownMenuSeparator`, `DropdownMenuShortcut`, `DropdownMenuGroup`

| Component | Props | Description |
|---|---|---|
| `DropdownMenuLabel` | `children`, `inset` | A heading (`header` for screen readers, named by its text), not an item: not focusable, passed over by the keys and typeahead |
| `DropdownMenuSeparator` | — | `nsh/base`'s `MenuSeparator`, styled: shown with its level's items |
| `DropdownMenuShortcut` | `children` | A text at the end of its item; its children may be `Kbd`s instead (see Examples) |
| `DropdownMenuGroup` | `children` | A view in a column, no look, no role |

### `DropdownMenuSub` and `DropdownMenuSubTrigger`

| Component | TSX | Rust | Type | Default | Description |
|---|---|---|---|---|---|
| Sub | `trigger` | `trigger` | element (slot) | — | A `DropdownMenuSubTrigger`. It follows the app while the menu is open: a TSX trigger that changes shows the new one, and one given or taken away makes the submenu again, in its place among the rows |
| Sub | `children` | `.child(..)` | items | — | Its items, made as it opens |
| Sub | `open` | `open` | `boolean` | Uncontrolled | Controlled, as `nsh/base`'s `Submenu` |
| Sub | `disabled` | `disabled` | `boolean` | `false` | It does not open; its trigger is dimmed |
| Sub | `backLabel` | `back_label` | `string` | "Back" (`labels`) | In a sheet: the text of the row that goes back up |
| Sub | `contentClass` / `contentStyle` | `content_class` / `content_style` | | | The box around its items inside its popup: a width of its own (`w-56`, `{ width: 224 }`), which the popup takes. The surface's look stays the menu's (NSH gaps 3). Not used in a sheet |
| SubTrigger | `children`, `icon`, `inset`, `description`, `descriptionClass` / `descriptionStyle` | | | | As an item's; a `chevron-right` is drawn at its end. A row with the item look, not an item of its own: `DropdownMenuSub` puts it in `nsh/base`'s `trigger` slot as it is, and `nsh/base` makes it the submenu's item (its role, the focus, Right / Return / Space opening the submenu on its first item). A ref the app holds on it focuses it, as an item's ref does |

Event: the sub's `onOpenChange({ open, reason })` (`DropdownMenuSubEvent::OpenChange`), `nsh/base`'s.

In a sheet the library fills `nsh/base`'s `back` slot with a row of the item look: `chevron-left` and `backLabel`.
"Back" is a new word in `labels` (`Label::Back`, key `"back"`), translated as "Loading" is.

### Parts

| Part | On | Customize with |
|---|---|---|
| content | The popup or sheet (`nsh/base`'s popup part) | `contentClass` / `contentStyle` on `DropdownMenu` |
| sub content | The column of a submenu's items inside its popup | `contentClass` / `contentStyle` on `DropdownMenuSub` |
| item root | Each item kind, the label, the separator | `class` / `style` |
| `label` | The text wrapping each string child of an item | `labelClass` / `labelStyle` |
| `description` | The line under an item's label | `descriptionClass` / `descriptionStyle` |
| `icon` | An item's or a sub trigger's leading icon | `iconClass` / `iconStyle` |
| `indicator` | The check box of a checkbox or radio item, at the row's end | `indicatorClass` / `indicatorStyle` |

The indicator is a view of this library's, the row's last child, not `nsh/base`'s indicator view (whose Rust style setter takes a fixed style; Checkbox's
gap 3) nor the content of its `indicator` slot (whose place in the row is `nsh/base`'s: NSH gaps 13).

## Examples

```tsx
import { keymap, signal } from "nsh";
import {
  Badge, Button, DropdownMenu, DropdownMenuCheckboxItem, DropdownMenuGroup, DropdownMenuItem, DropdownMenuLabel,
  DropdownMenuRadioGroup, DropdownMenuRadioItem, DropdownMenuSeparator, DropdownMenuShortcut, DropdownMenuSub,
  DropdownMenuSubTrigger, Kbd,
} from "nsh-longbridge";

const showStatusBar = signal(true);
const position = signal("bottom");

<DropdownMenu
  trigger={<Button variant="outline">Open</Button>}
  contentClass="w-56"
>
  <DropdownMenuLabel>My Account</DropdownMenuLabel>
  <DropdownMenuGroup>
    <DropdownMenuItem onSelect={openProfile}>
      Profile
      <DropdownMenuShortcut>{keymap.label("shift+mod+p")}</DropdownMenuShortcut>
    </DropdownMenuItem>
    <DropdownMenuItem icon="settings" onSelect={openSettings}>
      Settings
      <DropdownMenuShortcut><Kbd>{keymap.label("mod+,")}</Kbd></DropdownMenuShortcut>
    </DropdownMenuItem>
  </DropdownMenuGroup>
  <DropdownMenuSeparator />
  <DropdownMenuSub trigger={<DropdownMenuSubTrigger>Invite users</DropdownMenuSubTrigger>}>
    <DropdownMenuItem onSelect={inviteByEmail}>Email</DropdownMenuItem>
    <DropdownMenuItem onSelect={inviteByMessage}>Message</DropdownMenuItem>
  </DropdownMenuSub>
  <DropdownMenuSeparator />
  <DropdownMenuCheckboxItem checked={showStatusBar()} onChange={({ checked }) => showStatusBar.set(checked)}>
    Status Bar
  </DropdownMenuCheckboxItem>
  <DropdownMenuSeparator />
  <DropdownMenuLabel>Panel Position</DropdownMenuLabel>
  <DropdownMenuRadioGroup value={position()} onChange={({ value }) => position.set(value)}>
    <DropdownMenuRadioItem value="top">Top</DropdownMenuRadioItem>
    <DropdownMenuRadioItem value="bottom">Bottom</DropdownMenuRadioItem>
  </DropdownMenuRadioGroup>
  <DropdownMenuSeparator />
  <DropdownMenuItem variant="destructive" icon="log-out" onSelect={logOut}>Log out</DropdownMenuItem>
</DropdownMenu>

// An icon button's overflow menu, aligned to its end, kept open on a toggle.
<DropdownMenu
  align="end"
  trigger={<Button variant="ghost" iconOnly icon="ellipsis" accessibilityLabel="More actions" />}
>
  <DropdownMenuItem onSelect={rename}>Rename</DropdownMenuItem>
  <DropdownMenuCheckboxItem closeOnSelect={false} checked={pinned()} onChange={({ checked }) => pinned.set(checked)}>
    Pinned
  </DropdownMenuCheckboxItem>
  <DropdownMenuItem variant="destructive" disabled={!canDelete()} onSelect={remove}>Delete</DropdownMenuItem>
</DropdownMenu>

// Free content in a row: an icon of the app's own set or a logo before the label, a badge at the end, a
// description under the label.
import { Icon as AppIcon } from "nsh-icon";
import { Pencil, Pin } from "nsh-icon-lucide";

<DropdownMenu trigger={<Button variant="outline">Actions</Button>}>
  <DropdownMenuItem onSelect={rename}>
    <AppIcon icon={Pencil} size={16} />
    Rename
    <DropdownMenuShortcut>{keymap.label("f2")}</DropdownMenuShortcut>
  </DropdownMenuItem>
  <DropdownMenuItem onSelect={pin}>
    <AppIcon icon={Pin} size={16} />
    Pin
    <Badge variant="secondary">New</Badge>
  </DropdownMenuItem>
  <DropdownMenuSeparator />
  <DropdownMenuRadioGroup value={mode()} onChange={({ value }) => mode.set(value)}>
    <DropdownMenuRadioItem value="fast" description="Answers right away">Fast</DropdownMenuRadioItem>
    <DropdownMenuRadioItem value="thorough" description="Takes longer, checks more">Thorough</DropdownMenuRadioItem>
  </DropdownMenuRadioGroup>
</DropdownMenu>

// Icons at the rows' start, the checks at their end; a wider submenu.
<DropdownMenu trigger={<Button variant="outline">Speed</Button>}>
  <DropdownMenuRadioGroup value={speed()} onChange={({ value }) => speed.set(value)}>
    <DropdownMenuRadioItem icon="activity" value="fast">Fast</DropdownMenuRadioItem>
    <DropdownMenuRadioItem icon="search" value="thorough">Thorough</DropdownMenuRadioItem>
  </DropdownMenuRadioGroup>
  <DropdownMenuSeparator />
  <DropdownMenuSub contentClass="w-64" trigger={<DropdownMenuSubTrigger>More options</DropdownMenuSubTrigger>}>
    <DropdownMenuItem onSelect={openSettings}>Settings</DropdownMenuItem>
  </DropdownMenuSub>
</DropdownMenu>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (Button's G0). The icons named here (`settings`,
`log-out`, `ellipsis`) are lucide names the library adds to `IconName` with this component.

```rust
use nsh_core::{element::key_label, prelude::*};
use nsh_longbridge::{
    button, dropdown_menu, dropdown_menu_checkbox_item, dropdown_menu_item, dropdown_menu_separator,
    dropdown_menu_shortcut, dropdown_menu_sub, dropdown_menu_sub_trigger, ButtonVariant, MenuItemVariant,
};

let status_bar = signal(true);

dropdown_menu()
    .trigger(button().variant(ButtonVariant::Outline).child("Open"))
    .content_class("w-56")
    .child(
        dropdown_menu_item()
            .on_select(move || open_profile())
            .child("Profile")
            .child(dropdown_menu_shortcut().child(key_label("shift+mod+p"))),
    )
    .child(dropdown_menu_separator())
    .child(
        dropdown_menu_sub()
            .trigger(dropdown_menu_sub_trigger().child("Invite users"))
            .child(dropdown_menu_item().child("Email"))
            .child(dropdown_menu_item().child("Message")),
    )
    .child(
        dropdown_menu_checkbox_item()
            .checked(move || status_bar.get())
            .on_change(move |checked: &bool| status_bar.set(*checked))
            .child("Status Bar"),
    )
    .child(dropdown_menu_item().variant(MenuItemVariant::Destructive).child("Log out"))

// Free content: an app's element before the label, a description under it.
dropdown_menu()
    .trigger(button().child("Mode"))
    .child(
        dropdown_menu_item()
            .child(logo()) // the app's element: an image, its own icon
            .child("Large")
            .description("The most capable"),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `menu-padding`, `menu-min-width`, `menu-sub-offset`, `menu-item-height-xs`, `menu-item-height-sm`, `menu-item-height-md`, `menu-item-height-lg`, `menu-item-font-size-xs`, `menu-item-font-size-sm`, `menu-item-font-size-md`, `menu-item-font-size-lg`, `menu-item-padding-x`, `menu-item-gap`, `menu-item-end-gap`, `menu-item-radius`, `menu-item-focus`, `menu-item-focus-foreground`, `menu-item-icon-foreground`, `menu-item-destructive-foreground`, `menu-item-destructive-focus`, `menu-item-description-foreground`, `menu-item-description-focus-foreground`, `menu-item-description-font-size`, `menu-separator`, `menu-shortcut-foreground`, `menu-shortcut-font-size`, `menu-sheet-radius`, `menu-sheet-padding`, `menu-label-foreground`, `menu-label-font-size`, `menu-item-match-font-weight`.

## Full spec

[docs/components/dropdown-menu.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/dropdown-menu.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
