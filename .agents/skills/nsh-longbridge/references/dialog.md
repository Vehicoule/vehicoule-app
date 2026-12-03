<!-- Generated from docs/components/dialog.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Dialog

## Usage

- A form or a decision that interrupts the current task and needs an answer before the user goes on: edit a
  profile, rename a file, configure an export, a short wizard step.
- Search terms: dialog, modal, modal window, popup window, lightbox.

## When not to use

| Need | Use instead |
|---|---|
| Confirm a destructive or irreversible action ("Delete 3 files?") | `AlertDialog`: no close by the overlay, the focus starts on Cancel |
| The platform's own alert (an `NSAlert`, a `UIAlertController`), with no look of this library | `nsh/base`'s `AlertDialog.show({ … })` |
| Content next to what opened it, that does not block the page | `Popover` |
| A panel sliding in from an edge of the window (navigation, filters, a row's details) | [`Sheet`](sheet.md) |
| A bottom sheet the user drags between heights (detents) | `nsh/base`'s `Sheet` (this library's `Drawer` comes later) |
| A message that needs no answer ("Saved") | `toast()` |
| A full page on a phone (settings, a compose screen) | `nsh/base`'s `NavStack` page, or `nsh/base`'s `Dialog` with `presentation="pageSheet"` |

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `Dialog` | `<Dialog>` | `dialog()` | The root: open state, trigger, the modal while open |
| `DialogContent` | `<DialogContent>` | `dialog_content()` | The overlay and the panel; its children are the panel's content |
| `DialogHeader` | `<DialogHeader>` | `dialog_header()` | A column holding the title and the description |
| `DialogTitle` | `<DialogTitle>` | `dialog_title()` | The title: the dialog's accessible name; a `header` |
| `DialogDescription` | `<DialogDescription>` | `dialog_description()` | What the dialog is about: its accessible description |
| `DialogFooter` | `<DialogFooter>` | `dialog_footer()` | The row of buttons at the bottom |
| `DialogClose` | `<DialogClose>` | `dialog_close()` | A `Button` that closes the dialog |

`nsh/base` also exports a `Dialog` (the bare modal) and Rust's `nsh_base::dialog()`; an app using both renames one
(`import { Dialog as BaseDialog } from "nsh/base"`), as the conventions say.

