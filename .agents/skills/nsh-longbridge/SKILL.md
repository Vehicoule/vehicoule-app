---
name: nsh-longbridge
description: 'Build NSH app screens with nsh-longbridge, a styled component library (Button, Field, Select, Dialog, DataTable, Toast, ...) on nsh/base for TSX and Rust apps. Use when nsh.json "dependencies" or Cargo.toml lists nsh-longbridge, when code imports from "nsh-longbridge" or uses nsh_longbridge, or when asked to build NSH UI with this library. Works with the nsh skill: which component to use, how to compose, theme and test them.'
---

# nsh-longbridge

A component library for NSH apps: its look on `nsh/base`'s behavior, one Rust implementation for TSX and Rust apps,
every look a token. This skill works **alongside the `nsh` skill**, not instead of it: read that skill, its Design
Guides and Coding Guides for the app as usual. This page changes one of its steps (the app's `ui` layer) and adds what
the library needs.

Resolve `references/` paths relative to this skill's directory. The references are generated from the library's
specs; never invent an API: look a name up in its reference, then in the project's types or source (Documentation,
below).

## Detect the project

- **Uses the library**: `nsh.json` `"dependencies"` has `"nsh-longbridge"`, `Cargo.toml` depends on `nsh-longbridge`,
  or code imports from `"nsh-longbridge"` / `use nsh_longbridge::…`.
- **Mode**: as the `nsh` skill decides it: TSX (`nsh.json` has no `"rust"` and no nshm in `ext/`), mixed (a TSX entry
  with Rust nshm crates in `ext/`), Rust (`"rust"` and `"root"`). The library is one Rust crate that TSX imports as an
  nshm; components and props are the same in every mode.
- **Install** (only when the user asked for the library): `nsh add github:longbridge/nsh-longbridge`, which lists it in
  `nsh.json` `"dependencies"` and pins it in `nsh.lock`. A Rust app depends on the crate
  (`nsh-longbridge = { git = "https://github.com/longbridge/nsh-longbridge" }`) and `use nsh_longbridge::*`. It
  requires NSH 0.8 (`nsh --version`).

## The library is the app's `ui` layer

The `nsh` skill has an app create `src/ui/` with its core styled controls on `nsh/base` before the first screen. That
styled layer belongs to "the app or its chosen community library": in an app with nsh-longbridge, **this library is
that layer**.

- **Use a library component wherever one fits.** Do not write a Button, Input, Select, Dialog or any other control the
  library has over `nsh/base`, and do not wrap a library component only to rename it or fix its props. Check
  [components.md](references/components.md), including its "Not for" column, before building anything.
- **Change the look through tokens** (Theming, below): the app's theme file for the whole app, a `ThemeScope` for a
  region, `class` / `style` for one instance. Never copy a component to restyle it, and add no variant for one screen.
- **The app's own `src/ui/` holds** what the library does not: compositions of library components the app repeats (a
  settings row of `Field` and `Switch`, a page header, a toolbar of icon `Button`s, an empty state), the app's domain
  components, and the few controls the library lacks, built as the `nsh` skill says (on their `nsh/base` counterpart,
  with tokens). Features import library components directly or through these compositions, never `nsh/base` controls
  the library also has.
- **Everything else in the `nsh` skill still applies**: semantic tokens and no raw colors, motion inventories for
  screens (library components bring their own motion), accessibility and keyboard, tests that press every overlay and
  control, and the check, test and run loop.

## Choosing and composing components

[references/components.md](references/components.md) lists each component by what it is for and what to use instead;
each component's reference (`references/<name>.md`) has its usage, props, events, parts and examples. The rules agents
most often get wrong:

- **Forms are `Field`s.** Each labelled control sits in a `Field` with a `FieldLabel`, the control, then a
  `FieldDescription` and a `FieldError`; `FieldGroup` stacks fields, `FieldSet` with a `FieldLegend` titles a set,
  `orientation="horizontal"` with a `FieldContent` puts a setting beside its `Switch` or `Checkbox`. Set `invalid`
  and `disabled` on the `Field` once: it hands them, and its description or error, to the control. `Field` draws; the
  validation and form state are the app's code. NSH has no "labelled by", so still give the control an
  `accessibilityLabel` with the label's words.
- **`Label` vs children.** `Label` names a field (`htmlFor` its ref focuses it); the words beside a `Checkbox`, `Switch`
  or `RadioGroupItem` are their children, not a `Label`.
