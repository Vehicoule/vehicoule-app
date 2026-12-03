<!-- Generated from docs/components/table.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Table

## Usage

- A few to a few hundred rows of mixed content the app lays out itself: invoices, members and their roles, a
  settings matrix, a comparison, a summary with totals, a row of boxes for a selection the app keeps.
- Search terms: table, simple table, static table, rows and columns, list with columns, invoice table.

## When not to use

| Need | Use instead |
|---|---|
| Thousands of rows or columns, rows from a server page by page | [DataTable](data-table.md): only the rows in view are made |
| Sorting by a column's title, resizing, moving or fixing columns, a keyboard cursor over rows or cells, copying cells | [DataTable](data-table.md) |
| A list of items of different shapes (a feed, messages, notifications) | A list (`nsh/base`'s `VirtualList`), not a table |
| Items that hold items | `nsh/base`'s `Tree` |
| Laying out a form or a page in columns | Flex or grid classes; a table is for data compared across the same fields |

### Table or DataTable

| | `Table` | `DataTable` |
|---|---|---|
| Content | Elements the app writes: any view in any cell | Data (`columns`, `data`); a cell is its text, or what `renderCell` draws |
| Rows made | All of them | Only those in view, reused while scrolling |
| Good for | Up to a few hundred rows | Any number, a million included |
| Scrolling | The page's (the app's `Scroll` around it) | Its own, both ways |
| Header while scrolling | `sticky` on `TableHeader` | Always stays |
| Column widths | Each cell's classes (`w-24 flex-none`, `flex-1`) | `width`, `grow`, `minWidth`; resize, move, fit, fixed at a side |
| Sorting | The app's own button in a `TableHead` | A sort button in sortable titles; the app sorts its data |
| Selection | The app's: a `Checkbox` per row, `TableRow selected` | The table's selection (a row, a column, a cell) and a checkbox column |
| Keyboard | Tab through the controls in the cells | One Tab stop; arrows, Home, End, Page Up / Down move the selection |

The rule: static rows the app writes → `Table`; anything the user does to the rows or columns as a whole, or more rows
than are worth making at once → `DataTable`. Both share one look: a theme that changes `table-border` or
`table-row-hover` changes both.

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `Table` | `<Table>` | `table()` | The root: a column of its parts; `size` for all of them |
| `TableHeader` | `<TableHeader>` | `table_header()` | The header group: rows of `TableHead`s |
| `TableBody` | `<TableBody>` | `table_body()` | The body group: rows of `TableCell`s |
| `TableFooter` | `<TableFooter>` | `table_footer()` | The footer group: totals, a summary row |
| `TableRow` | `<TableRow>` | `table_row()` | A row: cells side by side |
| `TableHead` | `<TableHead>` | `table_head()` | A column's title cell |
| `TableCell` | `<TableCell>` | `table_cell()` | A cell |
| `TableCaption` | `<TableCaption>` | `table_caption()` | Text about the table, under it |

`nsh/base` exports the same names; an app using both renames one (`import { Table as BaseTable } from "nsh/base"`).

### Props

| Component | TSX | Rust | Type | Default | Description |
|---|---|---|---|---|---|
| `Table` | `size` | `size` | `Size` | `"md"` | Row heights and type of every part; see Variants and sizes |
| `Table` | `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call the table. A `TableCaption` is shown, not the name: set both when there is a caption (`nsh/base`'s rule) |
| `TableHeader` | `sticky` | `sticky` | `boolean` | `false` | Stays at the top of the nearest scroll view while the body scrolls under it, filled with `table-sticky-header` so the rows do not show through |
| `TableRow` | `selected` | `selected` | `boolean` | `false` | The row is selected: the selected fill; screen readers hear it selected |
| `TableHead`, `TableCell`, `TableCaption` | `labelClass` / `labelStyle` | `label_class` / `label_style` | | — | The `label` part: the text around each child |
| every part | `class` / `style` | `class` / `style` | | — | The part's root, merged last |
| every part | `children` | `.child(..)` | string, elements | — | Its content |

No events: a plain table has no behavior of its own. A pressable row is `DataTable`'s (`onRowPress`), or a `Button` in
a cell.

### Parts

| Part | What | Customize with |
|---|---|---|
| `Table` | A column, `w-full`, text `foreground` at `font-size-<size>`, tabular figures | `class` / `style` |
| `TableHeader` | A column; with `sticky`, `position: sticky; top: 0` and its fill | `class` / `style` |
| `TableBody`, `TableFooter` | A column | `class` / `style` |
| `TableRow` | A row: min height, bottom edge, hover and selected fills | `class` / `style` |
| `TableHead`, `TableCell` | A cell: padding, vertically centered, one line | `class` / `style` |
| `TableCaption` | Muted text under the table | `class` / `style` |
| `label` | In `TableHead`, `TableCell` and `TableCaption`: a text around each child, one line cut with an ellipsis in cells (`whitespace-nowrap overflow-hidden text-ellipsis line-clamp-1`; a `labelClass` setting `whitespace-*` lifts the clamp), wrapping in the caption; none in a cell holding a library control (Implementation) | `labelClass` / `labelStyle` |

Column widths are the cells' (NSH gaps 1): by default every `TableHead` and `TableCell` takes an equal share of the
row (`flex: 1 1 0`, `min-width: 0`); a column of its own width gives each of its cells the same classes:
`class="w-24 flex-none"` (`flex-none` is needed: a share's basis wins over a width). Alignment is the cell's too:
`class="items-end"` puts a number column's text at the end.

#### Column widths, worked

An HTML table sizes its columns to their content. Here each column is a choice the app writes once, as a
class string, and gives to every cell of that column, the header's included:

```tsx
// One class string per column: a fixed width, a share, an end-aligned share.
const col = {
  invoice: "w-[100px] flex-none", // fixed: 100 points, never grows or shrinks
  status: "flex-1",                // a share (the default; written for clarity)
  method: "flex-[2]",              // twice the share of `status`
  amount: "w-[96px] flex-none items-end", // fixed and its text at the end
};

