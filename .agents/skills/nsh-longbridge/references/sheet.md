<!-- Generated from docs/components/sheet.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Sheet

## Usage

- Navigation on a narrow window (a menu that slides in from the left), filters beside a list, the details or the
  edit form of a row, settings of the current page: content the user works with next to the page, which is put back
  when it closes.
- Search terms: sheet, side sheet, side panel, slide-over, off-canvas, flyout panel, navigation drawer.

## When not to use

| Need | Use instead |
|---|---|
| A form or a decision in the middle of the window | `Dialog` |
| Confirm a destructive or irreversible action | `AlertDialog` |
| A bottom sheet the user drags between heights (detents), with a grabber, closed by a swipe down | `nsh/base`'s `Sheet` (this library's `Drawer` comes later, on it) |
| Content next to what opened it, that does not block the page | `Popover` |
| A panel that stays beside the page while the user works in both (a sidebar, an inspector) | The app's own layout (`nsh/base`'s `SplitView`, a resizable pane) |
| A full page on a phone | `nsh/base`'s `NavStack` page |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `Sheet` | `<Sheet>` | `sheet()` | The root: open state, trigger, the modal while open |
| `SheetContent` | `<SheetContent>` | `sheet_content()` | The overlay and the panel at an edge; its children are the panel's content |
| `SheetHeader` | `<SheetHeader>` | `sheet_header()` | A padded column holding the title and the description |
| `SheetTitle` | `<SheetTitle>` | `sheet_title()` | The title: the sheet's accessible name; a `header` |
| `SheetDescription` | `<SheetDescription>` | `sheet_description()` | What the sheet is about: its accessible description |
| `SheetFooter` | `<SheetFooter>` | `sheet_footer()` | A padded column of buttons at the panel's bottom |
| `SheetClose` | `<SheetClose>` | `sheet_close()` | A `Button` that closes the sheet |

`nsh/base` also exports a `Sheet` (and Rust's `nsh_base::sheet()`, `SheetEvent`); an app using both renames one
(`import { Sheet as BaseSheet } from "nsh/base"`), as the conventions say.

### `Sheet` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `open` | `open` | `boolean?` / `Prop<Option<bool>>` | uncontrolled | Open (controlled): the app owns it and changes it in `onOpenChange` |
| `defaultOpen` | `default_open` | `boolean` | `false` | Open at first, while `open` is not set |
| `trigger` | `trigger` | element (slot) | — | What opens it: pressing it requests `open: true` (`"triggerPress"`); `expanded` while open |
| `closeOnEscape` | `close_on_escape` | `boolean` | `true` | Escape and back close it; either way `onCancel` hears them |
| `closeOnBackdropPress` | `close_on_backdrop_press` | `boolean` | `true` | A press on the overlay closes it; either way `onCancel` hears it |
| `autoFocus` | `auto_focus` | `boolean` | `true` | Opening it gives the keyboard focus to its first control (desktops and the web, NSH's); `false` opens it with no control focused until Tab. Closing still gives the focus back (`nsh/base`'s `Sheet` prop, dialog.md Decisions 12) |
| `accessibilityLabel` | `accessibility_label` | `string?` | the title's text | Its name for screen readers, when there is no `SheetTitle` or it should say something else |
| `toasts` | `toasts` | `boolean` | `true` | Toasts show above it while it is the topmost open modal; `false` keeps them below it, under its overlay |
| `children` | `.child(..)` | elements | — | Usually one `SheetContent`; made on each opening (lazy) |

No `class` / `style`: the root draws nothing; the panel's are `SheetContent`'s.

### `SheetContent` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `side` | `side` | `"right" \| "left" \| "top" \| "bottom"` / `Placement` (NSH's) | `"right"` | The edge the panel is at and slides in from (`nsh/base`'s `Sheet`'s name and type). See "Sides" |
| `showCloseButton` | `show_close_button` | `boolean` | `true` | The "×" button at the panel's top right (`DialogContent`'s name) |
| `class` / `style` | `class` / `style` | | | The panel, merged last (`class="sm:max-w-[540px]"`, `class="w-[480px] sm:max-w-none"`: "Variants and sizes") |
| `overlayClass` / `overlayStyle` | `overlay_class` / `overlay_style` | | | The overlay behind the panel |
| `closeClass` / `closeStyle` | `close_class` / `close_style` | | | The "×" button |
| `children` | `.child(..)` | elements | — | The panel's content: header, body, footer |

