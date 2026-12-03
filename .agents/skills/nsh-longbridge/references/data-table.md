<!-- Generated from docs/components/data-table.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# DataTable

## Usage

- Rows the user works with: sorts, selects, resizes or moves columns, copies; many rows (a log, orders, a
  million quotes served page by page); columns that stay at a side while the others scroll.
- Search terms: data table, data grid, grid, spreadsheet-like table, sortable table, virtualized table, table with
  row selection, table with checkboxes.

## When not to use

| Need | Use instead |
|---|---|
| A few rows of mixed content the app lays out (a badge and a button in a cell, rows of different heights) | [Table](table.md) (see "Table or DataTable" there) |
| A list of items of different shapes | `nsh/base`'s `VirtualList` |
| Items that hold items | `nsh/base`'s `Tree` |
| Filtering, a menu of the columns shown | An `Input` and a `DropdownMenu` above the table, which change the app's `data` and `columns`; not part of `DataTable` |

## API

Coming from a headless table library: its `columns` and `data` are `columns` and `data`; rendering a cell is
`renderCell`; `getSortedRowModel` is the app's own sort in `onSortChange`; row selection is
`checkboxColumn` + `checkedRows`; pagination is a [Pagination](pagination.md) under the table with the app's page of
`data`, or no pages at all (a virtualized table scrolls through every row).

### Props

`nsh/base`'s props, passed through unchanged: `columns`, `data`, `rowCount`, `dataStart`, `rowClasses`,
`cellClasses`, `rowHeight`, `headerHeight`, `groups`, `sort`, `rowSelectable`, `columnSelectable`, `cellSelectable`,
`cellRangeSelectable`, `selectOnModifierPress`, `selection`, `loopSelection`, `rowHeader`, `accessibilityLabel`,
`stripe`, `resizableColumns`, `movableColumns`, `loading`, `hasMore`, `loadMoreThreshold`, `fontFamily`, `fontSize`,
`scrollbar`, `verticalScrollbar`, `horizontalScrollbar`, `bounces`, `renderCell`, `renderHeaderCell`, `empty`,
`loadingView`, `classes`, `styles`. Their types and defaults are `nsh/base`'s, except:

| TSX | Rust | Type | Default here | Description |
|---|---|---|---|---|
| `rowHeight` | `row_height` | `number` | `table-row-height-<size>` (32 at `md`) | `nsh/base`'s default 32 |
| `headerHeight` | `header_height` | `number` | `table-head-height-<size>` (36 at `md`) | `nsh/base`'s default the row height |
| `fontSize` | `font_size` | `number` | `font-size-<size>` (14 at `md`) | `nsh/base`'s default 14 |
| `classes` / `styles` | `classes` / `styles` | `DataTableClasses` / `DataTableStyles` | — | The app's, per part, after the library's look |

Added by this library:

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `size` | `size` | `Size` | `"md"` | Row and title heights and type (Table's sizes) |
| `checkboxColumn` | `checkbox_column` | `boolean` | `false` | A first column, fixed at the start, with a `Checkbox` per row and a "select all" one in its title |
| `checkedRows` | `checked_rows` | `boolean[]` / `Vec<bool>` | `[]` | The checked rows, by their place in `data` as `rowClasses` (row `dataStart + i` is `checkedRows[i]`); missing entries are unchecked. The app keeps its own ids and maps them each time (`data.map((r) => picked.has(r.id))`), so a sort or a filter keeps what is checked |
| `class` / `style` | `class` / `style` | | — | The root (its box), merged last; shorthand for `classes.root` / `styles.root` |

The checkbox column's boxes are controlled: the app owns `checkedRows`.

### Events

`nsh/base`'s, passed through: `onSelectionChange({ selection })`, `onRowPress({ event })`, `onColumnPress({ event })`,
`onDoublePress({ target })`, `onRowActivate({ row })`, `onContextMenu({ event })`, `onSortChange({ sort })`,
`onColumnResize({ key, width })`, `onColumnMove({ event })`, `onVisibleRowsChange({ range })`,
`onVisibleColumnsChange({ range })`, `onLoadMore`. Added:

| TSX | Rust (`DataTableEvent`) | Payload | When |
|---|---|---|---|
| `onCheckedChange` | `CheckedChange(u32, bool)` | `{ row, checked }` | A row's box was pressed: `row` is the data row (`onRowPress`'s number). A press with Shift held also reports each row between the box pressed before it and this one, one event per row (Implementation) |
| `onCheckedAllChange` | `CheckedAllChange(bool)` | `{ checked }` | The title's box was pressed: `true` to check every row of `data`, `false` to uncheck them |

