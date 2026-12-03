<!-- Generated from docs/components/pagination.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Pagination

## Usage

- Search results, a table's pages of rows (under a [Table](table.md) holding one page), an archive, a gallery of
  pages.
- Search terms: pagination, pager, page numbers, previous next, paging.

## When not to use

| Need | Use instead |
|---|---|
| Rows that scroll through all their data | [DataTable](data-table.md) virtualizes them: no pages needed |
| Steps of a flow (a wizard) | A stepper of the app's own, or `Tabs` |
| Slides of a carousel | `nsh/base`'s `CarouselPagination` |
| Loading more at the end of a list | The list's `onEndReached` / DataTable's `onLoadMore` |

## API

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `page` | `page` | `number` | — | The current page, from 1 (controlled: the app sets it in `onChange`) |
| `totalPages` | `total_pages` | `number` | — | How many pages there are, at least 1 |
| `visiblePages` | `visible_pages` | `number` | `5` | The most pages shown at once, the first and the last included (at least 5; odd numbers center the current page) |
| `compact` | `compact` | `boolean` | `false` | Previous, the children and Next only: a pager for a narrow place, the page in words as children |
| `size` | `size` | `Size` | `"md"` | The items' height, type and icons: Button's sizes |
| `disabled` | `disabled` | `boolean` | `false` | No item takes a press or the focus; dimmed |
| `accessibilityLabel` | `accessibility_label` | `string` | "Pagination" (`labels`) | What screen readers call the navigation (as `aria-label` on the web); name what it pages ("Search results pages") |
| `previousAccessibilityLabel` | `previous_accessibility_label` | `string` | "Go to previous page" (`labels`) | Previous's name for screen readers |
| `nextAccessibilityLabel` | `next_accessibility_label` | `string` | "Go to next page" (`labels`) | Next's name |
| `renderItem` | `render_item` | `(item: PaginationItemState) => element` / `Renderer<PaginationItemState>` | — | An item's content in place of the library's (a page in the app's words, a menu of the pages an ellipsis leaves out); the library still draws the item |
| `itemClass` / `itemStyle` | `item_class` / `item_style` | | — | Each item, after the library's look |
| `class` / `style` | `class` / `style` | | — | The row: a centered row as wide as its parent by default (`class="justify-end"` puts it at the end) |
| `children` | `.child(..)` | string, elements | — | After the pages, before Next: "Page 3 of 12" while `compact`, a field to go to a page |

### Events

| TSX | Rust (`PaginationEvent`) | Payload | When |
|---|---|---|---|
| `onChange` | `Change(u32)` | `{ page }` | The user picked a page: a page, Previous or Next (`nsh/base`'s, passed on) |

### Parts

| Part | What | Customize with |
|---|---|---|
| root | The navigation row | `class` / `style` |
| item | Previous, each page, each ellipsis, Next | `itemClass` / `itemStyle`; `renderItem` for the content |

`PaginationItemState`, `PaginationItemKind` and `pagination_items` are `nsh/base`'s, re-exported (the TypeScript
declarations declare them too, as `Select`'s `SelectItem`).

## Examples

TSX:

```tsx
import { signal, Text } from "nsh";
import { Pagination } from "nsh-longbridge";

const page = signal(2);

<Pagination page={page()} totalPages={10} onChange={({ page: next }) => page.set(next)} accessibilityLabel="Results pages" />

// Under a table showing one page of rows, at its end, small.
<Pagination class="justify-end" size="sm" page={page()} totalPages={pages()} onChange={({ page: next }) => page.set(next)} />

// A phone's pager.
<Pagination compact page={page()} totalPages={12} onChange={({ page: next }) => page.set(next)}>
  <Text class="text-sm text-muted-foreground">{`${page()} / 12`}</Text>
</Pagination>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, pagination};

let page = signal(2u32);

pagination()
    .size(Size::Sm)
    .page(move || page.get())
    .total_pages(10)
    .on_change(move |next: &u32| page.set(*next))
    .accessibility_label("Results pages")
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `pagination-gap`.

## Full spec

[docs/components/pagination.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/pagination.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
