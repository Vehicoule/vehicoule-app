<!-- Generated from docs/components/alert-dialog.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# AlertDialog

## Usage

- Confirming something destructive or irreversible: delete a file, sign out of every device, discard a draft.
- Search terms: alert dialog, confirm dialog, confirmation, "are you sure".

## When not to use

| Need | Use instead |
|---|---|
| A form, or a dialog the user may dismiss by pressing outside | `Dialog` |
| The platform's own alert (`NSAlert`, `UIAlertController`, Android's `AlertDialog`) with its look and placement | `nsh/base`'s `AlertDialog.show({ title, description, actions })` |
| An undoable action: delete and offer "Undo" | Do it, then `toast("Deleted", { action: { id: "undo", label: "Undo" } })` |
| A warning that needs no answer | A notice in the page ([`Alert`](alert.md)) or a `toast()` |

`nsh/base` exports a module named `AlertDialog` (the system's alert). This library's `AlertDialog` is a component;
an app using both renames one (`import { AlertDialog as SystemAlert } from "nsh/base"`).

## API

### Components

| Component | TSX | Rust | Description |
|---|---|---|---|
| `AlertDialog` | `<AlertDialog>` | `alert_dialog()` | The root |
| `AlertDialogContent` | `<AlertDialogContent>` | `alert_dialog_content()` | Overlay and panel |
| `AlertDialogHeader` | `<AlertDialogHeader>` | `alert_dialog_header()` | Media, title, description |
| `AlertDialogMedia` | `<AlertDialogMedia>` | `alert_dialog_media()` | An icon tile beside or above the title |
| `AlertDialogTitle` | `<AlertDialogTitle>` | `alert_dialog_title()` | The question: the dialog's name; a `header` |
| `AlertDialogDescription` | `<AlertDialogDescription>` | `alert_dialog_description()` | The consequences: the dialog's description |
| `AlertDialogFooter` | `<AlertDialogFooter>` | `alert_dialog_footer()` | The buttons |
| `AlertDialogCancel` | `<AlertDialogCancel>` | `alert_dialog_cancel()` | A `Button` (`outline`) that closes it without acting |
| `AlertDialogAction` | `<AlertDialogAction>` | `alert_dialog_action()` | A `Button` (`default`) that closes it; the app acts in `onPress` |

`alert_dialog()` in Rust is this library's component; `nsh_base::alert_dialog()` is the system alert's builder.

### `AlertDialog` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `open` / `defaultOpen` | `open` / `default_open` | `boolean?` / `boolean` | uncontrolled / `false` | As `Dialog` |
| `trigger` | `trigger` | element (slot) | — | As `Dialog` |
| `closeOnEscape` | `close_on_escape` | `boolean` | `true` | Escape and back close it (a way out without choosing); either way `onCancel` hears them |
| `autoFocus` | `auto_focus` | `boolean` | `true` | Opening it gives the keyboard focus to its `AlertDialogCancel`, else its first `AlertDialogAction`. `false` opens it with no control focused until Tab moves the focus in, for an alert that content the user does not control can open (a web page asking to open a link): a Return or Space the user was pressing answers nothing. Closing still gives the focus back (Decisions 5) |
| `accessibilityLabel` | `accessibility_label` | `string?` | the title's text | As `Dialog` |
| `pressPosition` | `press_position` | `Point?` / `Prop<Option<Point<Points>>>` | `null` | As `Dialog`: where, in the window, a pointer pressed what opens it when that is not its trigger (the press's `pagePosition`); the panel the app opens with `open` grows out of it and goes back into it (dialog.md "Motion", Decisions 15) |
| `children` | `.child(..)` | elements | — | Usually one `AlertDialogContent`; made on each opening |

No `closeOnBackdropPress`: an alert dialog is answered with a button, so a press outside does nothing.

### `AlertDialogContent` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `size` | `size` | `Size` | `"md"` | `"sm"` (and `"xs"`): a narrow, centered alert with the buttons side by side; `"md"` (and `"lg"`): as wide as a dialog |
| `class` / `style` | `class` / `style` | | | The panel |
| `overlayClass` / `overlayStyle` | `overlay_class` / `overlay_style` | | | The overlay |
| `children` | `.child(..)` | elements | — | Header and footer |

### Other parts

- `AlertDialogHeader`, `AlertDialogMedia`, `AlertDialogTitle`, `AlertDialogDescription`, `AlertDialogFooter`:
  `children`, `class`, `style`. `AlertDialogMedia`'s child is usually an `Icon`, which takes the media's icon size
  from context (`foundation::icon::provide_icon_side`; an `Icon` with its own `size` keeps it, and a control inside
  the media gives its icons its own size).
- `AlertDialogCancel`: `Button`'s props, `variant` defaulting to `"outline"`; a press requests `open: false` with
  `reason` `"cancel"`, then calls `onPress`.
- `AlertDialogAction`: `Button`'s props, `variant` defaulting to `"default"` (`"destructive"` for a delete); a press
  requests `open: false` with `reason` `"select"`, then calls `onPress`. An action that must finish before the dialog
  closes (a request to the server) uses a controlled `open`: set `loading` on the action, keep `open` true in
  `onOpenChange`, and close when the work ends.

### Events (`AlertDialog`)

As `Dialog`'s: `onOpenChange({ open, reason })` (`"triggerPress"`, `"cancel"` for Escape, back and
`AlertDialogCancel`, `"select"` for `AlertDialogAction`), `onOpen`, `onClose`, `onCancel` (Escape, back, and a press
on the overlay, which does not close it). Rust: `AlertDialogEvent`, the same variants.

## Examples

TSX:

```tsx
import { AlertDialog, AlertDialogAction, AlertDialogCancel, AlertDialogContent, AlertDialogDescription, AlertDialogFooter, AlertDialogHeader, AlertDialogMedia, AlertDialogTitle, Button, Icon } from "nsh-longbridge";

<AlertDialog trigger={<Button variant="outline">Show dialog</Button>}>
  <AlertDialogContent>
    <AlertDialogHeader>
      <AlertDialogTitle>Are you absolutely sure?</AlertDialogTitle>
      <AlertDialogDescription>
        This action cannot be undone. This will permanently delete your account and remove your data from our servers.
      </AlertDialogDescription>
    </AlertDialogHeader>
    <AlertDialogFooter>
      <AlertDialogCancel>Cancel</AlertDialogCancel>
      <AlertDialogAction onPress={deleteAccount}>Continue</AlertDialogAction>
    </AlertDialogFooter>
  </AlertDialogContent>
</AlertDialog>

// Small, with media, destructive.
<AlertDialog open={confirming()} onOpenChange={({ open }) => confirming.set(open)}>
  <AlertDialogContent size="sm">
    <AlertDialogHeader>
      <AlertDialogMedia><Icon name="trash-2" /></AlertDialogMedia>
      <AlertDialogTitle>Delete 3 files?</AlertDialogTitle>
      <AlertDialogDescription>They will be removed for everyone.</AlertDialogDescription>
    </AlertDialogHeader>
    <AlertDialogFooter>
      <AlertDialogCancel>Cancel</AlertDialogCancel>
      <AlertDialogAction variant="destructive" onPress={remove}>Delete</AlertDialogAction>
    </AlertDialogFooter>
  </AlertDialogContent>
</AlertDialog>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_longbridge::{
    ButtonVariant, alert_dialog, alert_dialog_action, alert_dialog_cancel, alert_dialog_content,
    alert_dialog_description, alert_dialog_footer, alert_dialog_header, alert_dialog_title, button,
};

alert_dialog()
    .trigger(button().variant(ButtonVariant::Outline).child("Show dialog"))
    .child(
        alert_dialog_content()
            .child(
                alert_dialog_header()
                    .child(alert_dialog_title().child("Are you absolutely sure?"))
                    .child(alert_dialog_description().child("This action cannot be undone.")),
            )
            .child(
                alert_dialog_footer()
                    .child(alert_dialog_cancel().child("Cancel"))
                    .child(alert_dialog_action().on_press(move |_: &_| delete_account()).child("Continue")),
            ),
    )
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `alert-dialog-max-width-sm`, `alert-dialog-header-gap`, `alert-dialog-media`, `alert-dialog-media-size`, `alert-dialog-media-icon-size`.

## Full spec

[docs/components/alert-dialog.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/alert-dialog.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
