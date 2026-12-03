<!-- Generated from docs/components/date-picker.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# DatePicker

## Usage

- A date in a form: a due date, a birth date, a delivery day; a range: a report's period, a stay; a date and time: a
  meeting's start, a reminder.
- `confirm`: a choice that costs something to change (a report's period that reloads a dashboard, a filter over many
  rows): nothing is committed until Apply, the popup holds typed Start and End fields, and each preset shows the dates
  it stands for.
- Search terms: date picker, date input, date field, date range picker, date time picker, calendar dropdown.

## When not to use

| Need | Use instead |
|---|---|
| The days always shown on the page | [Calendar](calendar.md) |
| The system's own wheel or dialog on a phone | `nsh/mobile`'s `DateTimePicker` (the system's look, not this library's) |
| A time of day without a date | `nsh/base`'s `TimeField` (this library's later; NSH gaps 7) |
| Typing a date as text in the field itself, or words ("next Friday") | An [Input](input.md) of the app's own with its own parsing; the field is not editable as text (NSH gaps 6). With `confirm` the popup has typed fields (desktops) |
| A month or a year alone | A [Select](select.md) of months or years |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `DatePicker` | `<DatePicker>` | `date_picker()` | The field, the popup or sheet with the calendar, presets and the time |

`nsh/base` exports a `DatePicker` too; an app using both renames one.