<Table accessibilityLabel="Invoices">
  <TableHeader>
    <TableRow>
      <TableHead class={col.invoice}>Invoice</TableHead>
      <TableHead class={col.status}>Status</TableHead>
      <TableHead class={col.method}>Method</TableHead>
      <TableHead class={col.amount}>Amount</TableHead>
    </TableRow>
  </TableHeader>
  <TableBody>
    {invoices.map((i) => (
      <TableRow>
        <TableCell class={col.invoice}>{i.id}</TableCell>
        <TableCell class={col.status}>{i.status}</TableCell>
        <TableCell class={col.method}>{i.method}</TableCell>
        <TableCell class={col.amount}>{i.amount}</TableCell>
      </TableRow>
    ))}
  </TableBody>
</Table>
```

- `flex-none` with every fixed width: a share's basis (`flex: 1 1 0`) wins over a width.
- A column as wide as its content does not exist (NSH gaps 1): pick a width that holds the widest value, or let the
  text cut with an ellipsis in a share.
- A footer cell spanning columns takes the sum: `flex-[3]` over three shares, or the fixed widths added up
  (`w-[196px] flex-none`).
- A Rust app keeps the same strings in constants and passes them with `.app_class(..)`.

#### Wide tables

No scroll container is built in (Decisions 1). A table wider than its place gets a min width and sits in the app's
horizontal `Scroll`; its fixed columns keep their widths, its shares divide the min width:

```tsx
<Scroll horizontal class="w-full">
  <Table class="min-w-[720px]" accessibilityLabel="Orders">
    …
  </Table>
</Scroll>
```

A table that scrolls both ways (a long and wide one) nests the horizontal `Scroll` inside the page's vertical one,
with `<TableHeader sticky>` keeping its titles; past a few hundred rows, or with columns that must stay at a side,
it is a [DataTable](data-table.md).

#### Long values

A value longer than its cell is cut with an ellipsis (Decisions 6). Its whole text stays in the cell: screen readers
read all of it, and a copy (below) takes all of it. Sighted users get it from the app, in one of three ways:

- **A tooltip** on the cell, for a pointer: TSX's `tooltip` host prop works on `TableCell`
  (`<TableCell tooltip={<Tooltip>{note}</Tooltip>}>{note}</TableCell>`). A Rust component takes no `tooltip`
  ([Tooltip](tooltip.md) Decisions 6): the cell goes in a `view()` with the tooltip, `flex-row` and the column's
  classes, and the cell inside takes `flex-1`. The cell's padding counts in a share's basis and the view's does not,
  so a share column wrapped this way is a little narrower than its neighbors: wrap the column's header cell too, or
  give the column a fixed width. A tooltip does not reach touch screens.
- **Wrapping** the column: `labelClass="whitespace-normal"` on its cells; the row grows.
- **A wider table** in a horizontal `Scroll` ("Wide tables"), or the full value in a detail view the row opens.

#### Copying cell text

Cell text selects as a browser page's does in desktop browsers (NSH's default for text there). On macOS, Windows,
Linux, iOS and Android it does not select by default, as a native list's labels do not. A table whose values the user
copies (IDs, amounts, addresses) goes in a selectable view: `<View selectable>` around the `Table` lets a drag select
across cells and rows, and a copy separates cells with tabs, so it pastes into a spreadsheet as cells.
`class="select-text"` on one `TableCell` makes its text selectable on its own instead.

## Examples

TSX:

```tsx
import { Scroll, signal, Text, View } from "nsh";
import { Badge, Checkbox, Table, TableBody, TableCaption, TableCell, TableFooter, TableHead, TableHeader, TableRow } from "nsh-longbridge";

