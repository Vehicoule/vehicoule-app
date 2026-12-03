<!-- Generated from docs/components/selection-bar.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# SelectionBar

## Usage

- Acting on several items at once: rows checked in a [DataTable](data-table.md) or a [Table](table.md), files in a
  grid, messages in a list. The bar appears with the first selected item and goes with the last.
- The count tells the user the selection is still there after scrolling; its "×" (or Escape in the bar) clears it.
- Search terms: selection bar, bulk actions, batch actions, bulk edit bar, selection toolbar, contextual action bar,
  floating action bar, multi-select actions.

## When not to use

| Need | Use instead |
|---|---|
| Actions on one item | A row's own buttons, a `DropdownMenu` on the row, a context menu |
| A page's or a panel's permanent actions | Buttons in the page's header, or `nsh/base`'s `Toolbar` with ghost `Button`s |
| A message after the action ("3 archived", with Undo) | [Toast](toast.md) |
| Confirming a destructive action | [AlertDialog](alert-dialog.md), opened from the bar's action |
| Formatting a selection of text | The editor's own toolbar (`nsh/base`'s editors) |

## API

### Components

| Component | TSX | Rust | What it is |
|---|---|---|---|
| `SelectionBar` | `<SelectionBar>` | `selection_bar()` | The floating bar: the count, its "×", the actions |
| `SelectionBarAction` | `<SelectionBarAction>` | `selection_bar_action()` | An action: an icon and a label, or the icon alone |
| `SelectionBarSeparator` | `<SelectionBarSeparator>` | `selection_bar_separator()` | A line between runs of actions |

An overflow (⋯) menu is a [DropdownMenu](dropdown-menu.md) whose `trigger` is a `SelectionBarAction` (see Examples);
any `Button` works as an action too (a filled "Merge").

