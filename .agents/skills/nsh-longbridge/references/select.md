<!-- Generated from docs/components/select.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Select

## Usage

- A choice from a fixed set that a form submits: a country, a time zone, a currency, a theme, a sort order, a page
  size. More than about five options, or too little room for a `RadioGroup`.
- A long fixed set the user narrows by typing while the trigger stays a button showing the value (`searchable`): a
  country, a time zone, a person or a tag in a filter bar.
- An optional choice or a filter that can go back to "any" (`cleanable`): a clear button on the trigger.
- Search terms: select, dropdown, drop-down list, picker, pop-up button, combo box (not editable), option list,
  searchable select, filter dropdown, select with search, clearable select.

## When not to use

| Need | Use instead |
|---|---|
| Two to five options, all worth seeing at once | [RadioGroup](radio-group.md) |
| Typing into the field itself, several values, the app filtering the options (results from a server) | [Combobox](combobox.md) |
| Commands, not a value (the trigger does not show a choice) | [DropdownMenu](dropdown-menu.md) |
| A setting on or off | [Switch](switch.md) |
| Switching views of a page | [Tabs](tabs.md) |
| A date, a number with steps | `DatePicker`, `nsh/base`'s `NumberInput` |

## API

Coming from a part-based API: `<SelectTrigger className size>` + `<SelectValue placeholder>` are `Select`'s
`triggerClass`, `size` and `placeholder`; `<SelectContent position align>` is `cover` and `align`; each `<SelectItem
value>Title</SelectItem>` is an entry `{ value, title }` of `items`, and a `<SelectGroup>` with its `<SelectLabel>` is
those entries' `group`; `onValueChange` is `onChange`.

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `items` | `items` | `SelectItem[]` / `Vec<SelectItem>` | `[]` | The options, in order: `{ value, title, disabled?, group? }` (`nsh/base`'s type) |
| `value` | `value` | `string \| null` / `SelectValue` | Uncontrolled | The chosen item's `value`, `null` for none; the app sets it in `onChange` |
| `defaultValue` | `default_value` | `string` | — | The first value while uncontrolled |
| `placeholder` | `placeholder` | `string` | — | What the trigger shows while nothing is chosen (a `SelectValue placeholder`) |
| `size` | `size` | `Size` | `"md"` | The trigger's height, type, padding and icon, and the rows'; see Variants and sizes |
| `variant` | `variant` | `"default" \| "unstyled"` / `InputVariant` | `"default"` | Who draws the trigger's frame: `"unstyled"` leaves it to what is around the select, as Input's: [Variants and sizes](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/select.md#variants-and-sizes). Decided when the select is made |
| `disabled` | `disabled` | `boolean` | `false` | It does not open, takes no focus, is dimmed |
| `invalid` | `invalid` | `boolean` | `false` | The app's checks reject the value: the field look's red edge and ring; screen readers say invalid |
| `open` / `defaultOpen` | `open` / `default_open` | `boolean` | Uncontrolled / `false` | The list's open state |
| `placement` | `placement` | `Placement` | `"bottom"` | Desktops, below-the-trigger form: the side |
| `align` | `align` | `Align` | `"start"` | Desktops, that form: the alignment along the side |
| `cover` | `cover` | `boolean` | The platform's | Desktops: `true` opens with the chosen row over the trigger, `false` on a side; unset: over it on macOS, on a side elsewhere |
| `searchable` | `searchable` | `boolean` | `false` | A search field at the top of the list filters the options by title |
| `searchPlaceholder` | `search_placeholder` | `string` | "Search" (`labels`) | The search field's placeholder, which screen readers also hear as its name ("Search countries") |
| `empty` | `empty` | element (slot) | "No items found." (`labels`) | What the list shows while no option does (a search that matches nothing) |
| `cleanable` | `cleanable` | `boolean` | `false` | A clear button on the trigger while a value is set; a press reports `onChange({ value: null })` |
| `renderItem` | `render_item` | `(entry: SelectEntry) => element` / `Renderer<SelectEntry>` | — | A row's content in place of its title (an icon and a title, a flag); the library still draws the row and its check. `entry` is what the item is (`value`, `title`, `disabled`, `index`, `group`), never its state |
| `renderValue` | `render_value` | `(entry: SelectEntry) => element` / `Renderer<SelectEntry>` | — | The trigger's content in place of the chosen item's title: a shorter text, words before it ("Sort: Newest"), an icon or an avatar beside it. Called for the chosen item only (the placeholder stays the library's), with what `renderItem` gets. Screen readers still hear the title. Decided when the select is made |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call it (what the choice is about); set it even beside a `Label` (Input's G1) |
| `triggerTestID` | `trigger_test_id` | `string` | — | The id UI tests find the trigger by: the `combobox`, which a press opens (`testID`, a host prop, stays on the root). Read when the select is made; none in a terminal, whose trigger `nsh/base` draws (NSH gaps 10) |
| `searchTestID` | `search_test_id` | `string` | — | The id UI tests find the search field by (`searchable`), `nsh/base`'s |
| `class` / `style` | `class` / `style` | | | The root, the box the trigger fills: width and layout (`w-[180px]`, `w-full`) |
| `triggerClass` / `triggerStyle` | `trigger_class` / `trigger_style` | | | The trigger, merged over the field look |
| `valueClass` / `valueStyle` | `value_class` / `value_style` | | | The trigger's text (the title or the placeholder), or the box around what `renderValue` draws |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The trigger's chevron and the clear button's cross |
| `searchClass` / `searchStyle` | `search_class` / `search_style` | | | The search field: `searchStyle` (text styles too: `color`, `fontSize`, `placeholderColor`) is merged after the library's look and wins |
| `contentClass` / `contentStyle` | `content_class` / `content_style` | | | The popup or sheet surface, as DropdownMenu's: `contentStyle` wins over the library's look, `contentClass` only adds to it |
| `itemClass` / `itemStyle` | `item_class` / `item_style` | | | Each row: `itemStyle` is merged after the item look and wins; `itemClass` follows the library's highlight classes (NSH gaps 1) |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | Each group header |

Not exposed, though `nsh/base` has them: `searchAccessibilityLabel` (the placeholder is the name, Decisions 8),
`clearButton` / `clearButtonClass` / `clearButtonStyle` / `clearButtonAccessibilityLabel` (the library draws and names
the button), `listClass`, `renderGroup` (the header is the group's title), and the search field's query: `query`
(controlled) / `defaultQuery` and `onQueryChange({ query })` (not taken yet: NSH gaps 8 and 9).

### Events

| TSX | Rust (`SelectEvent`) | Payload | When |
|---|---|---|---|
| `onChange` | `Change(Option<SharedString>)` | `{ value: string \| null }` | The user chose another item (a press, Return, typeahead on the closed trigger), or cleared it (`null`: the clear button, Delete or Backspace) |
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }` | The user asks to open or close the list |
| `onOpen` / `onClose` | `Open` / `Close` | — | The list is all there / all gone |

`nsh/base`'s events, forwarded; `onChange` is NSH's name (conventions), not `onValueChange`.

### Ref

TSX: `ref={country}` gives a `SelectRef`; Rust: a `ComponentRef<Select>`, whose `api::<SelectApi>()` has the method.
A [Label](label.md)'s `htmlFor` takes it: a press on the label focuses the trigger, as a browser's label does.

| Method | Notes |
|---|---|
| `focus()` | Moves the keyboard focus to the trigger, the list staying closed; does nothing while `disabled` |

### Inside a `Field`

A [Field](field.md) around it hands it its `invalid` and `disabled` (or'ed with its own) and its error or description,
which describes the trigger for screen readers; its `FieldLabel` focuses the trigger. Outside a `Field` nothing changes.

### Parts

| Part | What | Customize with |
|---|---|---|
| root | `nsh/base`'s wrapper: the box the trigger fills | `class` / `style` |
| trigger | The field: value, chevron | `triggerClass` / `triggerStyle` |
| value | The chosen title or the placeholder; with `renderValue`, the box holding what it draws for the chosen item | `valueClass` / `valueStyle`, `renderValue` |
| icon | The `chevron-down`, and the clear button's `x` | `iconClass` / `iconStyle` |
| clear | The clear button over the trigger's end (`cleanable`) | its icon: `iconClass` / `iconStyle` |
| content | The popup or sheet | `contentClass` / `contentStyle` |
| search | The search field at the top of the list (`searchable`) | `searchClass` / `searchStyle` |
| empty | What the list shows while no option does | `empty` |
| item | Each row | `itemClass` / `itemStyle` |
| label | Each group header | `labelClass` / `labelStyle` |

## Examples

```tsx
import { signal, Text, View } from "nsh";
import { Icon, Select, type SelectItem } from "nsh-longbridge";

const fruits: SelectItem[] = [
  { value: "apple", title: "Apple", group: "Fruits" },
  { value: "banana", title: "Banana", group: "Fruits" },
  { value: "blueberry", title: "Blueberry", group: "Fruits" },
  { value: "grapes", title: "Grapes", group: "Fruits", disabled: true },
  { value: "carrot", title: "Carrot", group: "Vegetables" },
];

const fruit = signal<string | null>(null);

<Select
  class="w-[180px]"
  items={fruits}
  value={fruit()}
  onChange={({ value }) => fruit.set(value)}
  placeholder="Select a fruit"
  accessibilityLabel="Fruit"
/>

// Uncontrolled, small, invalid until chosen.
<Select size="sm" items={timeZones} defaultValue="utc" accessibilityLabel="Time zone" />
<Select items={plans} value={plan()} invalid={plan() === null} onChange={({ value }) => plan.set(value)} placeholder="Choose a plan" accessibilityLabel="Plan" />

// The trigger says more, or less, than the chosen row: words before the title, an icon, a shorter name.
<Select
  items={orders}
  value={order()}
  onChange={({ value }) => order.set(value)}
  renderValue={(entry) => <Text class="truncate">{`Sort: ${entry.title}`}</Text>}
  accessibilityLabel="Sort order"
/>

// Rows with an icon: the library still draws the row and the check.
<Select
  items={currencies}
  value={currency()}
  onChange={({ value }) => currency.set(value)}
  renderItem={(entry) => (
    <View class="flex-row items-center gap-2">
      <Icon name={flagOf(entry.value)} />
      <Text class="truncate">{entry.title}</Text>
    </View>
  )}
  accessibilityLabel="Currency"
/>
```

Many options in groups, which is why options are data: the list makes only the rows in view, and its typeahead and
highlight run over the titles, so a select of every time zone stays cheap to open. As children, all of them would be
made on each opening and the list could not read their titles.

```tsx
// Hundreds of items, grouped by region: adjacent items with the same `group` show under one header.
// `timeZoneIds`: the app's list of IANA ids ("Europe/Berlin", ...).
const zone = signal<string | null>(null);
const zones: SelectItem[] = timeZoneIds.map((id) => ({
  value: id,
  title: id.split("/").slice(1).join(" / ").replaceAll("_", " "),
  group: id.split("/")[0],
}));

<Select class="w-[280px]" items={zones} value={zone()} onChange={({ value }) => zone.set(value)} placeholder="Select a time zone" accessibilityLabel="Time zone" />

// The same list with a search field at its top: the trigger stays a button showing the zone.
<Select
  class="w-[280px]"
  items={zones}
  value={zone()}
  onChange={({ value }) => zone.set(value)}
  searchable
  searchPlaceholder="Search time zones"
  empty={<Text>No time zone matches.</Text>}
  placeholder="Select a time zone"
  accessibilityLabel="Time zone"
/>
```

A filter that can go back to "any": a clear button while a value is set.

```tsx
const owner = signal<string | null>(null);

<Select
  size="sm"
  items={people}
  value={owner()}
  onChange={({ value }) => owner.set(value)}
  searchable
  searchPlaceholder="Search people"
  cleanable
  placeholder="Owner"
  accessibilityLabel="Owner"
/>
```

With NSH 0.7.0, a string child (`empty`'s `<Text>`) is written as shown ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{select, SelectItem, Size};

let fruit = signal(None::<SharedString>);

select()
    .app_class(Some("w-[180px]".into()))
    .items(vec![
        SelectItem::new("apple", "Apple").group("Fruits"),
        SelectItem::new("banana", "Banana").group("Fruits"),
        SelectItem::new("carrot", "Carrot").group("Vegetables"),
    ])
    .value(move || fruit.get())
    .on_change(move |value: &Option<SharedString>| fruit.set(value.clone()))
    .placeholder("Select a fruit")
    .size(Size::Sm)
    .accessibility_label("Fruit")
```

```rust
// Searchable and cleanable.
select()
    .items(countries)
    .value(move || country.get())
    .on_change(move |value: &Option<SharedString>| country.set(value.clone()))
    .searchable(true)
    .search_placeholder("Search countries")
    .cleanable(true)
    .placeholder("Any country")
    .accessibility_label("Country")
```

`SelectItem` and `SelectEntry` are `nsh/base`'s types, re-exported by this library (with `SelectValue`, the `value`
prop's type). The library's generated TypeScript declarations declare `SelectItem` and `SelectEntry` themselves (the
same interfaces as `nsh/base`'s), so a TSX app imports them from `nsh-longbridge`.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `select-trigger-hover`, `select-icon-foreground`, `select-clear-foreground`, `select-empty-foreground`, `select-list-max-height`.

## Full spec

[docs/components/select.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/select.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
