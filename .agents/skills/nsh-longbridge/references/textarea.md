<!-- Generated from docs/components/textarea.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Textarea

## Usage

Multi-line text entry: notes, descriptions, feedback, a message draft. The look:
Input's frame, growing with its content (`field-sizing-content`) from a least height of 64.

## When not to use

| Need | Use instead |
|---|---|
| One line is enough (a name, an email, a search term) | [Input](input.md) |
| Rich text, Markdown editing, code | `nsh/base`'s `RichEditor` / `Editor` |
| A chat composer (a send button, attachments, Return sends) | A Textarea in an [InputGroup](input-group.md) with a `blockEnd` toolbar (and `submitBehavior="submit"`); a later composer block (`src/blocks/`) for more |
| A character count, a description, an error line | [Field](field.md) around it |

## API

### Props

These are [Input's props](input.md#props), with the same meaning, type and default (and `value` and `variant` read when
made, as there): `value`, `defaultValue`,
`placeholder`, `size`, `variant`, `disabled`, `readonly`, `invalid`, `autoCapitalize`, `autoCorrect`, `maxLength`, `autoFocus`,
`pasteBehavior`, `pasteMaxSize`, `accessibilityLabel`, `class`, `style`.

Left out: `masked`, `keyboardType`, `returnKeyType`, `autoComplete`, `selectTextOnFocus` (of no use for several lines, or
inconsistent across platforms there).

Particular to several lines:

| TSX | Rust | Type | Default | Notes |
|---|---|---|---|---|
| `submitBehavior` | `submit_behavior` | NSH's `SubmitBehavior`: `"newline"` / `"submit"` / `"blurAndSubmit"` | `"newline"` | What Return does, passed through (the host's rules) |

No `rows` / `minRows` / `maxRows`: only `min-h-16` and the content's height. The app gives a
maximum height with `class` (`max-h-40`) or `style` (`maxHeight`), past which the field scrolls inside. For a fixed
height write `h-32`: the app's `class` / `style` merge last, over the height the component computes, which turns growing
off.

### Events

As Input: `onChange({ value })`, `onSubmit({ value })` (only when `submitBehavior` is not `"newline"`), `onFocus`,
`onBlur`. In Rust, `TextareaEvent`'s `Change(String)` / `Submit(String)` / `Focus` / `Blur`.

And the host element's own events, as [Input's](input.md#events), with the same payloads: `onKeyPress({ key })`,
`onPaste(…)`, `onSelectionChange({ start, end })`, `onCompositionChange({ composing, text })`,
`onContentSizeChange({ size })`, `onCaretMove({ bounds, pageBounds })`; `TextareaEvent`'s `KeyPress(String)`,
`Paste(InputPasteEvent)`, `SelectionChange { start, end }`, `CompositionChange { composing, text }`,
`ContentSizeChange(Size<Points>)`, `CaretMove(InputCaretEvent)`. A message field uses them so:

- Return sends: `submitBehavior="submit"` and `onSubmit` (Shift / Option / Alt + Return still break the line; a
  Return that commits a composition does not submit). `onCompositionChange` tells the app a composition is going on.
- A pasted image: `onPaste`'s `files`; with `pasteBehavior="report"` the text is the app's to insert.
- Keys the app takes over (the arrows in a list of suggestions, Escape): `nsh/keymap` bindings
  ([Input's Keys](input.md#keys)); `onKeyPress` only reports what was typed. Inside a dialog Escape is the dialog's,
  as in an `Input`.
- The field grows by itself; `onContentSizeChange` is for what follows its height (a list scrolled to its end).
- Suggestions at the caret (an `@` mention, a `/` command): `onCaretMove`'s `pageBounds` places them.

### Ref

As Input: `TextareaRef` / `ComponentRef<TextareaApi>`, with `focus()`, `blur()`, `setSelection(start, end)`,
`insertText(text)`.

### Inside a `Field`

As Input ([Input's](input.md#inside-a-field)): the field's `invalid`, `disabled` and description or error; its
`FieldLabel` focuses it.

### Inside an `InputGroup`

As Input ([Input's](input.md#inside-an-inputgroup)): the group draws the frame and sets the size. In a group with a
`blockStart` or `blockEnd` addon (a header, a toolbar) it spans the column and keeps growing with its text.

### Parts

The root alone, no `<part>Class` / `<part>Style` (as Input).

## Examples

TSX:

```tsx
import { signal, View } from "nsh";
import { Label, Textarea, type TextareaRef } from "nsh-longbridge";

function Feedback() {
  const text = signal("");
  const field = signal<TextareaRef>();
  return (
    <View class="gap-2">
      <Label htmlFor={field()}>Your message</Label>
      <Textarea
        ref={field}
        class="max-h-40"
        value={text()}
        onChange={({ value }) => text.set(value)}
        placeholder="Type your message here."
        maxLength={500}
        accessibilityLabel="Your message"
      />
    </View>
  );
}

// Return sends, Shift+Return breaks the line
<Textarea submitBehavior="submit" onSubmit={({ value }) => send(value)} />
// A fixed height, disabled
<Textarea class="h-32" disabled value={log()} />
```

Rust:

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{Textarea, label, textarea};

fn feedback() -> impl IntoElement {
    let text = signal(String::new());
    let field = component_ref::<Textarea>();
    view()
        .gap_2()
        .child(label().html_for(field).child("Your message"))
        .child(
            textarea()
                .component_ref(&field)
                .max_h(px(160.0))
                .value(move || Some(text.get().into()))
                .on_change(move |value: &String| text.set(value.clone()))
                .placeholder("Type your message here.")
                .max_length(500)
                .accessibility_label("Your message"),
        )
}
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `textarea-min-height`, `textarea-padding-y`.

## Full spec

[docs/components/textarea.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/textarea.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
