<!-- Generated from docs/components/input.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Input

## Usage

Single-line text entry: a name, an email, a password, a search term, short text other than amounts.

## When not to use

| Need | Use instead |
|---|---|
| Several lines, notes, text with line breaks | [Textarea](textarea.md) |
| A number with steps, a range, arrow-key nudges | `nsh/base`'s `NumberInput` (wrapped by this library later, P3), not `Input` + `keyboardType="numeric"` with checks of the app's own |
| A choice from a fixed list | `Select` / `Combobox` |
| Icons, units or buttons before or after the field, a password's eye | [InputGroup](input-group.md) around it; `Input` has no prefix / suffix of its own |
| A verification code, one character per cell | `nsh/base`'s `OtpInput` |
| A field's label, description, error line | [Field](field.md) around it (or a [Label](label.md) alone) |
| Picking a file (HTML's `type="file"`) | Not supported: NSH has no file input; use the system's file dialog |

## API

### Props

| TSX | Rust (field / setter) | Type | Default | Notes |
|---|---|---|---|---|
| `value` | `value` | `string` / `Prop<Option<SharedString>>` | — | The controlled value: when set, the app owns it, `onChange` reports edits and the app sets them back. Unset, the field is uncontrolled and starts from `defaultValue`. Which of the two a field is is read when made (as `nsh/base`'s `NumberInput`): one made without `value` ignores a `value` given later, one made with it shows an empty field once it is taken away, and debug builds warn of either. Data that comes later starts as `""`, not unset |
| `defaultValue` | `default_value` | `string` / `SharedString` | `""` | The first value of an uncontrolled field |
| `placeholder` | `placeholder` | `string` | — | Shown while empty (the app's words) |
| `size` | `size` | `"xs" \| "sm" \| "md" \| "lg"` / `Size` | `"md"` | [Variants and sizes](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input.md#variants-and-sizes) |
| `variant` | `variant` | `"default" \| "unstyled"` / `InputVariant` | `"default"` | `"unstyled"` leaves the frame to what is around the field: [Variants and sizes](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input.md#variants-and-sizes). Read when made: who draws the frame stays so for the field's life (the whole field look, its states included, is bound or left out once) |
| `disabled` | `disabled` | `boolean` | `false` | No editing, no focus, out of the Tab order; look under [States](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input.md#states) |
| `readonly` | `readonly` | `boolean` | `false` | Focusable, selectable and copyable, not editable; looks as at rest |
| `invalid` | `invalid` | `boolean` | `false` | The app's checks reject the value: a red edge, a red ring while focused; screen readers say invalid (`accessibilityState.invalid`, so `aria-invalid:` classes apply) |
| `masked` | `masked` | `boolean` | `false` | A password field (HTML's `type="password"`) |
| `keyboardType` | `keyboard_type` | NSH's `KeyboardType` | `"default"` | The software keyboard (`email-address`, `url`, `phone-pad`, ...), passed through |
| `returnKeyType` | `return_key_type` | NSH's `ReturnKeyType` | the platform's (`"default"`) | Passed through |
| `submitBehavior` | `submit_behavior` | NSH's `SubmitBehavior`: `"blurAndSubmit"` \| `"submit"` | `"blurAndSubmit"` | What Return does, passed through: `onSubmit` and the field gives up the focus, or `"submit"`: `onSubmit` and it keeps the focus (a field that takes one entry after another: tags, a chat line). Named and typed as `nsh/base`'s and [Textarea](textarea.md)'s (`"newline"` is for a field of several lines: a single line submits) |
| `autoCapitalize` | `auto_capitalize` | NSH's `AutoCapitalize` (Rust: `Option<AutoCapitalize>`) | the platform's | Passed through; set only when given when the field is made |
| `autoCorrect` | `auto_correct` | `boolean` (Rust: `Option<bool>`) | the platform's | Passed through; set only when given when the field is made |
| `autoComplete` | `auto_complete` | NSH's `AutoComplete` names (Rust: `AutoComplete`, wrapping NSH's `AutoFill`; `.auto_complete(AutoFill::Email)`) | the platform's | What autofill offers (a user name, a password, an email, ...), passed through as the host's `auto_fill` |
| `maxLength` | `max_length` | `number` (Rust: `Option<u32>`) | — | Passed through; set only when given when the field is made |
| `autoFocus` | `auto_focus` | `boolean` | `false` | Passed through; ignored while `disabled` |
| `selectTextOnFocus` | `select_text_on_focus` | `boolean` | `false` | Passed through. Without it a focus selects no text: a `Label`'s or an addon's press and `focus()` put the caret at the end on macOS (AppKit's own select-all undone) and leave it where it was elsewhere |
| `pasteBehavior` | `paste_behavior` | NSH's `PasteBehavior`: `"insert"` \| `"report"` | `"insert"` | Whether a paste inserts its text, passed through. With `"report"` nothing is inserted: the app does what it wants with `onPaste`'s content (`insertText` on the ref puts text in) |
| `pasteMaxSize` | `paste_max_size` | `number` (Rust: `Option<u64>`) | — (every file is read) | Pasted files larger than this many bytes are not read: `onPaste` lists them in `tooLarge`. Passed through; set only when given when the field is made |
| `accessibilityLabel` | `accessibility_label` | `string` | — | The name screen readers say. **Set it even with a visible label**: NSH has no labelledby between elements (G1 under [NSH gaps](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input.md#nsh-gaps)) |
| `role` | `role` | `AccessibilityRole?` | the text field's | What it is for screen readers when it is more than a text field: `"combobox"` for a field that drives a list of results ([A field that drives a list](#a-field-that-drives-a-list)), `"search"` for a search field. Read when the field is made |
| `expanded` | `expanded` | `boolean?` | — | Whether the list it drives is shown (`aria-expanded`); when set, the field is announced as one that opens a popup. It is the field's `accessibilityState.expanded` (see [A field that drives a list](#a-field-that-drives-a-list)). It draws nothing |
| `class` | `class` | `string` | — | The root's (the field's) Tailwind classes, merged last, over the component's |
| `style` | `style` | `StyleProp<InputStyle>` / `InputPartStyle` | — | The root's inline style, over `class`; takes `placeholderColor`, `caretColor`, `selectionColor` |

No `type` prop: what HTML tells apart with `type` is separate props in NSH (`masked`, `keyboardType`,
`autoComplete`), under NSH's names.

### Events

| TSX | Rust (`InputEvent` variant / setter) | Data | Notes |
|---|---|---|---|
| `onChange` | `Change(String)` / `.on_change(move \|value: &String\| ..)` | `{ value }` | Every edit |
| `onSubmit` | `Submit(String)` / `.on_submit(..)` | `{ value }` | Return (per `returnKeyType`); a Return that commits an input method's composition does not count |
| `onFocus` | `Focus` / `.on_focus(..)` | — | The field took the keyboard focus |
| `onBlur` | `Blur` / `.on_blur(..)` | — | The field lost the keyboard focus |

| `onKeyPress` | `KeyPress(String)` / `.on_key_press(move \|key: &String\| ..)` | `{ key }` | Before the text changes: the typed text, `Backspace`, `Enter` (and `Escape`, `ArrowUp`, `ArrowDown` where the platform's field reports them). The host's notification; it prevents nothing (see [Keys](#keys)) |
| `onPaste` | `Paste(InputPasteEvent)` / `.on_paste(move \|e: &InputPasteEvent\| ..)` | `{ text, html, files, tooLarge, uris }` | The user pasted, before the `onChange` of the text it inserts: the text (and its HTML), files with their bytes (a screenshot: `{ name, type, size, data }`), the files over `pasteMaxSize` (`{ name, type, size }`), local files' `file:` URLs |
| `onSelectionChange` | `SelectionChange { start, end }` / `.on_selection_change(..)` | `{ start, end }` | The selection or the caret moved (UTF-16 units; a caret when equal) |
| `onCompositionChange` | `CompositionChange { composing, text }` / `.on_composition_change(..)` | `{ composing, text }` | An input method's composition started, changed or ended: `text` is what is being composed, empty once it ends. The committed text reaches `onChange` first |
| `onContentSizeChange` | `ContentSizeChange(Size<Points>)` / `.on_content_size_change(..)` | `{ size }` | The size of the text changed (`{ width, height }`) |
| `onCaretMove` | `CaretMove(InputCaretEvent)` / `.on_caret_move(move \|e: &InputCaretEvent\| ..)` | `{ bounds, pageBounds }` | The caret moved, with the selection or as the text scrolled or wrapped again: where it is, in the field (`bounds`) and in the root view it is in (`pageBounds`), to place what opens at it (an `@` mention's suggestions). NSH's `CaretEvent` |

These are the host element's events under its names and with its payloads, passed through as they come: a chat
field sends on Return unless a composition is going on, a search field empties on Escape, a field takes a pasted
image. In Rust a variant with named fields hands the listener the event (`InputEvent::SelectionChange { start, end }`).
`onSelectionChange`'s payload is the host field's exactly, `{ start: number; end: number }` (a test compares the
declarations), so a controlled selection added later can pair with it without changing its shape. `InputPasteEvent`,
`InputPastedFile`, `InputUnreadFile` and `InputCaretEvent` are `#[non_exhaustive]` (api-design.md X5): read their
fields in Rust, do not build them, so a field NSH's `PasteEvent` or `CaretEvent` gains can be added.
Not passed through yet: the controlled `selectedRange` (the ref's `setSelection` sets one).

### Keys

A listener cannot stop a key in NSH: the platform decides what a key does before the app hears of it, and a focused
text field owns its keys (a view's `captureKeys` and `onKeyDown` do not reach it, so the field has neither).

- `onKeyPress` tells the app what was typed, after the fact: enough to note a key, not to replace what it does.
- What Return does is declared: `submitBehavior` (whether the field keeps the focus after `onSubmit`), as on a
  [Textarea](textarea.md).
- A key the app takes over while the field has the focus (Escape emptying a search field, the arrows moving
  through a list of suggestions) is a binding of `nsh/keymap` (`keymap.bind`, Rust `on_key`) set to fire while a
  text field has the focus (its `when` option). The platforms ask the app's bindings before the field, so it runs
  instead of the field's default.
- Escape in a field inside a `Dialog`, `Sheet` or `AlertDialog` is the dialog's: one Escape closes it (or reports
  `onCancel` with `closeOnEscape={false}`) instead of only leaving the field, NSH's order elsewhere
  ([Dialog](dialog.md)'s Decisions 14). The field binds it while it has the focus there, before an app's own
  binding of Escape; a composition keeps it, and a popup open above the dialog closes first.

### Ref

TSX: `ref={email}` (NSH's ref form) gives an `InputRef`, into a variable (`let email: InputRef | undefined`) or a
signal (`const email = signal<InputRef>()`); Rust: a `ComponentRef<Input>` (`component_ref::<Input>()`), whose
`api::<InputApi>()` has the methods. A [Label](label.md) placed before its field reads the ref before the field sets
it, so it takes a signal (`htmlFor={email()}`): see Label's API.

| Method | Notes |
|---|---|
| `focus()` | Takes the focus (showing the software keyboard); does nothing while `disabled` |
| `blur()` | Gives up the focus |
| `setSelection(start, end)` | The selection in UTF-16 indices, as the host's |
| `insertText(text)` | Inserts at the caret, as the host's |

### A field that drives a list

A field whose text filters a list the app draws under it (a command palette, a list of suggestions while typing)
keeps the keyboard focus while the arrow keys move a highlight in the list. For screen readers that is WAI-ARIA's
combobox, and the field takes its four parts, as `nsh/base`'s own `Combobox` and `Command` set them on the host field:

- `role="combobox"`;
- `expanded`: whether the list is shown;
- `accessibilityControls`: the list (a view with the `listbox` role);
- `accessibilityActiveDescendant`: the highlighted row (a view with the `option` role), or none. It may be rendered
  after the field (a virtualized list's row).

`role` and `expanded` are the component's props. `accessibilityControls` and `accessibilityActiveDescendant` are the
host field's own props (`ViewRef | null`), which reach it as they are, as every host prop reaches the root (the root
is the field): the component does not declare them, so they keep the host's names and types. In Rust a component's
element takes no host accessibility props, so a Rust app cannot give these two yet (G8).

`expanded` is the field's `accessibilityState.expanded`, and `hasPopup` while it is set. The field sets its
`accessibilityState` itself, with `invalid`, so one state is set in one place: give `expanded`, not an
`accessibilityState` of the app's (whose `expanded` the library's would not see).

The list, its rows, the highlight and the keys are the app's: the field draws nothing for them. An app that only
needs a list of choices uses [Combobox](combobox.md) or [Select](select.md), which do all of it.

The names are NSH's, as its elements and `nsh/base`'s components have them: `role`, the state word `expanded` (a
component's state is a prop of its own, not an `accessibilityState` object), `accessibilityControls` and
`accessibilityActiveDescendant`.

### Inside a `Field`

A [Field](field.md) around it hands it its `invalid` and `disabled` (or'ed with its own: a field cannot enable an
input the app disabled), and its `FieldError` while that shows, else its `FieldDescription`, as what describes it for
screen readers. Its `FieldLabel` focuses it. Outside a `Field` nothing changes.

### Inside an `InputGroup`

An [InputGroup](input-group.md) around it draws the frame (edge, fill, shadow, ring) and sets the size: the field then
draws none of its own, is transparent, takes the group's `size` (its own is not read), fills the room the addons
leave, and keeps `input-group-gap` toward an addon beside it (the field's padding toward the frame's edge). Its focus,
`invalid` and `disabled` draw the frame and reach the group's buttons; an `InputGroupPasswordToggle` in the group shows a
`masked` field while pressed. Outside a group nothing changes.

### Masked

A field made with `masked` keeps the last selection it saw and sets it again on the next frame when `masked` changes
while it has the focus: a platform may rebuild its field to show or hide the text (AppKit's secure and plain fields are
separate classes), which would put the caret at the end ([InputGroup's G3](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input-group.md#nsh-gaps)).

### Parts

The root alone, no `<part>Class` / `<part>Style`. The placeholder, caret and selection colors are the field's style keys
(`placeholderColor` / `caretColor` / `selectionColor`, or the classes `placeholder:text-*` / `caret-*` / `selection:bg-*`),
set in the root's `class` / `style`.

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Input, type InputRef, Label } from "nsh-longbridge";

function EmailField() {
  const email = signal("");
  const invalid = () => email().length > 0 && !email().includes("@");
  const field = signal<InputRef>();
  return (
    <View class="gap-2">
      <Label htmlFor={field()}>Email</Label>
      <Input
        ref={field}
        value={email()}
        onChange={({ value }) => email.set(value)}
        placeholder="name@example.com"
        keyboardType="email-address"
        autoComplete="email"
        autoCapitalize="none"
        invalid={invalid()}
        accessibilityLabel="Email"
      />
    </View>
  );
}

// Sizes, a password, read-only, disabled
<Input size="sm" placeholder="Filter" />
<Input masked autoComplete="password" accessibilityLabel="Password" />
<Input readonly value={accountId()} accessibilityLabel="Account ID" />
<Input disabled value="Read from server" />
```

With NSH 0.7.0, a `Label`'s string child is written inside `<Text>` for now ([Button's G0](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/button.md#nsh-gaps)).

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Input, Size, input, label};

fn email_field() -> impl IntoElement {
    let email = signal(String::new());
    let invalid = move || email.with(|e| !e.is_empty() && !e.contains('@'));
    let field = component_ref::<Input>();
    view()
        .gap_2()
        .child(label().html_for(field).child("Email"))
        .child(
            input()
                .component_ref(&field)
                .value(move || Some(email.get().into()))
                .on_change(move |value: &String| email.set(value.clone()))
                .placeholder("name@example.com")
                .keyboard_type(KeyboardType::EmailAddress)
                .invalid(invalid)
                .accessibility_label("Email"),
        )
}

// A size
input().size(Size::Sm).placeholder("Filter")
```

An app that needs the rest of the host element (`selectedRange`, `onCaretMove`, ...) uses `nsh/base`'s `Input`
with styles of its own for now; whether TSX exports the field look (`fieldLook`) is decided after P1 is built.

This library's `Input` and `nsh/base`'s `Input` share a name; an app using both aliases one, per conventions.md
(`import { Input as BaseInput } from "nsh/base"`). Likewise in Rust, `nsh_longbridge::input` and nsh-core's
`element::input` share a name: do not glob-import both.

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `input-radius`, `input-height-xs`, `input-height-sm`, `input-height-md`, `input-height-lg`, `input-padding-x-xs`, `input-padding-x-sm`, `input-padding-x-md`, `input-padding-x-lg`, `input-font-size-xs`, `input-font-size-sm`, `input-font-size-md`, `input-font-size-lg`, `input-border-width`, `input-border`, `input-border-focus`, `input-border-invalid`, `input-background`, `input-foreground`, `input-placeholder-foreground`, `input-ring`, `input-ring-invalid`, `input-ring-width`, `input-shadow`.

## Full spec

[docs/components/input.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/input.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