### Other parts' props

`SheetHeader`, `SheetTitle`, `SheetDescription` and `SheetFooter` take `children`, `class` and `style` (each part is a
component: NSH's host props). String children of `SheetTitle` and `SheetDescription` are wrapped in a text that takes
their styles.

`SheetClose` takes `DialogClose`'s props and events (`DialogCloseProps`, `ButtonEvent`; dialog.md "Other parts'
props"): `Button`'s props but `selected`, `expanded`, `role` and `hitSlop`, with `variant` defaulting to `"outline"`;
`onPress(e)`, `onFocus`, `onBlur`. A press requests `open: false` with `reason` `"select"`, then calls the app's
`onPress`.

### Events (`Sheet`)

| TSX | Rust (`SheetEvent`) | Payload | When |
|---|---|---|---|
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }`: `"triggerPress"` (the trigger), `"cancel"` (Escape, back, the "×"), `"backdropPress"` (the overlay), `"select"` (a `SheetClose`) | Every request of the user to open or close, before it applies; not the app's own `open` changes |
| `onOpen` | `Open` | — | It is all there, after its entrance started (refs inside name their views) |
| `onClose` | `Close` | — | It is all gone, after its exit, whoever closed it |
| `onCancel` | `Cancel` | — | Each attempt to close it without choosing (Escape, back, the overlay, the "×"), whether or not it closed |

The same events, payloads and reasons as `Dialog`'s; no `"swipe"`: a `Sheet` is not swiped away (Decisions 1).

### Rust

```rust
sheet()
    .open(move || Some(open.get()))
    .on_open_change(move |e: &SheetEvent| if let SheetEvent::OpenChange(next, _) = e { open.set(*next) })
    .trigger(button().variant(ButtonVariant::Outline).child("Filters"))
    .child(sheet_content().side(Placement::Left).child(/* … */))
```

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Button, Input, Label, Sheet, SheetClose, SheetContent, SheetDescription, SheetFooter, SheetHeader, SheetTitle } from "nsh-longbridge";

// Uncontrolled, at the right, opened by its trigger.
<Sheet trigger={<Button variant="outline">Edit profile</Button>}>
  <SheetContent>
    <SheetHeader>
      <SheetTitle>Edit profile</SheetTitle>
      <SheetDescription>Make changes to your profile here. Click save when you're done.</SheetDescription>
    </SheetHeader>
    <View class="gap-3 px-4">
      <Label>Name</Label>
      <Input defaultValue="Pedro Duarte" />
    </View>
    <SheetFooter>
      <Button onPress={save}>Save changes</Button>
      <SheetClose>Close</SheetClose>
    </SheetFooter>
  </SheetContent>
</Sheet>

// Navigation from the left, controlled.
const open = signal(false);
<Sheet open={open()} onOpenChange={({ open: next }) => open.set(next)}>
  <SheetContent side="left" showCloseButton={false}>…</SheetContent>
</Sheet>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    ButtonVariant, SheetEvent, button, sheet, sheet_close, sheet_content, sheet_description, sheet_footer,
    sheet_header, sheet_title,
};

let open = signal(false);

sheet()
    .open(move || Some(open.get()))
    .on_open_change(move |e: &SheetEvent| {
        if let SheetEvent::OpenChange(next, _reason) = e {
            open.set(*next);
        }
    })
    .trigger(button().variant(ButtonVariant::Outline).child("Filters"))
    .child(
        sheet_content()
            .side(Placement::Left)
            .child(
                sheet_header()
                    .child(sheet_title().child("Filters"))
                    .child(sheet_description().child("Narrow the list down.")),
            )
            .child(/* fields */)
            .child(sheet_footer().child(sheet_close().child("Done"))),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `sheet`, `sheet-foreground`, `sheet-border`, `sheet-overlay`, `sheet-shadow`, `sheet-max-width`, `sheet-gap`, `sheet-padding`, `sheet-header-gap`, `sheet-footer-gap`, `sheet-title-font-size`, `sheet-description-font-size`, `sheet-description-foreground`, `sheet-close-offset`, `sheet-close-opacity`, `sheet-duration`, `sheet-animate`.

## Full spec

[docs/components/sheet.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/sheet.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