const invoices = [
  { id: "INV001", status: "Paid", method: "Credit Card", amount: "$250.00" },
  { id: "INV002", status: "Pending", method: "PayPal", amount: "$150.00" },
  { id: "INV003", status: "Unpaid", method: "Bank Transfer", amount: "$350.00" },
];

<Table accessibilityLabel="Recent invoices">
  <TableHeader>
    <TableRow>
      <TableHead class="w-[100px] flex-none">Invoice</TableHead>
      <TableHead>Status</TableHead>
      <TableHead>Method</TableHead>
      <TableHead class="items-end">Amount</TableHead>
    </TableRow>
  </TableHeader>
  <TableBody>
    {invoices.map((invoice) => (
      <TableRow>
        <TableCell class="w-[100px] flex-none font-medium">{invoice.id}</TableCell>
        <TableCell>{invoice.status}</TableCell>
        <TableCell>{invoice.method}</TableCell>
        <TableCell class="items-end">{invoice.amount}</TableCell>
      </TableRow>
    ))}
  </TableBody>
  <TableFooter>
    <TableRow>
      <TableCell class="flex-[3]">Total</TableCell>
      <TableCell class="items-end">$750.00</TableCell>
    </TableRow>
  </TableFooter>
  <TableCaption>A list of your recent invoices.</TableCaption>
</Table>

// Rows the user picks: a box per row, "select all" in the header (the Checkbox page's table).
const picked = signal<string[]>([]);
const all = () => picked().length === invoices.length;

<Table size="md" accessibilityLabel="Invoices">
  <TableHeader>
    <TableRow>
      <TableHead class="w-8 flex-none">
        <Checkbox
          accessibilityLabel="Select all"
          checked={all()}
          indeterminate={picked().length > 0 && !all()}
          onChange={({ checked }) => picked.set(checked ? invoices.map((i) => i.id) : [])}
        />
      </TableHead>
      <TableHead>Invoice</TableHead>
      <TableHead class="items-end">Amount</TableHead>
    </TableRow>
  </TableHeader>
  <TableBody>
    {invoices.map((invoice) => (
      <TableRow selected={picked().includes(invoice.id)}>
        <TableCell class="w-8 flex-none">
          <Checkbox
            accessibilityLabel={`Select ${invoice.id}`}
            checked={picked().includes(invoice.id)}
            onChange={({ checked }) =>
              picked.set(checked ? [...picked(), invoice.id] : picked().filter((id) => id !== invoice.id))
            }
          />
        </TableCell>
        <TableCell>
          <View class="flex-row items-center gap-2">
            <Text>{invoice.id}</Text>
            {invoice.status === "Pending" && <Badge variant="secondary">Pending</Badge>}
          </View>
        </TableCell>
        <TableCell class="items-end">{invoice.amount}</TableCell>
      </TableRow>
    ))}
  </TableBody>
</Table>

// A long table in a scroll view: the titles stay.
<Scroll class="h-80">
  <Table accessibilityLabel="Members">
    <TableHeader sticky>…</TableHeader>
    <TableBody>…</TableBody>
  </Table>
</Scroll>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Size, table, table_body, table_caption, table_cell, table_head, table_header, table_row};

table()
    .size(Size::Sm)
    .accessibility_label("Recent invoices")
    .child(table_header().child(
        table_row()
            .child(table_head().app_class(Some("w-[100px] flex-none".into())).child("Invoice"))
            .child(table_head().child("Status"))
            .child(table_head().app_class(Some("items-end".into())).child("Amount")),
    ))
    .child(table_body().child(
        table_row()
            .selected(true)
            .child(table_cell().app_class(Some("w-[100px] flex-none".into())).child("INV001"))
            .child(table_cell().child("Paid"))
            .child(table_cell().app_class(Some("items-end".into())).child("$250.00")),
    ))
    .child(table_caption().child("A list of your recent invoices."))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `table-row-height-xs`, `table-row-height-sm`, `table-row-height-md`, `table-row-height-lg`, `table-head-height-xs`, `table-head-height-sm`, `table-head-height-md`, `table-head-height-lg`, `table-cell-padding-x`, `table-cell-padding-y`, `table-border`, `table-head-foreground`, `table-row-hover`, `table-row-selected`, `table-footer`, `table-sticky-header`, `table-caption-foreground`, `table-caption-gap`.

## Full spec

[docs/components/table.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/table.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