The title's box is checked while every row of `data` is, and indeterminate while some are. With rows outside `data`
(`rowCount` past it, or `dataStart` above 0: rows served page by page), it is never checked: every row of `data`
checked leaves it indeterminate, as the rows not loaded are not known to be checked, and a press on it then reports
`false` (unchecks), where a press on an indeterminate box otherwise asks for `true`. An app that checks every row of
the whole table (not only those loaded) keeps that itself and says so beside the table ("All 1,000 rows selected").

### Parts

The parts are `nsh/base`'s (`DataTablePart`), styled through `classes` / `styles`; the library gives each its look:

| Part | The library's look | In classes |
|---|---|---|
| `root` | Edge `border-width` × `data-table-border`, corners `data-table-radius`, clipped; no fill; tabular figures (`tabular-nums`); the keyboard's focus (States) | The guide's `overflow-hidden rounded-md border` |
| `header` | Bottom edge `border-width` × `table-border` | `[&_tr]:border-b` |
| `headerCell` | Padding `table-cell-padding-x` at the start; text `table-head-foreground`, `font-weight-medium` | `TableHead`: `px-2 font-medium text-foreground` |
| `headerContent` | Gap `spacing` between the title and the sort button | The guide's `ArrowUpDown` button after the title |
| `headerCellSorted` | As `headerCell` | — |
| `headerCellSelected` | Fill `table-row-selected` | — |
| `headerCellDragging` | Fill `table-row-hover`, at 80% opacity | — |
| `groupCell` | As `headerCell`, centered, bottom edge `table-border` | — |
| `sortIndicator` | Text `data-table-sort-foreground`, corners `radius-sm`, hover fill `table-row-hover` | The guide's ghost button |
| `sortAscending` / `sortDescending` | `selected:` text `table-head-foreground` (the direction in use); the other at `data-table-sort-foreground` | — |
| `resizeHandle` | Transparent; `data-table-resize-handle-hover` while the pointer is on its band or drags it (`group-hover:`, `group-active:`: the band is a `group`) | — |
| `moveIndicator` | Fill `data-table-move-indicator` | — |
| `row` | Bottom edge `border-width` × `table-border`; no transition (reused rows must not fade while scrolling) | `TableRow`: `border-b` |
| `rowOdd` (`stripe`) | Fill `data-table-row-odd` | — |
| `rowHover` | Fill `table-row-hover` | `hover:bg-muted/50` |
| `rowSelected` | Fill `table-row-selected`; with `checkboxColumn`, no fill but an inset edge `border-width` × `data-table-selection-outline` (the fill means checked there) | `data-[state=selected]:bg-muted` |
| `rowActive` (a context menu's row) | Fill `table-row-hover` | `has-aria-expanded:bg-muted/50` |
| `cell` | Padding `table-cell-padding-x` at the sides; text the table's (`foreground`) | `TableCell`: `p-2` |
| `cellSelected` | Fill `table-row-selected`; inset edge `border-width` × `data-table-selection-outline` | — |
| `cellActive` | Fill `table-row-hover` | — |
| `cellColumnSelected` | Fill `table-row-selected`, as its title | — |
| `rowHeader` | Text `muted-foreground` at `font-size-xs` (12), centered; end edge `table-border` | — |
| `rowHeaderHighlighted` (the rows of a range of cells) | Fill `table-row-selected`, text `table-head-foreground` | — |
| `rowHeaderCorner` | End and bottom edges `table-border` | — |
| `fixedEdge` | Fill `data-table-fixed-edge` (a line of `border-width`) | — |
| `selectionFill` (a range of cells, but its active cell) | Fill `data-table-selection-outline` at 10%: it lies over the cells' text, so a tint | — |
| `selectionOutline` (a range of cells' edge) | Edge `border-width` × `data-table-selection-outline`, as `cellSelected`'s | — |
| `empty` | Centered in the body (the room under the titles), at least `spacing × 24` (96) tall, text `table-caption-foreground` at `text-sm` | The guide's `h-24 text-center` "No results." cell |

The empty slot's content is the app's ("No results."), as `nsh/base`'s; `loadingView` too (a `Spinner`, rows of
`Skeleton`).

## Examples

TSX:

```tsx
import { signal, Text } from "nsh";
import { Badge, DataTable, type DataTableColumn, type DataTableSort } from "nsh-longbridge";

type Payment = { id: string; status: string; email: string; amount: number };

const columns: DataTableColumn[] = [
  { key: "status", title: "Status", width: 120 },
  { key: "email", title: "Email", sortable: true, grow: 1 },
  { key: "amount", title: "Amount", align: "end", sortable: true, width: 120 },
];

const payments = signal<Payment[]>(loadPayments());
const sort = signal<DataTableSort | null>(null);
const picked = signal(new Set<string>());

<DataTable
  class="h-[480px]"
  accessibilityLabel="Payments"
  columns={columns}
  data={payments()}
  sort={sort()}
  onSortChange={({ sort: next }) => {
    sort.set(next);
    payments.set(sortPayments(payments(), next));
  }}
  checkboxColumn
  checkedRows={payments().map((p) => picked().has(p.id))}
  onCheckedChange={({ row, checked }) => {
    const id = payments()[row].id;
    const next = new Set(picked());
    checked ? next.add(id) : next.delete(id);
    picked.set(next);
  }}
  onCheckedAllChange={({ checked }) => picked.set(new Set(checked ? payments().map((p) => p.id) : []))}
  renderCell={(cell) =>
    cell.key === "status" ? <Badge variant="secondary">{cell.text}</Badge> : <Text class="truncate">{cell.text}</Text>
  }
  empty={<Text>No results.</Text>}
/>
<Text class="text-sm text-muted-foreground">{`${picked().size} of ${payments().length} row(s) selected.`}</Text>
```

With `renderCell` every cell is the app's (`nsh/base`'s rule), so it returns the text of the columns it does not draw
itself. With NSH 0.7.0, write a string child inside
`<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

A million rows served page by page, as `nsh/base`'s: `rowCount={1_000_000}`, `dataStart={start()}`, `data={page()}`,
and `onVisibleRowsChange={({ range }) => fetchAround(range)}`; `checkedRows` then covers the rows of `data`.

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{DataTableAlign, DataTableColumn, DataTableEvent, DataTableRows, Size, data_table};

// `DataTableColumn` is `nsh/base`'s (`#[non_exhaustive]`): made from its default, its fields set.
fn column(key: &str, title: &str, sortable: bool) -> DataTableColumn {
    let mut c = DataTableColumn::default();
    c.key = key.into();
    c.title = Some(title.into());
    c.sortable = sortable;
    c
}