### Props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `DatePickerValue` / `DatePickerValue` (`nsh/base`'s) | uncontrolled | An ISO date, `[start, end]` with `range`, a date and time with `timePrecision` (`"2026-10-28T09:30"`), `null` for none ([Calendar, "Dates in TSX and Rust"](calendar.md#dates-in-tsx-and-rust)) |
| `defaultValue` | `default_value` | `DatePickerValue` / `DateTime` | `null` | The first value while uncontrolled |
| `range` | `range` | `boolean` | `false` | Pick a range: the first press starts it, the second ends it and closes the popup (with `confirm`, keeps it open) |
| `confirm` | `confirm` | `boolean` | `false` | Nothing is committed until Apply: a pick or a preset fills the calendar and the typed fields, Cancel and Apply at the popup's foot, Escape, a press outside and Cancel drop the pending value; desktops get typed Start / End fields (Date for a single date), each preset its dates. Read once, when the picker is made; no effect in a terminal |
| `placeholder` | `placeholder` | `string` | "Pick a date" (`labels`) | What the field shows without a value |
| `dateFormat` | `date_format` | `string` | `"%b %-d, %Y"` (`Oct 28, 2026`) | How the field shows the value and screen readers hear it, in `chrono`'s format; a range's ends joined by the library's `value-range` words (`Oct 5, 2026 – Oct 9, 2026`, translated with `setTranslator`, as Slider's two values); with `timePrecision`, the time after a space (`%H:%M`, `%I:%M %p` by `hourCycle`, with `:%S` at seconds) |
| `size` | `size` | `Size` | `"md"` | The field's height, type, padding and icon, and the calendar's cells |
| `disabled` | `disabled` | `boolean` | `false` | It does not open, takes no focus, is dimmed; also while its `Field` is disabled |
| `invalid` | `invalid` | `boolean` | `false` | The app's checks reject the value: the field look's red edge and ring; screen readers say invalid; also while its `Field` is invalid |
| `open` / `defaultOpen` | `open` / `default_open` | `boolean` | uncontrolled / `false` | The popup's open state |
| `timePrecision` | `time_precision` | `"minute"` \| `"second"` / `Option<TimePrecision>` | — | Edit the time of day too (a single date only): a time row under the calendar |
| `hourCycle` | `hour_cycle` | `"h23"` \| `"h12"` / `Option<HourCycle>` | the user's | How the time field counts the hours; unset, `localeSettings()`'s (12-hour where the user's is) |
| `defaultTime` | `default_time` | `string` / `Option<TimeOfDay>` | `"00:00"` | The time a date gets before the user sets one |
| `presets` | `presets` | `DateRangePreset[]` / `Vec<DateRangePreset>` | `[]` | Buttons beside the calendar that set the value: `{ label, value }` ("Today", "Last 7 days"); with `confirm` they fill the calendar instead, and on desktops show the dates they stand for under the label |
| `numberOfMonths` | `number_of_months` | `number` | `1` | As Calendar's (one below `md`) |
| `firstDayOfWeek` | `first_day_of_week` | `number` / `Option<u32>` | the user's | As Calendar's |
| `disabledMatcher` | `disabled_matcher` | `DateMatcher` / `Matcher` | — | As Calendar's |
| `yearRange` | `year_range` | `[number, number]` / `YearRange` | 50 years either side | As Calendar's |
| `placement` | `placement` | `Placement` | `"bottom"` | Desktops: the side of the field the popup goes on |
| `align` | `align` | `Align` | `"start"` | Desktops: the alignment along it: the popup starts where the field does |
| `trigger` | `trigger` | element (slot) | the library's field | The app's own trigger in place of the field (an icon `Button` in a toolbar); it is placed against and announced as the combobox |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call it; set it even beside a `Label` (Input's G1) |
| `timeAccessibilityLabel` | `time_accessibility_label` | `string` | "Time" (`labels`) | What screen readers call the time field |
| `renderItem` | `render_item` | as Calendar's | — | As Calendar's: a day's label inside the library's cell (days only) |
| `class` / `style` | `class` / `style` | | | The root, the box the field fills: width and layout (`w-[240px]`, `w-full`) |
| `triggerClass` / `triggerStyle` | `trigger_class` / `trigger_style` | | | The field, merged over the field look |
| `valueClass` / `valueStyle` | `value_class` / `value_style` | | | The field's text (the value or the placeholder) |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The field's `calendar` icon |
| `contentClass` / `contentStyle` | `content_class` / `content_style` | | | The popup or sheet surface, as Select's: `contentStyle` wins over the library's look, `contentClass` only adds to it |
| `calendarClass` / `calendarStyle` | `calendar_class` / `calendar_style` | | | The calendar's box in the popup |
| `itemClass` / `itemStyle` | `item_class` / `item_style` | | | The calendar's items, as Calendar's |
| `presetsClass` / `presetsStyle` | `presets_class` / `presets_style` | | | The presets' column (row in a sheet) |
| `presetClass` / `presetStyle` | `preset_class` / `preset_style` | | | Each preset button |
| `presetDescriptionClass` / `presetDescriptionStyle` | `preset_description_class` / `preset_description_style` | | | `confirm`, desktops: each preset's dates line (`hidden` hides it) |
| `fieldsClass` / `fieldsStyle` | `fields_class` / `fields_style` | | | `confirm`, desktops: the row of typed fields above the calendar |
| `footerClass` / `footerStyle` | `footer_class` / `footer_style` | | | The footer: with `confirm`, Cancel and Apply (and, in the sheet, the pending value); without it, Done under a time on desktops |
| `timeClass` / `timeStyle` | `time_class` / `time_style` | | | The time row: its label and the time field |
| `timeFieldClass` / `timeFieldStyle` | `time_field_class` / `time_field_style` | | | The time field (the field look around the segments) |
| `segmentClass` / `segmentStyle` | `segment_class` / `segment_style` | | | Each segment of the time (hours, minutes, seconds, AM / PM) |

Not exposed in P3, though `nsh/base` has them: `cleanable` and its clear button (as Select's: added later with a
look; until then nothing clears the value from the keyboard, NSH gaps 16), `timeLabel` (the library's "Time"),
`renderSegment`, the calendar's `headerClass` … `rowStyle` (the calendar look; `calendarClass` and `itemClass`
reach what an app restyles), `popupStartingClass` / `popupEndingClass` (the library's motion; `popover-animate` 0 turns
it off), `backdropClass` (the `overlay` token), `offset` / `margin` (the `popover-offset` / `popover-margin`
tokens), the previous / next labels (Calendar's defaults; `labels`).

`DatePickerValue`, `DateRangePreset`, `DateMatcher` and `CalendarEntry` are `nsh/base`'s TypeScript types, declared
again by the library's declarations; in Rust `DateTime`, `DatePickerValue`, `PickedDate`, `DateRangePreset`,
`TimePrecision`, `HourCycle` (`nsh/base`'s two-valued one, not `nsh_core::platform::HourCycle`) and `TimeOfDay` are
`nsh/base`'s, re-exported.

### Events

| TSX | Rust (`DatePickerEvent`) | Payload | When |
|---|---|---|---|
| `onChange` | `Change(PickedDate)` | `{ value: DatePickerValue }` | The user changed the value: a day, a range's end, a preset, the time; with `confirm`, only Apply |
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }` | The user asks to open or close it (`"triggerPress"`, `"select"`, `"pressOutside"`, `"cancel"`) |
| `onOpen` / `onClose` | `Open` / `Close` | — | The popup is all there / all gone |
| `onCancel` | `Cancel` | — | Closed without a choice: Escape, back, a press outside or on the backdrop; with `confirm`, Cancel too |

`nsh/base`'s, forwarded (with `confirm`, `Popover`'s and `Sheet`'s, as the same events). Apply reports
`onOpenChange({ open: false, reason: "select" })`, Cancel `"cancel"`. In Rust `PickedDate` holds the `value` (a `DateTime`) and the picker's `time_precision`.

### Ref

TSX: `ref={due}` gives a `DatePickerRef`, into a variable or a signal (`const due = signal<DatePickerRef>()`); Rust: a
`ComponentRef<DatePicker>` (`component_ref::<DatePicker>()`), whose `api::<DatePickerApi>()` has the methods.
`DatePickerRef` joins `FieldRef`'s union, so a `Label`'s `htmlFor` or a `FieldLabel` focuses it (Field, Decisions 3).

| Method | Notes |
|---|---|
| `focus()` | Gives the trigger the keyboard focus, without opening it; does nothing while disabled |

### Parts

| Part | What | Customize with |
|---|---|---|
| root | `nsh/base`'s view: the box the field fills | `class` / `style` |
| trigger | The field: the icon and the value, or the app's `trigger` | `triggerClass` / `triggerStyle` |
| value | The value in `dateFormat`, or the placeholder | `valueClass` / `valueStyle` |
| icon | The `calendar` icon | `iconClass` / `iconStyle` |
| content | The popup or the sheet | `contentClass` / `contentStyle` |
| calendar | The calendar in it | `calendarClass` / `calendarStyle`, `itemClass` / `itemStyle`, `renderItem` |
| presets, preset | The presets' column and each button | `presetsClass` / `presetsStyle`, `presetClass` / `presetStyle` |
| time, time field, segment | The time row, its field, each segment | `timeClass` / `timeStyle`, `timeFieldClass` / `timeFieldStyle`, `segmentClass` / `segmentStyle` |
| preset description | `confirm`, desktops: the dates under a preset's label | `presetDescriptionClass` / `presetDescriptionStyle` |
| fields | `confirm`, desktops: the typed fields' row, each a label over an [Input](input.md) | `fieldsClass` / `fieldsStyle` |
| footer | `confirm`: Cancel and Apply ([Button](button.md)s), in the sheet the pending value above them; without `confirm`, with `timePrecision` on desktops: Done (a [Button](button.md)) | `footerClass` / `footerStyle` |

## Examples

TSX:

```tsx
import { signal } from "nsh";
import { Button, DatePicker, type DatePickerValue, Field, FieldError, FieldLabel } from "nsh-longbridge";

const due = signal<DatePickerValue>(null);

<DatePicker
  class="w-[240px]"
  value={due()}
  onChange={({ value }) => due.set(value)}
  accessibilityLabel="Due date"
/>

// A range over two months, from Monday, with presets.
const stay = signal<DatePickerValue>(["2026-12-20", "2027-01-03"]);
const today = isoDate(new Date()); // Calendar, "Dates in TSX and Rust"

<DatePicker
  class="w-[300px]"
  range
  numberOfMonths={2}
  firstDayOfWeek={1}
  value={stay()}
  onChange={({ value }) => stay.set(value)}
  disabledMatcher={{ before: today }}
  presets={[
    { label: "This week", value: [weekStart(today), weekEnd(today)] },
    { label: "Next 7 days", value: [today, addDays(today, 6)] },
  ]}
  accessibilityLabel="Stay"
/>

// A date and time, 24-hour whatever the user's settings, a numeric format.
<DatePicker
  timePrecision="minute"
  hourCycle="h23"
  dateFormat="%Y-%m-%d"
  defaultTime="09:00"
  defaultValue="2026-11-26T09:00"
  accessibilityLabel="Meeting start"
/>

// In a Field: the label focuses it, the field's error describes it and makes it invalid.
<Field invalid={due() === null}>
  <FieldLabel>Due date</FieldLabel>
  <DatePicker value={due()} onChange={({ value }) => due.set(value)} accessibilityLabel="Due date" />
  <FieldError>Pick a due date.</FieldError>
</Field>

// An icon button in a toolbar opens it.
<DatePicker
  trigger={<Button variant="ghost" iconOnly icon="calendar" accessibilityLabel="Jump to date" />}
  onChange={({ value }) => jumpTo(value)}
/>

// A report's period: two months, presets showing their dates, typed fields, nothing reloads until Apply.
const period = signal<DatePickerValue>([addDays(today, -6), today]);

<DatePicker
  class="w-[280px]"
  range
  confirm
  numberOfMonths={2}
  value={period()}
  onChange={({ value }) => period.set(value)}
  disabledMatcher={{ after: today }}
  presets={[
    { label: "Last 7 days", value: [addDays(today, -6), today] },
    { label: "Last 30 days", value: [addDays(today, -29), today] },
    { label: "Last month", value: [monthStart(addMonths(today, -1)), monthEnd(addMonths(today, -1))] },
    { label: "Year to date", value: [yearStart(today), today] },
  ]}
  accessibilityLabel="Report period"
/>
```

`weekStart`, `weekEnd`, `addDays`, `addMonths`, `monthStart`, `monthEnd` and `yearStart` are the app's helpers on ISO strings. With NSH 0.7.0, a string child is written
inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    DatePickerValue, DateTime, PickedDate, Size, TimePrecision, chrono::NaiveDate, date_picker,
};

let due = signal(DateTime::Single(None));

date_picker()
    .app_class(Some("w-[240px]".into()))
    .value(move || DatePickerValue::Controlled(due.get()))
    .on_change(move |picked: &PickedDate| due.set(picked.value))
    .accessibility_label("Due date")

// A date and time, small.
date_picker()
    .size(Size::Sm)
    .time_precision(Some(TimePrecision::Minute))
    .default_value(DateTime::from(
        NaiveDate::from_ymd_opt(2026, 11, 26).unwrap().and_hms_opt(9, 0, 0).unwrap(),
    ))
    .accessibility_label("Meeting start")

// A report's period, applied with Apply.
let period = signal(DateTime::from((d(2026, 9, 1), d(2026, 9, 30))));
date_picker()
    .range(true)
    .confirm(true)
    .number_of_months(2)
    .value(move || DatePickerValue::Controlled(period.get()))
    .on_change(move |picked: &PickedDate| period.set(picked.value))
    .presets(vec![
        DateRangePreset::range("Last month", d(2026, 10, 1), d(2026, 10, 31)),
        DateRangePreset::range("This quarter", d(2026, 10, 1), d(2026, 12, 31)),
    ])
    .accessibility_label("Report period")
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `date-picker-trigger-hover`, `date-picker-segment-focus`, `date-picker-segment-focus-foreground`, `date-picker-preset-description`.

## Full spec

[docs/components/date-picker.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/date-picker.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