- **One value from a set**: `RadioGroup` for two to five options worth seeing; `Select` for a fixed list (options as
  `items` data: `SelectItem` `{ value, title, group?, disabled? }`); `Combobox` when the user types to filter a long
  list, picks several (`multiple`) or makes new ones (`creatable`). Commands are a `DropdownMenu` (a few, from a button) or a `Command` (many, searched; `CommandDialog` for a
  ⌘K palette), not a `Select`.
- **`ToggleGroup` vs `Tabs`**: `Tabs` (`TabsList`, `TabsTrigger`, `TabsContent`) switch views of one page;
  `ToggleGroup` picks values from a few toggles (alignment, view mode; its `value` is an array). Neither navigates
  between pages, and a form's labelled choice is a `RadioGroup`.
- **`AlertDialog` vs `Dialog`**: `AlertDialog` (`AlertDialogCancel` and `AlertDialogAction`) is a question that must be
  answered; `Dialog` holds a form or a message; `Popover` is a small panel next to its button. An undoable action
  is done at once and offers Undo in a toast, not a confirmation:
  `const { action } = await toast("Deleted", { action: { id: "undo", label: "Undo" } }); if (action === "undo") undo();`
  (`<Toaster />` once at the app's root).
- **`Table` vs `DataTable`**: `Table` for a few rows the app lays out (totals, controls in cells); `DataTable` for
  thousands of rows, sorting, resizing and fixed columns.
- **`Tooltip` only for hints the user can do without** (it hardly shows on touch screens): an icon button's name
  again, a truncated label's full text, a shortcut. Attach it with the `tooltip` host prop
  (`tooltip={<Tooltip>Add</Tooltip>}`); in Rust, on a `view()` around the component.
- **Icon-only controls need `accessibilityLabel`**: `<Button variant="ghost" iconOnly icon="plus" accessibilityLabel="Add" />`;
  so do a `Checkbox` or `Switch` without children, a `Select`, a `RadioGroup`, a `TabsList`.
- **`variant` and `size`, not classes**: variants have the usual names (`default`, `secondary`, `outline`, `ghost`,
  `destructive`, `link`; each component has only those it needs); `size` is `xs`, `sm`, `md` (the default) or `lg`
  and sets height, type, icon and padding together. There is no height prop.
- **Overlays take a `trigger` slot**: `<Dialog trigger={<Button>Edit</Button>}>`, the same for `AlertDialog`,
  `Sheet`, `Popover` and `DropdownMenu`; there is no `DialogTrigger` part. `CommandDialog` has none: the app opens it
  with `open` from its shortcut or its own button.
- **Controlled pairs, payloads as objects**: `value` + `onChange({ value })`, the field named after the prop
  (`checked`, `pressed`, `page`); `open` + `onOpenChange({ open, reason })`; `defaultValue` / `defaultOpen` where the
  component can keep its own state (`Checkbox`, `Switch` and `Toggle` are controlled only). Write
  `onChange={({ checked }) => done.set(checked)}`, never `onChange={(v) => …}`. Press events pass a `PressEvent`.
- **Names shared with `nsh/base`**: `Input`, `Button`, `Select`, `Dialog` and others exist in both. Import the
  library's; when a file needs both, rename one: `import { Input as BaseInput } from "nsh/base"`. In Rust do not
  glob-import both crates' builders (`nsh_longbridge::input` and NSH's `input`), and name
  `nsh_longbridge::PressEvent` by its path next to NSH's prelude.

## Theming

[references/theming.md](references/theming.md) has the tiers, theme files and scopes in full.

