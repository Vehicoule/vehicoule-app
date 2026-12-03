<!-- Generated from docs/components/calendar.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Calendar

## Usage

- A date or a range of dates shown on the page itself: a booking's nights, a report's period, a schedule beside a
  list, a calendar in a `Card` or a `Popover` of the app's own.
- Search terms: calendar, date grid, month view, day picker, range calendar, date range.

## When not to use

| Need | Use instead |
|---|---|
| A date in a form field that opens a calendar | [DatePicker](date-picker.md) |
| The system's own date wheel or dialog on a phone | `nsh/mobile`'s `DateTimePicker` (not this library's look) |
| A time of day alone | `nsh/base`'s `TimeField` (wrapped later; see DatePicker's NSH gaps) |
| Several separate dates (React DayPicker's `mode="multiple"`) | Not offered yet: NSH gaps 1 |
| Events laid out on days (an agenda, a week planner) | An app's own view: this is a picker, not a scheduler |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `Calendar` | `<Calendar>` | `calendar()` | The calendar: header, weekdays, days; the month and year views |

`nsh/base` exports a `Calendar` too (`nsh_base::calendar()`); an app using both renames one.

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `CalendarValue` / `CalendarValue` (`nsh/base`'s) | uncontrolled | The value: an ISO date, `[start, end]` with `range`, `null` for none. Set, the app owns it and sets it in `onChange` |
| `defaultValue` | `default_value` | `CalendarValue` / `Date` | `null` | The first value while `value` is not set |
| `range` | `range` | `boolean` | `false` | Pick a range: the first press starts it, the second ends it |
| `numberOfMonths` | `number_of_months` | `number` / `u32` | `1` | Months side by side, at least 1; one in a window narrower than `md` (768), see "Several months" |
| `firstDayOfWeek` | `first_day_of_week` | `number` / `Option<u32>` | the user's | The weeks' first day, `0` Sunday to `6` Saturday; unset, `localeSettings().firstDayOfWeek % 7` |
| `disabledMatcher` | `disabled_matcher` | `DateMatcher` / `Matcher` (`nsh/base`'s) | — | The days that cannot be picked: `[0, 6]` (weekdays, Sunday 0), `{ before, after }`, `{ from, to }`, or `(date: string) => boolean` (pure: asked once per shown day) |
| `yearRange` | `year_range` | `[number, number]` / `YearRange` | 50 years either side of this one | The years the year view pages through, `[start, end)` |
| `size` | `size` | `Size` | `"md"` | The cells, the type and the icons; see Variants and sizes |
| `previousAccessibilityLabel` | `previous_accessibility_label` | `string` | "Go to the previous month" (`labels`) | What screen readers say for Previous |
| `nextAccessibilityLabel` | `next_accessibility_label` | `string` | "Go to the next month" (`labels`) | What screen readers say for Next |
| `renderItem` | `render_item` | `(entry: CalendarEntry) => element` / `Renderer<CalendarEntry>` | — | A day's label in place of its number (the number with a price under it, an event dot); called for days only, the other items keep the library's labels. The library still draws the cell, the band, the square and every state. `entry` is what the day is, never its state |
| `class` / `style` | `class` / `style` | | | The root: fill, padding, a border (`class="rounded-md border shadow-sm"`) |
| `headerClass` / `headerStyle` | `header_class` / `header_style` | | | The header: Previous, the toggles (or the months' titles), Next |
| `bodyClass` / `bodyStyle` | `body_class` / `body_style` | | | The body: the months side by side, or the month or year view |
| `monthClass` / `monthStyle` | `month_class` / `month_style` | | | Each month of the day view: its weekdays and weeks |
| `rowClass` / `rowStyle` | `row_class` / `row_style` | | | Each row: the weekdays, a week, a row of months or years |
| `itemClass` / `itemStyle` | `item_class` / `item_style` | | | Each item (a day cell, a weekday, a toggle, Previous / Next, a month, a year): `itemStyle` merged after the library's and wins; `itemClass` after the library's generated classes. States are `nsh/base`'s variants (Built on) |

`CalendarValue`, `DateMatcher` and `CalendarEntry` are `nsh/base`'s TypeScript types; the library's generated
declarations declare them too (the same types), so a TSX app imports them from `nsh-longbridge`, as `Select`'s
`SelectItem`.

### Events

| TSX | Rust (`CalendarEvent`) | Payload | When |
|---|---|---|---|
| `onChange` | `Change(Date)` | `{ value: CalendarValue }` | The user picked a complete value: a day, or a range's end. A `value` the app passes is never reported |

`nsh/base`'s, forwarded (React DayPicker's `onSelect`).

### Parts

| Part | What | Customize with |
|---|---|---|
| root | The calendar's box: fill and padding | `class` / `style` |
| header | Previous, the month and year toggles (one month) or the months' titles (several), Next | `headerClass` / `headerStyle` |
| body | The months, or the month or year view | `bodyClass` / `bodyStyle` |
| month | One month: its weekdays' row and its weeks | `monthClass` / `monthStyle` |
| row | A row of weekdays, days, months or years | `rowClass` / `rowStyle` |
| item | Every pressable or label: a day cell, a weekday, a toggle, a title, Previous, Next, a month, a year | `itemClass` / `itemStyle`, `renderItem` for its label |

Every part is `nsh/base`'s; the library writes its look into them. The day's band and square are the library's
content inside the item (not separate parts): `itemClass` with `group-*` variants restyles them only as far as an
app's class on the item can (a fill on the item shows behind the band); the tokens change them.

### Dates in TSX and Rust

One rule for every date component of this library ([DatePicker](date-picker.md) too), which is `nsh/base`'s:

- **TSX: ISO strings, the forms of HTML's inputs.** A date is `"2026-10-28"` (`<input type="date">`); a range is
  `[start, end]`, either `null` while unset; with a time (DatePicker) `"2026-10-28T09:30"` or `"2026-10-28T09:30:15"`
  (`<input type="datetime-local">`); `null` is none. A value that does not parse is a prop error (logged), as
  `nsh/base`'s.
- **Not JS `Date` objects.** A JS `Date` is an instant (milliseconds since 1970 UTC), not a day on a calendar: the
  same `Date` is the 27th in New York and the 28th in Tokyo, which is why React DayPicker needs a `timeZone` prop
  and warns of days off by one. A calendar picks a civil date, which an ISO date string is exactly; the app decides
  which zone it belongs to when it turns it into an instant.
- **Converting in TSX**: build the string from a `Date`'s local fields, never with `toISOString()` (which is UTC and
  can move the day):

  ```ts
  const isoDate = (d: Date) =>
    `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  const fromIsoDate = (s: string) => {
    const [y, m, d] = s.split("-").map(Number);
    return new Date(y, m - 1, d); // local midnight
  };
  ```

  ISO dates compare as strings (`a < b`) and sort as strings, which is what `disabledMatcher`'s function and a
  range's checks need.
- **Rust: `chrono`.** A date is `chrono::NaiveDate`, a date and time `chrono::NaiveDateTime`, a time
  `chrono::NaiveTime` (no zone, as the strings). The values are `nsh/base`'s enums, re-exported by this library:
  `Date::Single(Option<NaiveDate>)` / `Date::Range(Option<NaiveDate>, Option<NaiveDate>)` (with `From<NaiveDate>`
  and `From<(NaiveDate, NaiveDate)>`), DatePicker's `DateTime` the same over `NaiveDateTime`. The library re-exports
  `chrono` (`nsh_longbridge::chrono`), the version `nsh/base` uses, so a Rust app builds dates with the same crate.
- **Today** is the device's local date (`nsh/base`'s, from the engine's clock and the local offset), the same in
  TSX and Rust.

### Names

Month and weekday names are this library's own words (conventions: English by default, translated by the app):

| Where | English | `labels` keys |
|---|---|---|
| Weekdays over the days | `Su` `Mo` `Tu` `We` `Th` `Fr` `Sa` (React DayPicker's default, `EEEEEE`) | `weekday-0` … `weekday-6` (Sunday 0) |
| The months' titles (several months) | `January` … `December` | `month-1` … `month-12` |
| The month toggle, the month view | `Jan` … `Dec` (`Intl`'s `month: "short"`) | `month-short-1` … `month-short-12` |
| Previous / Next (screen readers) | `Go to the previous month` / `Go to the next month` (React DayPicker's) | `previous-month`, `next-month` |

Years and day numbers are written in ASCII digits. A TSX app translates the names with `Intl` in its translator:

```ts
import { locale } from "nsh";
import { setTranslator } from "nsh-longbridge";

const month = new Intl.DateTimeFormat(locale(), { month: "long" });
const short = new Intl.DateTimeFormat(locale(), { month: "short" });
const weekday = new Intl.DateTimeFormat(locale(), { weekday: "narrow" });
setTranslator((key) => {
  const [kind, n] = [key.replace(/-\d+$/, ""), Number(key.split("-").pop())];
  if (kind === "month") return month.format(new Date(2026, n - 1, 1));
  if (kind === "month-short") return short.format(new Date(2026, n - 1, 1));
  if (kind === "weekday") return weekday.format(new Date(2026, 1, 1 + n)); // 2026-02-01 is a Sunday
  return null; // the library's other words: English, or the app's table
});
```

A Rust app answers the same keys in `labels::set_translator` (from its own translations: NSH has no locale-aware
month names in Rust, NSH gaps 3).

## Examples

TSX:

```tsx
import { signal, Text, View } from "nsh";
import { Calendar, type CalendarValue } from "nsh-longbridge";

const day = signal<CalendarValue>("2026-11-26");

<Calendar
  class="rounded-md border shadow-sm"
  value={day()}
  onChange={({ value }) => day.set(value)}
/>

// A range over two months; weekends and past days cannot be picked.
const today = isoDate(new Date()); // see "Dates in TSX and Rust"
const trip = signal<CalendarValue>([null, null]);

<Calendar
  range
  numberOfMonths={2}
  value={trip()}
  onChange={({ value }) => trip.set(value)}
  disabledMatcher={(date) => date < today || [0, 6].includes(fromIsoDate(date).getDay())}
/>

// Weeks from Monday whatever the user's settings; small; a price under each day.
<Calendar
  size="sm"
  firstDayOfWeek={1}
  defaultValue="2026-12-01"
  renderItem={(entry) => (
    <View class="items-center">
      <Text>{entry.value}</Text>
      <Text class="text-xs opacity-70">{priceOf(entry.date)}</Text>
    </View>
  )}
/>
```

With NSH 0.7.0, write a string child inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)); `renderItem`'s
elements follow the same rule. `renderItem` is called for days only.

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{CalendarValue, Date, Matcher, calendar, chrono::NaiveDate};

let day = signal(Date::from(NaiveDate::from_ymd_opt(2026, 11, 26).unwrap()));

calendar()
    .app_class(Some("rounded-md border shadow-sm".into()))
    .value(move || CalendarValue::Controlled(day.get()))
    .on_change(move |value: &Date| day.set(*value))

// A range over two months, weekends disabled.
calendar()
    .range(true)
    .number_of_months(2)
    .disabled_matcher(Some(Matcher::from(vec![0, 6])))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `calendar-background`, `calendar-padding`, `calendar-gap`, `calendar-month-gap`, `calendar-row-gap`, `calendar-cell-size-xs`, `calendar-cell-size-sm`, `calendar-cell-size-md`, `calendar-cell-size-lg`, `calendar-caption-font-size`, `calendar-weekday-font-size`, `calendar-weekday-foreground`, `calendar-day-foreground`, `calendar-outside-foreground`, `calendar-today`, `calendar-today-foreground`, `calendar-selected`, `calendar-selected-foreground`, `calendar-range`, `calendar-range-foreground`.

## Full spec

[docs/components/calendar.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/calendar.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
