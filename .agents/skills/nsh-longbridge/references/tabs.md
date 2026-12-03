<!-- Generated from docs/components/tabs.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Tabs

## Usage

- The sections of a settings page, the views of one object (Overview, Activity, Settings), a chart's periods, the panes
  of a dialog.
- Files or results the user opens beside each other in one pane and closes (a preview pane's open files, a query
  editor's result sets): `enclosed` tabs, each with a `TabsClose`.
- Search terms: tabs, tab bar, tab list, segmented control, segmented tabs, underline tabs, folder tabs, enclosed tabs,
  card tabs, closable tabs, close button on a tab.

## When not to use

| Need | Use instead |
|---|---|
| Navigating between pages or windows of the app | The app's navigation (`nsh/base`'s navigation, a sidebar) |
| A document workspace: tabs dragged between panes, split, pinned, kept across launches | A dock or tab area of the app's (gpui-kit's document tabs). Closable `enclosed` tabs cover a pane's few open items, not a workspace |
| Choosing a value a form submits | [RadioGroup](radio-group.md), [Select](select.md) |
| The system's segmented control on phones | `nsh/mobile`'s `SegmentedControl` (native on iOS and Android) |
| A bar at the bottom of a phone app | `nsh/mobile`'s `TabBar` |

## API

### Components

| Component | TSX | Rust | What it is |
|---|---|---|---|
| `Tabs` | `<Tabs>` | `tabs()` | The root: the value, the list and the panels |
| `TabsList` | `<TabsList>` | `tabs_list()` | The row (or column) of triggers |
| `TabsTrigger` | `<TabsTrigger>` | `tabs_trigger()` | One tab |
| `TabsClose` | `<TabsClose>` | `tabs_close()` | The "×" in a trigger: makes the tab closable |
| `TabsContent` | `<TabsContent>` | `tabs_content()` | The panel shown while its tab is selected |

TSX apps that also use `nsh/base`'s `Tabs` rename one (`import { Tabs as BaseTabs } from "nsh/base"`), as conventions
say.

### `Tabs`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `string` / `Prop<Option<SharedString>>` | Uncontrolled | The selected tab's value (controlled): the app sets it in `onChange`. A value it does not take is not kept: left out later, the tabs go back to `defaultValue` |
| `defaultValue` | `default_value` | `string` | — | The first value while uncontrolled |
| `orientation` | `orientation` | `"horizontal"` \| `"vertical"` (`Axis`) | `"horizontal"` | The list's direction and keys; the layout: the list above the panels (horizontal) or beside them (vertical). Read when made |
| `children` | `.child(..)` | `TabsList`, `TabsContent`, elements | — | |
| `class` / `style` | `class` / `style` | | | The root |

Event: `onChange({ value })` (`TabsEvent::Change(SharedString)`, `#[args(value)]`), when the user selects another tab
(a press, or an arrow, Home or End moving the focus to it). NSH's name (conventions), not `onValueChange`.

### `TabsList`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `variant` | `variant` | `"default"` \| `"line"` \| `"enclosed"` (`TabsVariant`) | `"default"` | `default`: a segmented list; `line`: underlined tabs on no fill; `enclosed`: folder tabs on a line along the panels, the selected one joined to its panel (see Variants) |
| `size` | `size` | `Size` | `"md"` | The list's height and the triggers' type, icon and padding |
| `accessibilityLabel` | `accessibility_label` | `string` | — | What screen readers call the list ("Sections") |
| `role` | `role` | `AccessibilityRole \| null` | `null` (a tab list) | The list's role. `"radiogroup"`: a radio group and its triggers radios, for a list that filters or sets what the page shows rather than switching between panels; see Accessibility. Other roles are not taken (a debug build warns). Read when made |
| `children` | `.child(..)` | `TabsTrigger`s, elements | — | The triggers, or views around them (a badge beside one) |
| `class` / `style` | `class` / `style` | | | The list |

