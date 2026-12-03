<!-- Generated from docs/components/toast.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Toast

## Usage

- The result of an action the user started and can ignore: saved, copied, sent, failed (with "Retry"), deleted
  (with "Undo").
- Progress of background work that the user may want to see end: a loading toast replaced by its result.
- Search terms: toast, snackbar, notification, flash message.

## When not to use

| Need | Use instead |
|---|---|
| An answer is required before going on | `AlertDialog` |
| An error tied to a field or a form | The field's error line (P3's `Field`) |
| A persistent state of the page (offline, read-only) | A notice in the page ([`Alert`](alert.md)) or a `Badge` |
| A system notification outside the app's window | NSH's notifications module, not this |
| Information the user must not miss: toasts go by themselves and are easy to miss | Put it in the interface |

## API

### Exports

| Export | TSX | Rust | Description |
|---|---|---|---|
| `Toaster` | `<Toaster />` | `toaster()` | Draws the toasts; place it once, at the app's root |
| `toast` | `toast(title, options?)` | `toast(title)…show()` | Shows a toast; resolves once it is gone, with the button that closed it |
| `dismissToast` | `dismissToast(id?)` | `dismiss_toast(id)` | Closes the toast `id`, or every toast without one; its exit runs. From TSX it takes effect with the UI's next update, in order with what the app did before it (a `toast()` just before it shows first, then is closed), wherever it is called (a handler, an effect, a timer) |
| `ToasterOutlet` | `<ToasterOutlet />` | `toaster_outlet()` | Where a modal of the app's own draws the toasts while it is open; place it once in the modal's content ("Above dialogs") |

### `toast(title, options?)`

TSX: `toast(title: string, options?: ToastOptions): Promise<{ action: string | null }>`.

| Option | Type | Default | Description |
|---|---|---|---|
| `id` | `string` | a new one | Names the toast. Showing one with the `id` of a toast still shown changes that toast in place (a loading toast becoming its result) and starts its time over |
| `description` | `string` | — | A second line under the title |
| `kind` | `"default"` \| `"success"` \| `"info"` \| `"warning"` \| `"error"` \| `"loading"` | `"default"` | The icon before the text (`toast.success(…)` and the others elsewhere); `"loading"` spins and never times out |
| `duration` | `number` (ms) | `Toaster`'s `duration` (4000) | How long it stays; `Infinity` until dismissed. Paused under the conditions of "How `toast()` reaches the `Toaster`": stack expanded, keyboard focus in it, app out of sight, its window not focused |
| `action` | `{ id: string, label: string }` | — | A button after the text (`Button` `xs`, default variant); a press closes the toast and resolves `{ action: id }` |
| `cancel` | `{ id: string, label: string }` | — | A secondary button before the action (`Button` `xs`, secondary); a press closes it and resolves `{ action: id }` |
| `closeButton` | `boolean` | `Toaster`'s `closeButton` | The small "×" at its corner |
| `timer` | `boolean` | `Toaster`'s `timer`; left out there too, shown when the toast has an `action` or a `cancel` | The remaining-time bar along its edge; never on a toast that does not time out (`loading`, `Infinity`) |
| `accessibilityLabel` | `string` | its title, then its description | What screen readers read as it shows, and the toast's name; the text shown is unchanged. To add words that are not shown (a shortcut, a hint), give the whole sentence: `"Message archived. Press Z to undo."` |
| `testID` | `string` | — | The id UI tests find the toast (its `alert`) by |
| `actionTestID` | `string` | — | The id UI tests find its action button by |
| `cancelTestID` | `string` | — | The id UI tests find its cancel button by |
| `closeTestID` | `string` | — | The id UI tests find its "×" by |

The promise resolves with `{ action: null }` when the toast goes any other way (its time ran out, a swipe, the "×",
`dismissToast`). Every call that showed or changed the same `id` resolves with the same answer.

A toast shown again by `id` with other test ids is drawn anew (its entrance runs again): an element's test id is set
as the element is made.

