<!-- Generated from docs/components/toggle-group.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# ToggleGroup

## Usage

- One of a few options shown as buttons, applied at once: text alignment, list or grid view, light / dark / system,
  a density, a chart's period. `multiple`: several independent options in one row (bold, italic, underline).
- Search terms: toggle group, segmented control, segmented buttons, button group, radio buttons as buttons, view
  switcher, alignment buttons.

## When not to use

| Need | Use instead |
|---|---|
| Switching between views of a page, each with its content | [Tabs](tabs.md) |
| One of a set in a form, with labels and descriptions | [RadioGroup](radio-group.md) |
| Many options | [Select](select.md) |
| Buttons that act, not options | Buttons in `nsh/base`'s `Toolbar` |
| One option on or off | [Toggle](toggle.md) |
| The system's segmented control on phones | `nsh/mobile`'s `SegmentedControl` |

## API

### Components

| Component | TSX | Rust | What it is |
|---|---|---|---|
| `ToggleGroup` | `<ToggleGroup>` | `toggle_group()` | The row and its value |
| `ToggleGroupItem` | `<ToggleGroupItem>` | `toggle_group_item()` | One option |

`nsh/base` exports a `ToggleGroup` too; an app using both renames one.

### `ToggleGroup`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `multiple` | `multiple` | `boolean` | `false` | Several values; without it one value at most. Read when made: with `role`, it decides whether the row is built on `nsh/base`'s toolbar or its radio group |
| `value` | `value` | `string[]` / `Prop<Option<Vec<SharedString>>>` | Uncontrolled | The pressed items' values (controlled): one at most without `multiple`. The app sets it in `onChange` |
| `defaultValue` | `default_value` | `string[]` | `[]` | The first value while uncontrolled |
| `variant` | `variant` | `"default"` \| `"outline"` (`ToggleVariant`) | `"default"` | The items' look ([Toggle](toggle.md)'s variants) |
| `size` | `size` | `Size` | `"md"` | The items' height, type and icon |
| `spacing` | `spacing` | `number` | `0` | The gap between items in `spacing` units (`2` is 8); `0` joins them into one shape |
| `disabled` | `disabled` | `boolean` | `false` | Every item disabled; or'ed with an enclosing `Field`'s or `FieldSet`'s |
| `invalid` | `invalid` | `boolean` | `false` | The app's checks reject the value (a required choice left empty): the items' edges and rings (States), and announced; or'ed with an enclosing `Field`'s |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call the set ("Text alignment") |
| `role` | `role` | `AccessibilityRole \| null` | `null` (a `group` when named) | The root's role. `"radiogroup"`, for a group without `multiple` that always has one value (a filter, a view mode): a radio group and its items radios; see Accessibility. Ignored with `multiple`. Another role is the root's, as on a view. Read when made |
| `children` | `.child(..)` | `ToggleGroupItem`s | — | The items, direct children for the joined look |
| `class` / `style` | `class` / `style` | | | The root (the group around the row), merged last |

Event: `onChange({ value })` (`ToggleGroupEvent::Change(Vec<SharedString>)`, `#[args(value)]`), when the user presses
an item and the value changes (NSH's event name, as the conventions ask). A group that must always have one
value (a segmented control) ignores `[]` (see Examples).

### `ToggleGroupItem`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `string` | — | Its value, unique in its group |
| `disabled` | `disabled` | `boolean` | `false` | This item disabled |
| `accessibilityLabel` | `accessibility_label` | `string` | — | Its name when its content is an icon alone: required then |
| `children` | `.child(..)` | string, elements | — | An icon (the app's), a word, or both, each in a `label` part |
| `class` / `style`, `labelClass` / `labelStyle` | | | | As Toggle's |

No events of its own: the group reports `onChange`. No `variant` or `size` of its own: the group always sets them, so
the items of a row always match.

### Parts

| Part | What | Customize with |
|---|---|---|
| root | A group around `nsh/base`'s toggle group (the row): its name and shape | `ToggleGroup`'s `class` / `style` |
| item | `nsh/base`'s toggle | `ToggleGroupItem`'s `class` / `style` |
| `label` | A text wrapping each of an item's children | `labelClass` / `labelStyle` |

## Examples

TSX:

```tsx
import { signal } from "nsh";
import { Icon } from "nsh-icon";
import { AlignCenter, AlignLeft, AlignRight, Bold, Italic, Monitor, Moon, Sun, Underline } from "nsh-icon-lucide";
import { ToggleGroup, ToggleGroupItem } from "nsh-longbridge";

// One value, always one: a press on the pressed item asks for [], which the app ignores.
const appearance = signal("system");

<ToggleGroup
  variant="outline"
  size="sm"
  value={[appearance()]}
  onChange={({ value }) => value[0] && appearance.set(value[0])}
  accessibilityLabel="Appearance"
>
  <ToggleGroupItem value="light" accessibilityLabel="Light"><Icon icon={Sun} size={14} /></ToggleGroupItem>
  <ToggleGroupItem value="dark" accessibilityLabel="Dark"><Icon icon={Moon} size={14} /></ToggleGroupItem>
  <ToggleGroupItem value="system" accessibilityLabel="System"><Icon icon={Monitor} size={14} /></ToggleGroupItem>
</ToggleGroup>

// Several values, uncontrolled, items apart.
<ToggleGroup multiple spacing={2} defaultValue={["bold"]} accessibilityLabel="Text style">
  <ToggleGroupItem value="bold" accessibilityLabel="Bold"><Icon icon={Bold} size={16} /></ToggleGroupItem>
  <ToggleGroupItem value="italic" accessibilityLabel="Italic"><Icon icon={Italic} size={16} /></ToggleGroupItem>
  <ToggleGroupItem value="underline" accessibilityLabel="Underline"><Icon icon={Underline} size={16} /></ToggleGroupItem>
</ToggleGroup>

// Words
<ToggleGroup variant="outline" value={[density()]} onChange={({ value }) => value[0] && density.set(value[0])} accessibilityLabel="Density">
  <ToggleGroupItem value="compact">Compact</ToggleGroupItem>
  <ToggleGroupItem value="default">Default</ToggleGroupItem>
  <ToggleGroupItem value="comfortable">Comfortable</ToggleGroupItem>
</ToggleGroup>
```

With NSH 0.7.0, write a string child inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, ToggleVariant, toggle_group, toggle_group_item};

let align = signal(SharedString::from("left"));

toggle_group()
    .variant(ToggleVariant::Outline)
    .size(Size::Sm)
    .value(move || Some(vec![align.get()]))
    .on_change(move |value: &Vec<SharedString>| {
        if let Some(v) = value.first() {
            align.set(v.clone());
        }
    })
    .accessibility_label("Text alignment")
    .child(toggle_group_item().value("left").accessibility_label("Align left").child(align_left_icon()))
    .child(toggle_group_item().value("center").accessibility_label("Align center").child(align_center_icon()))
    .child(toggle_group_item().value("right").accessibility_label("Align right").child(align_right_icon()))
```

## Full spec

[docs/components/toggle-group.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/toggle-group.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