### `TabsTrigger`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `value` | `value` | `string` | — | Its value, unique in its `Tabs` |
| `children` | `.child(..)` | text, elements | — | Its label, in a `label` part; an element (an icon) as it is, beside it |
| `icon` | `icon` | `IconName` | — | An icon before the label |
| `disabled` | `disabled` | `boolean` | `false` | No presses, passed over by the keys, dimmed |
| `accessibilityLabel` | `accessibility_label` | `string` | — | Its name, when its children have no text (an icon-only tab) |
| `accessibilityDescription` | `accessibility_description` | `string` | — | Read after the name |
| `hitSlop` | `hit_slop` | `number` \| `Partial<Edges>` (`EdgeInsets`) | 0 | How far outside its bounds presses still count (`nsh/base`'s): for triggers that stand apart; in a list they touch. No `null`, unlike `Button`'s (see Decisions) |
| `class` / `style` | `class` / `style` | | | The tab |
| `labelClass` / `labelStyle`, `iconClass` / `iconStyle` | `label_class` …, `icon_class` … | | | The `label` and `icon` parts |

Selecting is the root's `onChange`. A trigger's own events (`TabsTriggerEvent`) are for what a press does besides
selecting (pressing the selected tab again scrolls its view to the top) and for the focus:

| TSX | Rust | When |
|---|---|---|
| `onPress(e)` | `Press(PressEvent)`; `.on_press(move \|e: &PressEvent\| ..)` | Pressed (never while `disabled`), selected already or not, with [Button](button.md)'s `PressEvent`; after the root's `onChange` when the press selected it. Not for a tab the arrows reach |
| `onFocus` / `onBlur` | `Focus` / `Blur`; `.on_focus(..)` / `.on_blur(..)` | It took the keyboard focus (Tab, or an arrow in its list) / lost it |
| `onClose` | `Close`; `.on_close(..)` | The user asked to close it: its `TabsClose` was pressed, the middle mouse button was released over it, or Delete or Backspace while it has the keyboard focus. Only a tab with a `TabsClose` in it, never while `disabled`. The app removes the tab, and selects another if it was the selected one |

A trigger with a `TabsClose` in it is closable: Delete and Backspace close it while it has the keyboard focus, the
middle mouse button anywhere on it (as a browser's and an editor's tabs), and its
`accessibilityDescription`, when left out, is "Press Delete to close" (`close-tab-hint`, translatable). A trigger the
app removes while it has the keyboard focus gives the focus to the tab selected once the update has rendered, the one
the app selected in `onClose`, so the keyboard stays in the list and Delete again closes that one. Select the next tab,
else the one before, as tab strips do.

`onPress`, `onFocus` and `onBlur` are heard on the root, as Button's (button.md, NSH gaps G4): `nsh/base`'s `Tab`
reports its press without the data, and also when the arrows reach it. A trigger's state
is its `Tabs`' value, and `nsh/base`'s `Tab` is a tab for screen readers: no `selected`, `expanded` or `role` prop.

### `TabsClose`

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `accessibilityLabel` | `accessibility_label` | `string` | "Close" (`close`, translatable) | What screen readers call it; put the tab's name in it ("Close Report.pdf") |
| `hitSlop` | `hit_slop` | `number` \| `Partial<Edges>` (`EdgeInsets`) | 0 | How far outside its bounds presses still count, closing the tab (`nsh/base`'s type, as the trigger's): a larger target than its 16 points without a larger look. Around it, in its tab, a press selects the tab, so the slop takes those presses (see Decisions) |
| `iconClass` / `iconStyle` | `icon_class` / `icon_style` | | | The "×" |
| `class` / `style` | `class` / `style` | | | The button (visibility on hover, its place) |

Written in a `TabsTrigger`'s children, after its label. Being there makes the tab closable; a press on it reports the
trigger's `onClose` and does not select the tab. It is not a stop of Tab (the focused tab's Delete is the keyboard's
way); it is a button for screen readers, disabled with its tab. Outside a trigger it closes nothing (a debug build
warns). No events of its own: closing is the trigger's (`onClose`), where the tab's value is known.

### `TabsContent`

| TSX | Rust | Type | Description |
|---|---|---|---|
| `value` | `value` | `string` | The tab it belongs to |
| `accessibilityLabel` | `accessibility_label` | `string` | What screen readers call the panel, when its first heading does not name it (Accessibility) |
| `children` | `.child(..)` | elements | Made while selected, released otherwise |
| `class` / `style` | `class` / `style` | | The panel (`flex: 1`) |

A panel is a stop of Tab after its list (not beside a `role="radiogroup"` list, where it is no tab panel): see
Accessibility.