Where the API differs from the common toast API (`toast.success(…)`, `onClick` callbacks), and why:

- **`toast.success(…)` and the others are `kind`**: an nshm exports functions and modules, and a function with
  methods of its own (`toast` callable and `toast.success`) is not one of them (see NSH gaps 2). `kind` is the
  option NSH's own gallery toast uses.
- **Buttons answer with an `id` instead of an `onClick` callback**: a JS callback kept by Rust to be called later
  from a press is not how NSH crosses the boundary (the library's `setTranslator` calls its function only during the
  call); the answer is a promise, as `nsh/base`'s `AlertDialog.show` resolves `{ action }`. An app awaits it:
  `const { action } = await toast("Deleted", { action: { id: "undo", label: "Undo" } }); if (action === "undo") …`.
  The promise resolves after the exit (~200 ms). To act at the press, use the `Toaster`'s `onDismiss` (Events).
- **No `toast.promise`**: write it with `id` (`toast("Saving…", { id, kind: "loading" })`, then
  `toast("Saved", { id, kind: "success" })`).
- **No rich colors, `invert`, JSX content or `unstyled`** in P2: one look, colored by the theme. A toast of the
  app's own layout is `nsh/base`'s `Toast`.

Coming from the common toast API:

| Common API | This library |
|---|---|
| `<Toaster position="top-center" />` | `<Toaster placement="topCenter" />` |
| `<Toaster offset={{ top: 72 }} />` (`offset`: number, string or per-side object; `mobileOffset`) | `<Toaster offset={{ top: 72 }} />`, per-side object in points only; the touch default stays `toast-offset`'s (Decisions 20) |
| `toast("Saved", { description })` | The same |
| `toast.success("Saved")`, `.error`, `.warning`, `.info`, `.loading` | `toast("Saved", { kind: "success" })`, … |
| `toast("Deleted", { action: { label: "Undo", onClick: undo } })` | `const { action } = await toast("Deleted", { action: { id: "undo", label: "Undo" } }); if (action === "undo") undo();` |
| `toast(…, { onDismiss, onAutoClose })`; `action.onClick` at the press | `<Toaster onDismiss={({ id, action }) => …} onAutoClose={({ id }) => …} />` (Events, Decisions 18) |
| `toast.dismiss(id)` | `dismissToast(id)` |
| `<Toaster icons={{ error: <CircleX /> }} />` | `<Toaster renderIcon={({ kind }) => …} />` (Decisions 17) |

Rust:

```rust
let answer = toast("Event created")
    .description("Sunday, December 03, 2023 at 9:00 AM")
    .kind(ToastKind::Success)
    .action("undo", "Undo")
    .show();                               // a `ToastAnswer`: awaited, `ToastResult { action: Option<SharedString> }`
spawn(async move {
    if answer.await.action.as_deref() == Some("undo") { undo() }
});
dismiss_toast(Some("upload"));
```

Builder methods: `id`, `description`, `kind`, `duration(Option<Duration>)` (`None`: until dismissed), `action(id,
label)`, `cancel(id, label)`, `close_button(bool)`, `timer(bool)`, `accessibility_label`, `test_id`,
`action_test_id`, `cancel_test_id`, `close_test_id`, then `show()`. Dropping the answer does not dismiss the toast.
`ToastAnswer` is `IntoFuture`, not a `Future` itself, so a toast shown for its message alone is a plain statement
(`toast("Copied").show();`) without an unused-future warning.

