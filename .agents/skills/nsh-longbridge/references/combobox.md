<!-- Generated from docs/components/combobox.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Combobox

## Usage

- A choice from a long list the user would rather type into than scroll: a country, a framework, a time zone, an
  assignee, a stock symbol of the app's own list; with `multiple`, several of them (labels, recipients, tags from a
  known set); with `creatable`, a tag input that also makes the typed text a new tag; a recent group while nothing is
  typed (the app's items, Examples).
- Search terms: combobox, autocomplete, typeahead, searchable select, filter select, multi-select, tag input, chips
  input, creatable, create option, match highlight, recent searches.

## When not to use

| Need | Use instead |
|---|---|
| A choice from a short fixed list, no typing | [Select](select.md) |
| A button that opens a list with a search field inside it (a "popup" combobox) | Not in P3: a later `searchable` on [Select](select.md) (its "Later") |
| Free text with suggestions the user need not take | An [Input](input.md); a suggestion list is not offered yet (Decisions 5) |
| Commands, searched | [Command](command.md) |
| Two to five options, all worth seeing | [RadioGroup](radio-group.md), [ToggleGroup](toggle-group.md) |
| A date | `DatePicker` |

## API

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `items` | `items` | `SelectItem[]` / `Vec<SelectItem>` | `[]` | The options, in order (`nsh/base`'s type, Select's) |
| `multiple` | `multiple` | `boolean` | `false` | Several values, shown as chips; a choice toggles and the list stays open |
| `value` | `value` | `string[]` / `Prop<Option<Vec<SharedString>>>` | Uncontrolled | The chosen values; the app sets them in `onChange` |
| `defaultValue` | `default_value` | `string[]` | `[]` | The first value while uncontrolled |
| `query` | `query` | `string` / `Prop<Option<SharedString>>` | Uncontrolled | What is typed (controlled), for an app that filters `items` itself |
| `defaultQuery` | `default_query` | `string` | — | The query each opening starts with |
| `placeholder` | `placeholder` | `string` | — | Shown while the input is empty |
| `size` | `size` | `Size` | `"md"` | The field's height, type, padding and icons, and the rows'; Input's and Select's sizes |
| `disabled` | `disabled` | `boolean` | `false` | It does not open, takes no focus, is dimmed |
| `invalid` | `invalid` | `boolean` | `false` | The app rejects the value: the field look's red edge and ring; screen readers say invalid |
| `cleanable` | `cleanable` | `boolean` | `false` | A clear button while a value is set |
| `creatable` | `creatable` | `boolean` | `false` | A last row, "Create “<query>”", while no item's title is the query: choosing it reports `onCreate` |
| `showTrigger` | `show_trigger` | `boolean` | `true` | The chevron button at the end, hidden while the clear button shows. Read when made |
| `open` / `defaultOpen` | `open` / `default_open` | `boolean` | Uncontrolled / `false` | The list's open state |
| `placement` | `placement` | `Placement` | `"bottom"` | Desktops: the side of the field |
| `align` | `align` | `Align` | `"start"` | Desktops: the alignment along it |
| `renderItem` | `render_item` | `(entry: SelectEntry) => element` / `Renderer<SelectEntry>` | — | A row's content in place of its title (then no emphasis of the matched part); the library still draws the row and its check, and the create row |
| `empty` | `empty` | element (slot) | "No items found." | What the list shows while no item does |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call it; set it even beside a label (Input's G1) |
| `inputTestID` | `input_test_id` | `string` | — | The id UI tests find the text input by, `nsh/base`'s (`testID`, a host prop, stays on the root). Read when made |
| `class` / `style` | `class` / `style` | | | The field (the root): width and layout (`w-[240px]`) |
| `inputClass` / `inputStyle` | `input_class` / `input_style` | | | The text input; `inputStyle` merged after the library's |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The chevron and clear buttons' icons |
| `chipClass` / `chipStyle` | `chip_class` / `chip_style` | | | Each chip (`multiple`) |
| `contentClass` / `contentStyle` | `content_class` / `content_style` | | | The popup or sheet, as Select's |
| `itemClass` / `itemStyle` | `item_class` / `item_style` | | | Each row, as Select's |
| `labelClass` / `labelStyle` | `label_class` / `label_style` | | | Each group header, as Select's |

Not exposed, though `nsh/base` has them: `footer` (no look for one yet; added with a look when asked for),
`prefix` / `suffix` (the field's own icons; [InputGroup](input-group.md) gives an `Input` its icons and buttons, not a
combobox, which draws its own field), `renderGroup` (the header is the group's title).

### Events

| TSX | Rust (`ComboboxEvent`) | Payload | When |
|---|---|---|---|
| `onChange` | `Change(Vec<SharedString>)` | `{ value }` | A choice, a toggle, the clear button, a chip's remove button |
| `onConfirm` | `Confirm(Vec<SharedString>)` | `{ value }` | The list closed: the value then, once per opening |
| `onQueryChange` | `QueryChange(SharedString)` | `{ query }` | The user typed; the combobox's own query went back to `defaultQuery` (the list gone, or opening); a choice or a created value emptied it (`multiple`) |
| `onCreate` | `Create(SharedString)` | `{ query }` | The create row was chosen (`creatable`): the query, without spaces at its ends |
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }` | The user asks to open or close the list |
| `onOpen` / `onClose` / `onCancel` | `Open` / `Close` / `Cancel` | — | Shown / gone / dismissed without a choice |

`nsh/base`'s events, forwarded; `onCreate` is the library's, and so are the query's resets (`nsh/base` makes them
silently).

### Ref

None yet: `nsh/base`'s `Combobox` gives no handle on its input (no ref, no focus method), so no `ComboboxRef` with
`focus()` is offered, a `Label`'s `htmlFor` cannot name a combobox, and a `FieldLabel`'s press reaches nothing (NSH
gaps 8).

### Parts

| Part | What | Customize with |
|---|---|---|
| root | The field: `nsh/base`'s row | `class` / `style` |
| input | The text input | `inputClass` / `inputStyle` |
| icon | The chevron, the cross | `iconClass` / `iconStyle` |
| chip | Each chosen value (`multiple`) | `chipClass` / `chipStyle` |
| content | The popup or sheet | `contentClass` / `contentStyle` |
| item | Each row | `itemClass` / `itemStyle` |
| label | Each group header | `labelClass` / `labelStyle` |

## Examples

```tsx
import { signal, Text } from "nsh";
import { Combobox, type SelectItem } from "nsh-longbridge";

const frameworks: SelectItem[] = [
  { value: "next", title: "Next.js" },
  { value: "sveltekit", title: "SvelteKit" },
  { value: "nuxt", title: "Nuxt.js" },
  { value: "remix", title: "Remix" },
  { value: "astro", title: "Astro" },
];

const framework = signal<string[]>([]);

<Combobox
  class="w-[240px]"
  items={frameworks}
  value={framework()}
  onChange={({ value }) => framework.set(value)}
  placeholder="Select a framework"
  cleanable
  accessibilityLabel="Framework"
/>

// Several values as chips.
const picked = signal<string[]>(["next"]);
<Combobox
  class="w-[320px]"
  multiple
  items={frameworks}
  value={picked()}
  onChange={({ value }) => picked.set(value)}
  placeholder="Add frameworks"
  accessibilityLabel="Frameworks"
/>

// Grouped, small, invalid until chosen, with an empty state of the app's.
<Combobox
  size="sm"
  items={timeZones}
  value={zone()}
  invalid={zone().length === 0}
  onChange={({ value }) => zone.set(value)}
  empty={<Text>No time zone matches.</Text>}
  accessibilityLabel="Time zone"
/>

// The app filters a server's results itself: it keeps the query and gives the items that match.
<Combobox
  items={results()}
  query={query()}
  onQueryChange={({ query: q }) => { query.set(q); search(q); }}
  value={user()}
  onChange={({ value }) => user.set(value)}
  placeholder="Search people"
  accessibilityLabel="Assignee"
/>

// Tags: the typed text becomes a new tag when none is called that.
const tags = signal<SelectItem[]>(knownTags);
const chosen = signal<string[]>([]);
<Combobox
  multiple
  creatable
  items={tags()}
  value={chosen()}
  onChange={({ value }) => chosen.set(value)}
  onCreate={({ query: title }) => {
    const value = `tag-${title.toLowerCase()}`;
    tags.set([...tags(), { value, title }]);
    chosen.set([...chosen(), value]);
  }}
  placeholder="Add tags"
  accessibilityLabel="Tags"
/>

// Recent choices while nothing is typed: the items are data, so the app gives a "Recent" group then, and the whole
// list once a query filters it. The query is the combobox's own; the app only watches it.
const typed = signal("");
const recent = signal<string[]>(["sin", "hnd"]);
<Combobox
  items={typed().trim() === "" ? withRecent(airports, recent()) : airports}
  onQueryChange={({ query: q }) => typed.set(q)}
  value={airport()}
  onChange={({ value }) => {
    airport.set(value);
    recent.set([...value, ...recent().filter((v) => !value.includes(v))].slice(0, 3));
  }}
  placeholder="Search airports"
  accessibilityLabel="Airport"
/>
// withRecent: the recent items under group "Recent", then the others under "All airports" (one value, one row).
```

With NSH 0.7.0, a string child (`empty`'s `<Text>`) is written as shown ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{SelectItem, Size, combobox};

let framework = signal(Vec::<SharedString>::new());

combobox()
    .app_class(Some("w-[240px]".into()))
    .items(vec![
        SelectItem::new("next", "Next.js"),
        SelectItem::new("sveltekit", "SvelteKit"),
        SelectItem::new("astro", "Astro"),
    ])
    .value(move || Some(framework.get()))
    .on_change(move |value: &Vec<SharedString>| framework.set(value.clone()))
    .placeholder("Select a framework")
    .size(Size::Sm)
    .cleanable(true)
    .accessibility_label("Framework")

// Tags that can be made: the app adds the item and chooses it.
let tags = signal(known_tags());
let chosen = signal(Vec::<SharedString>::new());
combobox()
    .multiple(true)
    .creatable(true)
    .items(move || tags.get())
    .value(move || Some(chosen.get()))
    .on_change(move |value: &Vec<SharedString>| chosen.set(value.clone()))
    .on_create(move |query: &SharedString| {
        let value = SharedString::from(format!("tag-{}", query.to_lowercase()));
        tags.update(|t| t.push(SelectItem::new(value.clone(), query.clone())));
        chosen.update(|c| c.push(value));
    })
    .accessibility_label("Tags")
```

`nsh/base` exports a `Combobox` too; an app using both renames one.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `combobox-icon-foreground`, `combobox-list-max-height`, `combobox-empty-foreground`, `combobox-chip`, `combobox-chip-foreground`.

## Full spec

[docs/components/combobox.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/combobox.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