- **Three tiers.** Seeds (`radius`, `spacing`, `font-size`, `control-height`, `control-height-touch`, `duration`)
  reshape every component in proportion; semantic tokens (`primary`, `border`, `input`, `ring`, `destructive`,
  `success`, …) restyle a role; component tokens (`button-radius`, `button-default`; each reference lists its
  component's) restyle one kind. A token left unset derives from the tier below, so hover, press and focus follow a
  changed color.
- **The app's theme** is the file `nsh.json` `"theme"` names (a `cssVars` object with `theme`, `light` and `dark`),
  holding only what the app changes. The library's `themes/default.json` has every token at its default and
  `themes/*.json` presets (colors, a compact density) to copy from. The app's own Tailwind classes see only tokens its
  theme file has: copy a library token's entry there to use `bg-button-default` in app code.
- **A region**: `<ThemeScope tokens={{ "button-radius": "0px", "control-height": 28 }} appearance="dark" surface>`
  scopes the library's components inside it, overlays opened from it included. A Rust component that wraps library
  components calls `provide_theme_scope(tokens)` (a `ScopeTokens`) in its body instead of adding a view.
- **One instance**: `class` and `style` reach the root, merged last; `<part>Class` / `<part>Style` reach a part
  named in the reference's Parts table (`labelClass`, `iconClass`, `contentClass`). States are variants in the
  classes (`hover:`, `disabled:`), never props.
- **No raw colors**: token classes (`text-muted-foreground`, `bg-primary/90`) and token values only, as the `nsh`
  skill requires, even where a spec example shows a palette class to point at a part.

## TSX and Rust

- **TSX**: `import { Button, Field, type SelectItem } from "nsh-longbridge"`; props and events in camelCase
  (`iconOnly`, `onOpenChange`); a ref type per component (`InputRef`, `CheckboxRef`).
- **Rust**: `use nsh_longbridge::{ButtonVariant, IconName, Size, button};`. Each component `Foo` has a builder `foo()`
  with snake_case setters (`.icon_only(true)`, `.on_change(|checked: &bool| ..)`), its `FooProps`, `FooEvent`, choice
  enums (`ButtonVariant::Ghost`) and a ref API `FooApi` (`ComponentRef::api::<FooApi>()`). Press listeners take the
  event: `.on_press(move |_: &_| ..)`. Dates are `nsh_longbridge::chrono`'s.
- **Known gaps**:
  - A TSX string child of a Rust component shows nothing on NSH 0.7.0: if `<Button>Save</Button>` is empty, write
    `<Button><Text>Save</Text></Button>`. Rust's `.child("Save")` is not affected.
  - An element that refers to an element after it keeps the ref in a signal, since JSX reads a plain variable once:
    `const name = signal<InputRef>(); <Label htmlFor={name()}>Name</Label> <Input ref={name} … />`.
  - Cut text with `class="truncate"`: `numberOfLines` is not read on a Rust component.
- **The library's own words** ("Loading", "Close", month names, "Pick a date") are English by default: translate them
  with `setTranslator((key) => … ?? null)` from `"nsh-longbridge"` (kebab-case keys: `"loading"`, `"pick-a-date"`), or
  `nsh_longbridge::set_translator` in Rust. Call it again when the language changes.
- **Icons**: `icon`, `iconEnd` and `<Icon name="trash-2" />` take an `IconName`, a fixed set of lucide names the
  library ships; check the name in the types (`IconName`) before using it. An icon outside that set is an element
  child from the app's one SVG icon family, which the library places beside the label.

## Verify

Run the `nsh` skill's loop for the mode (`nsh check`, `nsh build`, `nsh test`; `cargo check` and `cargo test` in Rust;
`nsh run` to look). For every library overlay and control a feature adds, a test presses it by its label and waits for
the result:

```tsx
await app.press("label:Fruit");      // a Select's accessibilityLabel
await app.press("Banana");           // the option's title
await app.waitFor("Banana");
await app.press("Delete");           // a button opening an AlertDialog
await app.press("Continue");         // its AlertDialogAction
await app.press("Undo");             // the toast's action
```

Parts a test cannot reach by label have test ids (`Select`'s `triggerTestID` and `searchTestID`, `Combobox`'s
`inputTestID`, a toast's `testID` and `actionTestID`); `testID` is on each component's root. Headless tests prove
behavior: look at light and dark screenshots too.

## Documentation

- [references/components.md](references/components.md), one reference per component (`references/<name>.md`) and
  [references/theming.md](references/theming.md), generated from the specs on the library's main branch.
- The version the app uses: TSX declarations in `.nsh/types` (`nsh check` makes them); in Rust the crate's source
  (`cargo metadata` gives its path). Each component's full spec (states, accessibility, tokens, NSH gaps, decisions)
  is `docs/components/<name>.md` in the repository, at the revision `nsh.lock` pins; each reference links it.
- Online: [github.com/longbridge/nsh-longbridge](https://github.com/longbridge/nsh-longbridge) and the gallery,
  [longbridge.github.io/nsh-longbridge](https://longbridge.github.io/nsh-longbridge/), which shows every component and
  makes theme files.