### `Toaster` props

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `placement` | `placement` | `"topLeft"` \| `"topCenter"` \| `"topRight"` \| `"bottomLeft"` \| `"bottomCenter"` \| `"bottomRight"` (`ToastPlacement`) | `"bottomRight"` | Where the stack is (in `nsh/base`'s `Anchor` names; its left and right middles are not offered, so the library has its own `ToastPlacement`) |
| `offset` | `offset` | `ToastOffset`: `{ top?, right?, bottom?, left?: number \| null }` (points) | `{}` | The stack's distance from each window edge, inside the safe area. A side given replaces `toast-offset` for that side; a side left out keeps `toast-offset`. Reactive: a change moves the mounted stack (Decisions 20) |
| `visibleToasts` | `visible_toasts` | `number` (`u32`) | `3` | How many are mounted at once; older ones wait |
| `duration` | `duration` | `number` (ms; Rust `Option<f64>`) | `toast-duration` (4000) | The default time a toast stays |
| `closeButton` | `close_button` | `boolean` | `false` | Every toast shows the "×" |
| `timer` | `timer` | `boolean` (Rust `Option<bool>`) | left out: shown on toasts with a button | `true`: every toast that times out shows the remaining-time bar; `false`: none does. A toast's own `timer` wins |
| `renderIcon` | `render_icon` | `(icon: ToastIcon) => element` / `Renderer<ToastIcon>` | — | A kind's icon in place of the library's, given `{ kind }`, for the kinds that have one (`success`, `info`, `warning`, `error`); the library still sizes and places it. A loading toast keeps the spinner (Decisions 17) |
| `class` / `style` | `class` / `style` | | | The stack |
| `toastClass` / `toastStyle` | `toast_class` / `toast_style` | | | Each toast's box |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The kind's icon |
| `titleClass` / `titleStyle` | `title_class` / `title_style` | | | The title text |
| `descriptionClass` / `descriptionStyle` | `description_class` / `description_style` | | | The description text |
| `actionClass` / `actionStyle` | `action_class` / `action_style` | | | The action button |
| `cancelClass` / `cancelStyle` | `cancel_class` / `cancel_style` | | | The cancel button |
| `closeClass` / `closeStyle` | `close_class` / `close_style` | | | The "×" button |
| `timerClass` / `timerStyle` | `timer_class` / `timer_style` | | | The remaining-time bar (its fill, its height); its scale and transition are the library's |

Each part (`toast`, `icon`, `title`, `description`, `action`, `cancel`, `close`, `timer`) has the conventions' `<part>Class` /
`<part>Style`. The appearance is the `ThemeScope` (or the app's), the offset and the gap are tokens; rich colors, an
always-expanded stack, `invert`, a hotkey and a text direction are not offered (see "Decisions" and NSH gaps 3).

### `ToasterOutlet` props

None of its own. Host props (`testID`) reach its root, an empty view out of the modal's layout.

### Events

Both are emitted by the drawing `Toaster` when a toast's exit starts, once per toast, synchronously, after the queue
is updated (a listener may call `toast()` or `dismissToast()`), and before that toast's `toast()` promise resolves
(after the exit, ~200 ms). `id` is the toast's `id`, or the generated `toast-<n>` when it was shown without one.

| TSX | Rust | Payload | Emitted for |
|---|---|---|---|
| `onDismiss` | `on_dismiss`, `ToasterEvent::Dismiss` | `ToastDismiss { id: string, action: string \| null }` | Its `action` or `cancel` button (`action` = that button's `id`); the "×", a swipe, `dismissToast(id)`, `dismissToast()` (`action` = `null`) |
| `onAutoClose` | `on_auto_close`, `ToasterEvent::AutoClose` | `ToastAutoClose { id: string }` | Its time running out |

| Trigger | Event | `toast()` resolves with |
|---|---|---|
| `action` / `cancel` pressed | `onDismiss({ id, action: <button id> })` | `{ action: <button id> }` |
| "×", swipe, `dismissToast` | `onDismiss({ id, action: null })` | `{ action: null }` |
| Time ran out | `onAutoClose({ id })` | `{ action: null }` |
| Already exiting, dismissed again | none | unchanged |
| Shown again by `id` (changed in place) | none | the same answer for every call |

Not emitted: by a second `Toaster` (it draws nothing), or when no `Toaster` is mounted. Nothing on
`ToasterOutlet`.

```tsx
<Toaster
  onDismiss={({ id, action }) => { if (action === "undo") undoDelete(id); }}
  onAutoClose={({ id }) => markExpired(id)}
/>
```

```rust
toaster()
    .on_dismiss(move |e: &ToastDismiss| { /* e.id, e.action */ })
    .on_auto_close(move |e: &ToastAutoClose| { /* e.id */ })
```

### Parts

```
Toaster
└─ overlay                       at the placement's edge: per side, `offset`'s value or `toast-offset`, plus the safe area; pointer-events box-none
   └─ stack (nsh/base ToastStack) `toast-width` wide; `class` / `style`
      └─ toast (nsh/base Toast)    a row; `toastClass` / `toastStyle`
         ├─ timer clip             absolute over the box, the box's inner corners, clipping; hidden from accessibility
         │  └─ timer               the remaining-time bar at the placement's edge (`timerClass`)
         ├─ icon                   the kind's icon (`iconClass`; the app's with `renderIcon`)
         ├─ content                a column: title (`titleClass`), description (`descriptionClass`)
         ├─ cancel                 Button xs secondary (`cancelClass`; `cancelTestID`)
         ├─ action                 Button xs default (`actionClass`; `actionTestID`)
         └─ close                  the "×", last in the row at the top-end corner (`closeClass`; `closeTestID`)

ToasterOutlet                    in a modal of the app's own: absolute, no size, out of its layout
└─ overlay …                     the stack as above, while the outlet is the newest open modal
```

The toast's root (`nsh/base`'s `Toast`, the `alert`) takes the toast's `testID`.

## Examples

TSX:

```tsx
import { Button, Toaster, dismissToast, toast } from "nsh-longbridge";

// Once, at the root of the app.
<Toaster />

<Button
  variant="outline"
  onPress={async () => {
    const { action } = await toast("Event has been created", {
      description: "Sunday, December 03, 2023 at 9:00 AM",
      action: { id: "undo", label: "Undo" },
    });
    if (action === "undo") undoCreate();
  }}
>
  Show Toast
</Button>

// A loading toast replaced by its result.
toast("Uploading report.pdf…", { id: "upload", kind: "loading" });
try {
  await upload();
  toast("Uploaded", { id: "upload", kind: "success" });
} catch {
  toast("Upload failed", { id: "upload", kind: "error", description: "Check your connection.", duration: Infinity, closeButton: true });
}

dismissToast("upload");

// A retry: the bar shows how long "Retry" stays (it has an action).
const { action } = await toast("Message not sent", {
  kind: "error",
  description: "The connection dropped.",
  action: { id: "retry", label: "Retry" },
  duration: 8000,
});
if (action === "retry") resend();

// No bar on this one; a bar on a toast without buttons.
toast("Archived", { action: { id: "undo", label: "Undo" }, timer: false });
toast("Copied", { timer: true });
```

With NSH 0.7.0, write a string child inside `<Text>` for now (see [button.md, NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps), G0).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{ToastKind, toast, toaster};

// At the root.
view().flex_1().child(app_content()).child(toaster())

// Anywhere in the app's runtime.
let answer = toast("Event has been created")
    .description("Sunday, December 03, 2023 at 9:00 AM")
    .kind(ToastKind::Success)
    .action("undo", "Undo")
    .show();
spawn(async move {
    if answer.await.action.as_deref() == Some("undo") {
        undo_create();
    }
});
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `toast`, `toast-foreground`, `toast-border`, `toast-description-foreground`, `toast-radius`, `toast-shadow`, `toast-width`, `toast-padding`, `toast-gap`, `toast-font-size`, `toast-icon-size`, `toast-close-size`, `toast-stack-gap`, `toast-stack-peek`, `toast-offset`, `toast-duration`, `toast-animate`, `toast-timer`, `toast-timer-height`.

## Full spec

[docs/components/toast.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/toast.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