let checked = signal(vec![false; 3]);
let mut amount = column("amount", "Amount", true);
amount.align = DataTableAlign::End;

data_table()
    .size(Size::Sm)
    .accessibility_label("Payments")
    .columns(vec![column("email", "Email", true), amount])
    .data(
        DataTableRows::new(3)
            .texts("email", ["ken99@example.com", "abe45@example.com", "silas22@example.com"])
            .numbers("amount", [316.0, 242.0, 874.0]),
    )
    .checkbox_column(true)
    .checked_rows(move || checked.get())
    .on_checked_change(move |e: &DataTableEvent| {
        if let DataTableEvent::CheckedChange(row, value) = e {
            checked.update(|c| c[*row as usize] = *value);
        }
    })
```

`DataTableColumn`, `DataTableRows`, `DataTableSort`, `DataTableCellRange`, `DataTableCellPosition` and the other value
types are `nsh/base`'s, re-exported by this library, whose TypeScript declarations declare them too (as `Select`'s `SelectItem`).

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `data-table-border`, `data-table-radius`, `data-table-row-odd`, `data-table-sort-foreground`, `data-table-resize-handle-hover`, `data-table-move-indicator`, `data-table-fixed-edge`, `data-table-selection-outline`, `data-table-checkbox-width`.

## Full spec

[docs/components/data-table.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/data-table.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