### `Dialog` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `open` | `open` | `boolean?` / `Prop<Option<bool>>` | uncontrolled | Open (controlled): the app owns it and changes it in `onOpenChange` |
| `defaultOpen` | `default_open` | `boolean` | `false` | Open at first, while `open` is not set |
| `trigger` | `trigger` | element (slot) | — | What opens it: pressing it requests `open: true` (`"triggerPress"`) |
| `closeOnEscape` | `close_on_escape` | `boolean` | `true` | Escape and back close it; either way `onCancel` hears them |
| `closeOnBackdropPress` | `close_on_backdrop_press` | `boolean` | `true` | A press on the overlay closes it; either way `onCancel` hears it |
| `autoFocus` | `auto_focus` | `boolean` | `true` | Opening it gives the keyboard focus to its first control (desktops and the web, NSH's). `false` opens it with no control focused until Tab moves the focus in, for a confirmation that content the user does not control can open (a web page asking to open a link): a Return or Space the user was pressing confirms nothing. Closing still gives the focus back (Decisions 12) |
| `accessibilityLabel` | `accessibility_label` | `string?` | the title's text | The dialog's name for screen readers, when there is no `DialogTitle` or it should say something else |
| `pressPosition` | `press_position` | `Point?` / `Prop<Option<Point<Points>>>` | `null` | Where, in the window, a pointer pressed what opens it when that is not its trigger (a menu item, a button outside the slot, a command palette's row): the press's `pagePosition`. A centered panel the app opens with `open` grows out of it and goes back into it, as one its trigger's press opens; `null` (opened from the keyboard, by an assistive technology or by the app on its own) zooms from its center. Read as the panel is made; the trigger's own openings do not use it. See "Motion" and Decisions 15 |
| `toasts` | `toasts` | `boolean` | `true` | Toasts show above it while it is the topmost open dialog; `false` keeps them below it, under its overlay (a command palette whose field sits where the stack is; Decisions 11) |
| `children` | `.child(..)` | elements | — | Usually one `DialogContent`; made on each opening (lazy) |

No `class` / `style`: the root draws nothing. The trigger is the app's element and takes its own classes. A non-modal
mode is not offered: a non-modal panel is a `Popover`.

### `DialogContent` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `placement` | `placement` | `"center" \| "top" \| "fullScreen"` / `DialogPlacement` | `"center"` | Where the panel is: in the middle of the window, `dialog-top-offset` (96) below its top whatever the panel's height, or the whole window (no margin, corners, border or shadow; `dialog-max-width` is not used). See "Placement" |
| `showCloseButton` | `show_close_button` | `boolean` | `true` | The "×" button at the top right |
| `class` / `style` | `class` / `style` | | | The panel, merged last |
| `overlayClass` / `overlayStyle` | `overlay_class` / `overlay_style` | | | The overlay behind the panel |
| `closeClass` / `closeStyle` | `close_class` / `close_style` | | | The "×" button |
| `children` | `.child(..)` | elements | — | The panel's content: header, body, footer |

`DialogContent` outside a `Dialog` renders its panel in place (no modal) and logs a warning in development builds,
as `CardAction` outside a `CardHeader`.

### Other parts' props

`DialogHeader`, `DialogTitle`, `DialogDescription` and `DialogFooter` take `children`, `class` and `style` (each part
is a component, so there are no `headerClass`-like props, as `Card`'s). String children of `DialogTitle` and
`DialogDescription` are wrapped in a text that takes their styles.

`DialogClose` takes `Button`'s props but `selected`, `expanded`, `role` and `hitSlop` (a close button is none of
those, and takes the automatic press area): `variant` (defaulting to `"outline"`), `size`, `iconOnly`, `icon`,
`iconEnd`, `loading`, `disabled`, `invalid`, `accessibilityLabel`, `accessibilityHint`, `labelClass` / `labelStyle`,
`iconClass` / `iconStyle` and `children`; and `Button`'s events: `onPress(e)` with the press's `PressEvent`
([button.md](button.md)), `onFocus` and `onBlur`. A press requests `open: false` with `reason` `"select"` (the app's
own button closed it), then calls the app's `onPress`.

### Events (`Dialog`)

| TSX | Rust (`DialogEvent`) | Payload | When |
|---|---|---|---|
| `onOpenChange` | `OpenChange(open, reason)` | `{ open, reason }`: `"triggerPress"` (the trigger), `"cancel"` (Escape, back, the "×" button), `"backdropPress"` (the overlay), `"select"` (a `DialogClose`) | Every request of the user to open or close, before it applies; not the app's own `open` changes |
| `onOpen` | `Open` | — | It is all there, after its entrance started (the commit after its content was made: refs inside name their views) |
| `onClose` | `Close` | — | It is all gone, after its exit, whoever closed it |
| `onCancel` | `Cancel` | — | Each attempt to close it without choosing (Escape, back, the overlay, the "×" button), whether or not `closeOnEscape` / `closeOnBackdropPress` let it close; none on its way out |

The "×" button is reported as `"cancel"`, as Escape: both close without an answer. These are `nsh/base`'s popups'
names and reasons; no reason is added.

### Rust

```rust
dialog()
    .open(move || Some(open.get()))
    .on_open_change(move |e: &DialogEvent| if let DialogEvent::OpenChange(next, _) = e { open.set(*next) })
    .trigger(button().variant(ButtonVariant::Outline).child("Edit profile"))
    .child(dialog_content().child(/* … */))
```

The builder setters follow the props; `trigger` takes any element, as `nsh/base`'s `popover().trigger(..)`.

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Button, Dialog, DialogClose, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, Input, type InputRef, Label } from "nsh-longbridge";

const name = signal("Pedro Duarte");
const nameField = signal<InputRef>(); // read by the Label above it: kept in a signal

// Uncontrolled, opened by its trigger.
<Dialog trigger={<Button variant="outline">Edit profile</Button>}>
  <DialogContent class="max-w-md">
    <DialogHeader>
      <DialogTitle>Edit profile</DialogTitle>
      <DialogDescription>Make changes to your profile here. Click save when you're done.</DialogDescription>
    </DialogHeader>
    <View class="gap-3">
      <Label htmlFor={nameField()}>Name</Label>
      <Input ref={nameField} value={name()} onChange={({ value }) => name.set(value)} />
    </View>
    <DialogFooter>
      <DialogClose>Cancel</DialogClose>
      <Button onPress={save}>Save changes</Button>
    </DialogFooter>
  </DialogContent>
</Dialog>

// Controlled, opened by the app, the first field focused once it is there.
const open = signal(false);
<Dialog open={open()} onOpenChange={({ open: next }) => open.set(next)} onOpen={() => nameField()?.focus()}>
  <DialogContent showCloseButton={false}>…</DialogContent>
</Dialog>

// At the top: a panel whose height follows its results keeps its top where it is.
<Dialog trigger={<Button variant="outline">Search</Button>}>
  <DialogContent placement="top" showCloseButton={false} class="p-0">
    <Input placeholder="Search…" />
    {/* results */}
  </DialogContent>
</Dialog>

// A long form: the body scrolls between the header and the footer.
<Dialog trigger={<Button variant="outline">Preferences</Button>}>
  <DialogContent>
    <DialogHeader>…</DialogHeader>
    <Scroll class="flex-auto" contentClass="gap-4">{/* the fields */}</Scroll>
    <DialogFooter>…</DialogFooter>
  </DialogContent>
</Dialog>

// The whole window, on a narrow one.
<DialogContent placement={narrow() ? "fullScreen" : "center"}>…</DialogContent>

// Opened from elsewhere: it grows out of the point pressed, and zooms in place when the keyboard opened it.
const renaming = signal(false);
const pressedAt = signal<Point | null>(null); // `Point` from "nsh"
<Button variant="ghost" onPress={(e) => { pressedAt.set(e.pointerType ? e.pagePosition : null); renaming.set(true); }}>
  Rename
</Button>
<Dialog open={renaming()} pressPosition={pressedAt()} onOpenChange={({ open: next }) => renaming.set(next)}>
  <DialogContent>…</DialogContent>
</Dialog>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{
    ButtonVariant, DialogEvent, button, dialog, dialog_close, dialog_content, dialog_description, dialog_footer,
    dialog_header, dialog_title,
};

let open = signal(false);

dialog()
    .open(move || Some(open.get()))
    .on_open_change(move |e: &DialogEvent| {
        if let DialogEvent::OpenChange(next, _reason) = e {
            open.set(*next);
        }
    })
    .trigger(button().variant(ButtonVariant::Outline).child("Edit profile"))
    .child(
        dialog_content()
            .child(
                dialog_header()
                    .child(dialog_title().child("Edit profile"))
                    .child(dialog_description().child("Make changes to your profile here.")),
            )
            .child(/* fields */)
            .child(
                dialog_footer()
                    .child(dialog_close().child("Cancel"))
                    .child(button().on_press(move |_: &_| save()).child("Save changes")),
            ),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `dialog`, `dialog-foreground`, `dialog-border`, `dialog-overlay`, `dialog-radius`, `dialog-shadow`, `dialog-padding`, `dialog-gap`, `dialog-margin`, `dialog-max-width`, `dialog-top-offset`, `dialog-header-gap`, `dialog-footer-gap`, `dialog-title-font-size`, `dialog-description-font-size`, `dialog-description-foreground`, `dialog-close-offset`, `dialog-close-opacity`, `dialog-duration`, `dialog-animate`, `dialog-from-press`, `dialog-from-press-scale`.

## Full spec

[docs/components/dialog.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/dialog.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