### `SelectionBar`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `count` | `count` | `number` (`u32`) | `0` | How many items are selected |
| `open` | `open` | `boolean` | `count > 0` | Shown; left out, while `count` is above 0. Set it for a selection mode that shows the bar with nothing selected yet |
| `label` | `label` | `string` | "{count} selected" | What the count says ("3 tasks selected"); left out, the library's words (`labels`' `count-selected`, its `{count}` replaced) |
| `placement` | `placement` | `"window"` \| `"container"` (`SelectionBarPlacement`) | `"window"` | Where it floats: the bottom centre of the window, or of its parent (the view it is a child of, which it floats over) |
| `size` | `size` | `Size` | `"md"` | The actions' and the "×"'s size (Button's heights), the count's type |
| `appearance` | `appearance` | `"light"` \| `"dark"` (`ThemeAppearance`) | The app's | Draws the bar in these values whatever the app's appearance: `"dark"` for a dark bar on a light page |
| `accessibilityLabel` | `accessibility_label` | `string` | The count's words | What screen readers call the toolbar |
| `children` | `.child(..)` | `SelectionBarAction`s, `SelectionBarSeparator`s, `DropdownMenu`s, `Button`s | — | The actions |
| `class` / `style` | `class` / `style` | | | The bar (its surface), merged last |
| `countClass` / `countStyle` | `count_class` / `count_style` | | | The count's text |
| `clearClass` / `clearStyle` | `clear_class` / `clear_style` | | | The "×" |

### `SelectionBar` events

| TSX | Rust | Description |
|---|---|---|
| `onClear()` | `SelectionBarEvent::Clear` | The user asks to clear the selection: the "×", or Escape while the keyboard focus is in the bar (and no menu of the bar is open). The app empties its selection (and, from the keyboard, may move the focus back to the list: the bar goes, and the focus with it). Escape in the list is the app's to hear (Decisions 9) |
| `onInsetChange({ inset })` | `SelectionBarEvent::InsetChange(f32)` | The room the bar covers at the bottom of its window or container changed: from that edge to the bar's top (its height, `selection-bar-offset` and, in the window, the safe area), `0` once it is gone. Give the scrolling content as much room at its end, so its last rows can scroll above the bar |

### `SelectionBarAction`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `label` | `label` | `string` | — | Its words: shown beside the icon, or its tooltip and its name when the icon shows alone |
| `icon` | `icon` | `IconName` | — | An icon before the label (the library's names) |
| `iconEnd` | `icon_end` | `IconName` | — | An icon after the label (`chevron-down` on a menu's trigger) |
| `iconOnly` | `icon_only` | `boolean` | `false` | Always the icon alone (a trash can), the label in its tooltip |
| `variant` | `variant` | `"default"` \| `"destructive"` (`SelectionBarActionVariant`) | `"default"` | `destructive`: the label and icon in the destructive color, a destructive tint under the pointer |
| `size` | `size` | `Size` | The bar's | Its size. Give the bar's `size` to an action in a menu's `trigger`, which is made where the app writes it and does not see the bar (it then also keeps its label when the bar shows icons alone: make it `iconOnly`) |
| `disabled` | `disabled` | `boolean` | `false` | Cannot be pressed (an action that does not apply to every selected item) |
| `loading` | `loading` | `boolean` | `false` | Its action is running (Button's) |
| `accessibilityLabel` | `accessibility_label` | `string` | `label` | What screen readers say, when it should differ from `label` |
| `accessibilityHint` | `accessibility_hint` | `string` | — | What pressing it does, for screen readers |
| `class` / `style` | `class` / `style` | | | The button (the action's root), merged last |
| `labelClass` / `labelStyle`, `iconClass` / `iconStyle` | | | | Button's parts |

Event: `onPress(e)` (`SelectionBarActionEvent::Press(PressEvent)`, `.on_press(move |_: &_| ..)`), never while
disabled or loading, with [Button](button.md)'s `PressEvent` (`clickCount`, `pointerType`: `null` from the
keyboard, ...). Left out, `size` is the
bar's, so a bar's actions always match.

### `SelectionBarSeparator`

No props but `class` / `style`: a vertical line between runs of actions, `nsh/base`'s `ToolbarSeparator`.

### Parts

| Part | What | Customize with |
|---|---|---|
| bar | The surface: fill, edge, corners, shadow, padding | `class` / `style` |
| `count` | The count's text | `countClass` / `countStyle` |
| `clear` | The "×" (a ghost icon-only `Button`) | `clearClass` / `clearStyle` |
| action | A `SelectionBarAction`'s button, its `label` and `icon` parts | The action's `class`, `labelClass`, `iconClass` |

## Examples

TSX:

```tsx
import { signal } from "nsh";
import {
  DataTable,
  DropdownMenu,
  DropdownMenuItem,
  SelectionBar,
  SelectionBarAction,
  SelectionBarSeparator,
} from "nsh-longbridge";

const picked = signal<string[]>([]);
const inset = signal(0);

<View class="h-[420px]">
  {/* Escape in the table is the page's: it clears the selection there too. */}
  <View
    class="flex-1"
    style={{ marginBottom: inset() }}
    onKeyDown={(e) => {
      if (e.key === "Escape" && picked().length > 0) picked.set([]);
    }}
  >
    <DataTable
      class="flex-1"
      accessibilityLabel="Tasks"
      columns={columns}
      data={tasks()}
      checkboxColumn
      checkedRows={tasks().map((t) => picked().includes(t.id))}
      onCheckedChange={({ row, checked }) => toggle(tasks()[row].id, checked)}
      onCheckedAllChange={({ checked }) => picked.set(checked ? tasks().map((t) => t.id) : [])}
    />
  </View>
  <SelectionBar
    placement="container"
    count={picked().length}
    onClear={() => picked.set([])}
    onInsetChange={(e) => inset.set(e.inset)}
  >
    <SelectionBarAction icon="tag" label="Tags" onPress={tag} />
    <SelectionBarAction icon="user" label="Assign" onPress={assign} />
    <SelectionBarAction icon="archive" label="Archive" onPress={archive} />
    <SelectionBarSeparator />
    <SelectionBarAction icon="trash-2" iconOnly variant="destructive" label="Delete" onPress={confirmDelete} />
    <DropdownMenu placement="top" align="end" trigger={<SelectionBarAction icon="ellipsis" iconOnly label="More" />}>
      <DropdownMenuItem onSelect={duplicate}>Duplicate</DropdownMenuItem>
      <DropdownMenuItem onSelect={exportCsv}>Export as CSV</DropdownMenuItem>
    </DropdownMenu>
  </SelectionBar>
</View>

// A dark bar at the bottom of the window, its own words, one filled action.
<SelectionBar appearance="dark" count={n()} label={`${n()} contacts selected`} onClear={clear}>
  <SelectionBarAction icon="chevron-down" label="Add to group" onPress={openGroups} />
  <Button size="md" onPress={merge}>Merge</Button>
</SelectionBar>
```

With NSH 0.7.0, write a string child inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)); an action's
words are its `label`, a prop, so they need nothing.

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    IconName, SelectionBarActionVariant, SelectionBarPlacement, selection_bar,
    selection_bar_action, selection_bar_separator,
};

let picked = signal(Vec::<u32>::new());
let inset = signal(0.0_f32);

selection_bar()
    .placement(SelectionBarPlacement::Container)
    .count(move || picked.with(|p| p.len() as u32))
    .on_clear(move || picked.set(Vec::new()))
    .on_inset_change(move |v: &f32| inset.set(*v))
    .child(selection_bar_action().icon(IconName::Archive).label("Archive").on_press(move |_: &_| archive()))
    .child(selection_bar_separator())
    .child(
        selection_bar_action()
            .icon(IconName::Trash2)
            .icon_only(true)
            .variant(SelectionBarActionVariant::Destructive)
            .label("Delete")
            .on_press(move |_: &_| delete()),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `selection-bar`, `selection-bar-foreground`, `selection-bar-border`, `selection-bar-separator`, `selection-bar-radius`, `selection-bar-padding`, `selection-bar-gap`, `selection-bar-shadow`, `selection-bar-offset`, `selection-bar-fade`, `selection-bar-action-destructive-foreground`, `selection-bar-action-destructive-hover`, `selection-bar-duration`, `selection-bar-animate`.

## Full spec

[docs/components/selection-bar.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/selection-bar.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