A `forceMount` (keeping a hidden panel's state) is not offered in P2: an app that must keep a panel's state keeps
it in its own signals, or shows and hides its own views with the value.

### Parts

| Part | What | Customize with |
|---|---|---|
| list | `nsh/base`'s tab list | `TabsList`'s `class` / `style` |
| trigger | `nsh/base`'s tab | `TabsTrigger`'s `class` / `style` |
| `label` | The text wrapping each string child of a trigger | `labelClass` / `labelStyle` |
| `icon` | A trigger's icon | `iconClass` / `iconStyle` |
| close | A trigger's `TabsClose` | `TabsClose`'s `class` / `style`, its "×" `iconClass` / `iconStyle` |
| content | A panel | `TabsContent`'s `class` / `style` |

## Examples

```tsx
import { signal } from "nsh";
import { Card, CardContent, Tabs, TabsContent, TabsList, TabsTrigger } from "nsh-longbridge";

const tab = signal("account");

<Tabs value={tab()} onChange={({ value }) => tab.set(value)} class="w-[400px]">
  <TabsList accessibilityLabel="Settings">
    <TabsTrigger value="account">Account</TabsTrigger>
    <TabsTrigger value="password">Password</TabsTrigger>
    <TabsTrigger value="billing" disabled>Billing</TabsTrigger>
  </TabsList>
  <TabsContent value="account">
    <Card><CardContent>{/* account form */}</CardContent></Card>
  </TabsContent>
  <TabsContent value="password">
    <Card><CardContent>{/* password form */}</CardContent></Card>
  </TabsContent>
</Tabs>

// Underlined, uncontrolled, small, with icons.
<Tabs defaultValue="overview">
  <TabsList variant="line" size="sm" accessibilityLabel="Views">
    <TabsTrigger value="overview" icon="layout-dashboard">Overview</TabsTrigger>
    <TabsTrigger value="activity" icon="activity">Activity</TabsTrigger>
  </TabsList>
  <TabsContent value="overview">{/* … */}</TabsContent>
  <TabsContent value="activity">{/* … */}</TabsContent>
</Tabs>

// Folder tabs the user closes.
<Tabs value={file()} onChange={({ value }) => file.set(value)}>
  <TabsList variant="enclosed" accessibilityLabel="Open files" class="w-full">
    {files().map((f) => (
      <TabsTrigger value={f.id} onClose={() => closeFile(f.id)}>
        {f.name}
        <TabsClose accessibilityLabel={`Close ${f.name}`} />
      </TabsTrigger>
    ))}
  </TabsList>
  {files().map((f) => <TabsContent value={f.id} class="border border-t-0">{/* … */}</TabsContent>)}
</Tabs>

// Vertical.
<Tabs defaultValue="general" orientation="vertical">
  <TabsList accessibilityLabel="Preferences">
    <TabsTrigger value="general">General</TabsTrigger>
    <TabsTrigger value="appearance">Appearance</TabsTrigger>
  </TabsList>
  <TabsContent value="general">{/* … */}</TabsContent>
  <TabsContent value="appearance">{/* … */}</TabsContent>
</Tabs>
```

With NSH 0.7.0, write a string child inside `<Text>` for now (Button's G0). The icons named here are lucide names the
library adds to `IconName` as needed.

```rust
use nsh_core::prelude::*;
use nsh_longbridge::{tabs, tabs_content, tabs_list, tabs_trigger, Size, TabsVariant};

let tab = signal(SharedString::from("account"));

tabs()
    .value(move || Some(tab.get()))
    .on_change(move |value: &SharedString| tab.set(value.clone()))
    .child(
        tabs_list()
            .variant(TabsVariant::Line)
            .size(Size::Sm)
            .accessibility_label("Settings")
            .child(tabs_trigger().value("account").child("Account"))
            .child(tabs_trigger().value("password").child("Password")),
    )
    .child(tabs_content().value("account").child(account_form()))
    .child(tabs_content().value("password").child(password_form()))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `tabs-gap`, `tabs-list`, `tabs-list-radius`, `tabs-list-padding`, `tabs-list-height-xs`, `tabs-list-height-sm`, `tabs-list-height-md`, `tabs-list-height-lg`, `tabs-trigger-radius`, `tabs-trigger-padding-x`, `tabs-trigger-foreground`, `tabs-trigger-hover-foreground`, `tabs-trigger-selected`, `tabs-trigger-selected-foreground`, `tabs-trigger-selected-border`, `tabs-trigger-selected-shadow`, `tabs-trigger-border-focus`, `tabs-trigger-ring`, `tabs-line-indicator`, `tabs-line-indicator-width`, `tabs-line-selected`, `tabs-line-selected-foreground`, `tabs-enclosed-selected`, `tabs-enclosed-border`, `tabs-close-radius`, `tabs-close-hover`.

## Full spec

[docs/components/tabs.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/tabs.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
