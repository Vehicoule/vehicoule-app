<!-- Generated from docs/components/command.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Command

## Usage

- A palette of an app's commands, opened with ⌘K (Ctrl+K elsewhere) or a "Search…" button: go to a page, run an
  action, switch a theme, with the shortcut each command also has.
- A searchable list of actions inside a page or a panel: a "Go to" panel, a list of recent files, a menu of
  integrations to add.
- Results the app finds itself as the user types (a server's search): `filterable={false}` and `loading`.
- Search terms: command palette, command menu, command bar, quick open, go to anything, spotlight, launcher, ⌘K,
  Ctrl+K, cmdk, searchable menu, action search.

## When not to use

| Need | Use instead |
|---|---|
| A value a form submits, typed to filter (a country, a framework) | [Combobox](combobox.md) |
| A value from a fixed set, shown in a trigger | [Select](select.md) (`searchable` for a long one) |
| A few commands a button opens | [DropdownMenu](dropdown-menu.md) |
| The actions of a row or an area, at the pointer | [ContextMenu](context-menu.md) |
| A search of the app's content shown in a page of results | An [Input](input.md) and the app's own list |

## API

### `Command`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `items` | `items` | `CommandItem[]` / `Vec<CommandItem>` | `[]` | The commands, in order: `{ id, label, keywords?, group?, shortcut?, disabled?, checked? }` (`nsh/base`'s type) |
| `query` | `query` | `string \| null` / `Prop<Option<SharedString>>` | Uncontrolled | The query (controlled); the app sets it in `onQueryChange` |
| `defaultQuery` | `default_query` | `string` | — | The query at first while uncontrolled |
| `searchable` | `searchable` | `boolean` | `true` | A search bar above the rows; without it every item shows and the command is one stop of Tab, letters highlighting by typeahead |
| `filterable` | `filterable` | `boolean` | `true` | The query filters the items; `false` for results the app finds itself (`items`, `loading`), told by `onQueryChange` |
| `placeholder` | `placeholder` | `string` | "Search" (`labels`) | What the empty search field shows, and its name for screen readers ("Type a command or search…") |
| `autoFocus` | `auto_focus` | `boolean` | `false` | The search field takes the keyboard focus once shown; a `CommandDialog` focuses it without it |
| `loading` | `loading` | `boolean` | `false` | A search is under way: a spinner at the search bar's end, no empty state, the list busy for screen readers |
| `separator` | `separator` | `boolean` | `true` | A separator between two groups shown |
| `size` | `size` | `Size` | `"md"` | The rows' height, text and icons, and the search bar's: DropdownMenu's sizes |
| `empty` | `empty` | element (slot) | "No items found." (`labels`) | What shows while no item does (not while `loading`) |
| `header` | `header` | element (slot) | — | What shows above the search bar: a title, a breadcrumb |
| `footer` | `footer` | element (slot) | — | What shows below the rows: the keys' hints, a count |
| `renderItem` | `render_item` | `(entry: CommandEntry) => element` / `Renderer<CommandEntry>` | — | A row's content in place of its label (an icon and the label); the library still draws the row, the shortcut and the check. `entry` is what the item is (`id`, `label`, `keywords`, `group`, `shortcut`, `shortcutLabel`, `disabled`, `checked`), never its state |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call the list of commands |
| `class` / `style` | `class` / `style` | | | The root: the surface; its width (`w-[450px]`, `max-w-[640px]`) |
| `searchBarClass` / `searchBarStyle` | `search_bar_class` / `search_bar_style` | | | The search bar: the magnifier, the field, the spinner, the line under them |
| `searchClass` / `searchStyle` | `search_class` / `search_style` | | | The search field: `searchStyle` (text styles too: `color`, `fontSize`, `placeholderColor`) is merged after the library's look |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The search bar's magnifier |
| `listClass` / `listStyle` | `list_class` / `list_style` | | | The list, the scroll view of the rows (`maxHeight`) |
| `itemClass` / `itemStyle` | `item_class` / `item_style` | | | Each row: `itemStyle` is merged after the menu row's look and wins; `itemClass` follows the library's highlight classes |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | Each group heading |
| `separatorClass` / `separatorStyle` | `separator_class` / `separator_style` | | | Each separator between groups |
| `shortcutClass` / `shortcutStyle` | `shortcut_class` / `shortcut_style` | | | Each row's shortcut |

Not exposed, though `nsh/base` has them: `searchAccessibilityLabel` (the placeholder names the field, Select's
Decisions 8), `searchPrefix` / `searchSuffix` (the library's magnifier and spinner), `renderGroup` (a heading shows
its group's name), `groupClass` / `groupStyle` (named `labelClass` / `labelStyle`, as Select's and Combobox's group
headings; Decisions 9 on its type).

### `CommandItem` and `CommandEntry`

`nsh/base`'s types, re-exported by this library (as `SelectItem`); the generated TypeScript declarations declare them
too, so a TSX app imports them from `nsh-longbridge`.

| Field | Type | Meaning |
|---|---|---|
| `id` | `string` | What `onSelect` and `onHighlightChange` report: the app's, unique among the items, never its label |
| `label` | `string` | What the row shows, what screen readers say, and what the query and typeahead match |
| `keywords` | `string[]` | More words the query matches (synonyms, an English name for a translated label) |
| `group` | `string` | Its section: adjacent items of one group show under a heading with this name |
| `shortcut` | `string` | The keystroke that runs the same command, as `keymap` names it (`"mod+shift+p"`), for its row to show; the app binds it itself |
| `disabled` | `boolean` | It cannot be chosen: the keys pass over it, a press does nothing, it is dimmed |
| `checked` | `boolean` | It is the one in effect (a theme, a language): a check at its row's end, `checked` for screen readers |

`CommandEntry`, what `renderItem` gets, has the same fields and `shortcutLabel`, the shortcut as the platform writes it.

### `Command` events

| TSX | Rust (`CommandEvent`) | Payload | When |
|---|---|---|---|
| `onSelect` | `Select(SharedString)` | `{ id: string }` | The user chose an item: Return, a press (Space without a search field) |
| `onHighlightChange` | `HighlightChange(Option<SharedString>)` | `{ highlighted: string \| null }` | The highlight moved: the keys, the pointer, a new query or new items, the ref's `highlight` |
| `onQueryChange` | `QueryChange(SharedString)` | `{ query: string }` | The user typed, or Escape cleared the query |
| `onCancel` | `Cancel` | — | Escape with an empty query: close what holds the command (a `CommandDialog` closes itself) |

`nsh/base`'s events, forwarded as they are (E6).

### `Command` ref

TSX: `ref={palette}` gives a `CommandRef`; Rust: a `ComponentRef<Command>`, whose `api::<CommandApi>()` has the
methods, `nsh/base`'s.

| Method | Notes |
|---|---|
| `focus()` | Moves the keyboard focus to the search field (without one, to the command) |
| `highlight(id)` | Highlights the item of `id` and scrolls it into view; an item not shown, a disabled one or an unknown id does nothing and is logged (M3) |
| `matchedCount()` | How many items the query shows, disabled ones included (`0` before the command is made) |

### `CommandDialog`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `open` / `defaultOpen` | `open` / `default_open` | `boolean` | Uncontrolled / `false` | Its open state, as Dialog's; the app opens it from its shortcut or a button |
| `closeOnEscape` | `close_on_escape` | `boolean` | `true` | Escape with an empty query closes it (Escape with a query clears the query first); either way `onCancel` hears it |
| `closeOnBackdropPress` | `close_on_backdrop_press` | `boolean` | `true` | A press on the overlay closes it; either way `onCancel` hears it |
| `closeOnSelect` | `close_on_select` | `boolean` | `true` | Choosing a command closes it: `onOpenChange({ open: false, reason: "select" })` after the command's `onSelect` |
| `accessibilityLabel` | `accessibility_label` | `string` | "Command palette" (`labels`) | Its name for screen readers |
| `class` / `style` | `class` / `style` | | | The panel, after its own look (no padding, no gap, its content clipped: classes, so the app's `class` can pad it): its width (`max-w-[640px]`) |
| children | `children` | elements | — | A `Command`, made on each opening |

Its events are Dialog's (`DialogEvent`): `onOpenChange({ open, reason })`, `onOpen`, `onClose`, `onCancel`, with
`"select"` as a reason when a choice closed it.

### Parts

| Part | What | Customize with |
|---|---|---|
| root | The surface (none in a dialog or a popup) | `class` / `style` |
| search bar | The row of the magnifier, the field and the spinner, with its line | `searchBarClass` / `searchBarStyle` |
| search | The text field | `searchClass` / `searchStyle` |
| icon | The magnifier | `iconClass` / `iconStyle` |
| list | The scroll view of the rows | `listClass` / `listStyle` |
| item | Each row | `itemClass` / `itemStyle`, `renderItem` |
| label | Each group heading | `labelClass` / `labelStyle` |
| separator | Each separator between groups | `separatorClass` / `separatorStyle` |
| shortcut | Each row's shortcut | `shortcutClass` / `shortcutStyle` |
| empty | What shows while no item does | `empty` |
| header / footer | Above the search bar / below the rows | `header` / `footer` |
| panel (`CommandDialog`) | The dialog's panel | `CommandDialog`'s `class` / `style` |

## Examples

```tsx
import { keymap, signal } from "nsh";
import { Command, CommandDialog, type CommandItem } from "nsh-longbridge";

const items: CommandItem[] = [
  { id: "calendar", label: "Calendar", group: "Suggestions" },
  { id: "emoji", label: "Search Emoji", group: "Suggestions" },
  { id: "calculator", label: "Calculator", group: "Suggestions", disabled: true },
  { id: "profile", label: "Profile", group: "Settings", keywords: ["account"], shortcut: "mod+p" },
  { id: "billing", label: "Billing", group: "Settings", shortcut: "mod+b" },
  { id: "settings", label: "Settings", group: "Settings", shortcut: "mod+s" },
];

// On the page.
<Command
  class="max-w-[450px]"
  items={items}
  placeholder="Type a command or search…"
  accessibilityLabel="Commands"
  onSelect={({ id }) => run(id)}
/>

// A ⌘K palette: the app opens it from its shortcut and closes it as asked.
const open = signal(false);
keymap.bind("mod+k", () => open.set(true));

<CommandDialog open={open()} onOpenChange={({ open: next }) => open.set(next)}>
  <Command items={items} placeholder="Type a command or search…" onSelect={({ id }) => run(id)} />
</CommandDialog>
```

Rows with an icon, results from a server, a theme that is checked:

```tsx
<Command
  items={items}
  renderItem={(entry) => (
    <View class="flex-row items-center gap-2">
      <Icon name={iconOf(entry.id)} />
      <Text class="truncate">{entry.label}</Text>
    </View>
  )}
/>

<Command
  items={results()}
  filterable={false}
  loading={searching()}
  query={query()}
  onQueryChange={({ query }) => search(query)}
  empty={<Text>No pages match.</Text>}
/>

<Command
  items={themes.map((t) => ({ id: t.id, label: t.name, checked: t.id === theme() }))}
  onSelect={({ id }) => theme.set(id)}
/>
```

With NSH 0.7.0, a string child (`empty`'s `<Text>`) is written as shown ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{CommandItem, DialogEvent, command, command_dialog};

let open = signal(false);
let items = vec![
    CommandItem::new("calendar", "Calendar").group("Suggestions"),
    CommandItem::new("profile", "Profile")
        .group("Settings")
        .keywords(["account"])
        .shortcut("mod+p"),
];

command_dialog()
    .open(move || Some(open.get()))
    .on_open_change(move |e: &DialogEvent| {
        if let DialogEvent::OpenChange(next, _) = e {
            open.set(*next);
        }
    })
    .child(
        command()
            .items(items)
            .placeholder("Type a command or search…")
            .on_select(move |id: &SharedString| run(id)),
    )
```

`nsh/base` exports a `Command`, a `CommandItem` and a `CommandEntry` too (the last two the same types); an app using
both components renames one.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `command-icon-foreground`, `command-empty-foreground`, `command-list-max-height`, `command-search-padding-y`, `command-dialog-search-padding-y`, `command-shadow`.

## Full spec

[docs/components/command.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/command.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
