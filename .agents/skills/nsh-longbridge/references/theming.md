<!-- Generated from docs/tokens.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Tokens

Tokens are the one source of the library's look. Components hold no color literals and no scattered sizes: every
color and every size someone may want to tune is a token. Fixed geometric relationships (the gap between an icon and
its label growing with `size`) are functions in `foundation`, and those functions read tokens too.

## What NSH provides (the constraints)

- An NSH token is a color (a light and a dark value), a number (points, or unitless) or a font family. Shadows,
  gradients and easing curves cannot be tokens.
- A theme file is a `cssVars` object (`theme`, `light` and `dark` sections). `nsh.json`'s `"theme"` names it, over
  `nsh-base`'s default (the `neutral` palette). A name the theme adds is one of the app's own tokens.
- A surface has one set of tokens, and reading one subscribes: after `setTheme` / `set_tokens`, the bindings that read
  it run again. The core has no per-subtree tokens; this library scopes them itself ("Scopes" below).
- Tailwind classes and TSX's `token()` see only the tokens a theme file has; this library's derived defaults apply in
  its own components only. An app that wants `bg-button-default` in its own classes writes that token into its theme
  file (copied from `themes/default.json`).

## Three tiers

Names follow Tailwind 4's variables: kebab-case, without `--`.

### 1. Seeds: a few knobs that move everything

| Token | Default | Derives |
|---|---|---|
| `radius` | 10 (0.625rem) | `radius-sm/md/lg/xl` |
| `spacing` | 4 | Paddings and gaps (Tailwind 4's `--spacing`) |
| `font-size` | 14 | The controls' `font-size-xs/sm/md/lg` and `icon-size-*` |
| `control-height` | 32 | `control-height-xs/sm/md/lg` with a pointer |
| `control-height-touch` | 40 | The same on a touch screen |
| `duration` | 150 (ms) | `duration-fast/slow` |
| `font-sans` / `font-mono` | The system's | Text |

`radius: 0` squares the whole library; `control-height: 28` makes it compact.

### 2. Semantic: roles

- **Colors**: the full set (`background`, `foreground`, `card`, `popover`, `primary`, `secondary`, `muted`,
  `accent`, each with its `-foreground`, `destructive`, `border`, `input`, `ring`, `chart-1..5`, `sidebar-*`), and
  this library's additions: `destructive-foreground`, `success` / `warning` / `info` with their `-foreground`,
  `overlay` (behind a modal) and `shadow` (the color of drop shadows).
- **Radii**: `radius-xs` = max(radius − 8, 0), `radius-sm` = radius − 4, `radius-md` = radius − 2, `radius-lg` =
  radius, `radius-xl` = radius + 4 (`radius-xs` is Tailwind's `rounded-xs`, for the smallest parts).
- **Control heights**: `control-height-xs/sm/md/lg` = control-height − 8 / − 4 / ± 0 / + 4 (24 / 28 / 32 / 36);
  `control-height-touch-xs/sm/md/lg` = control-height-touch − 8 / − 4 / ± 0 / + 8 (32 / 36 / 40 / 48).
  `touch-target` (44) is the smallest target on a touch screen: a smaller control gets a hit slop, not a larger look.
- **Type**: controls use `font-size-xs/sm/md/lg` = font-size − 2 / − 1 / ± 0 / ± 0 (12 / 13 / 14 / 14, by the
  control's `size`). Body text and headings keep Tailwind's names and values (`text-xs` 12, `text-sm` 14, `text-base`
  16, `text-lg` 18), so they agree with NSH's Tailwind classes. `font-weight-medium` 500, `font-weight-semibold` 600.
  Line heights are no tokens: `foundation`'s `line_height(size)` pairs them as Tailwind does (12→16, 13→18, 14→20,
  16→24, 18→28).
- **Icons**: an icon in a control is paired with its type, `icon-size-xs/sm/md/lg` = font-size − 2 / ± 0 / + 2 / + 2
  (12 / 14 / 16 / 16, by the control's `size`, buttons included). An icon without
  a size takes its control's; its color is its text's.
- **Lines and focus**: `border-width` 1, `ring-width` 3, `ring-opacity` 0.5 (`focus-visible:ring-ring/50
  ring-[3px]`).
- **Invalid**: `ring-invalid` = `destructive` at 20% (40% in dark): the ring of a focused invalid field.
- **States**: `opacity-disabled` 0.5. The press's sink is a scale: `scale-active` 0.97 for a control (a button, a
  toggle), `scale-active-sm` = 1 − (1 − scale-active) × 10/3 (0.9) for a small one (a checkbox, a radio, a tab's or a
  dialog's close button, a field's buttons). `-sm` names the small controls, not `size="sm"`: a small `Button` reads
  `scale-active`. `scale-active-sm` is kept between 0.8 and 1, so a deeper `scale-active` does not halve a checkbox,
  and one above 1 (a press that grows) leaves the small controls still; set `scale-active-sm` itself for either.
  `scale-active: 1` draws no sink anywhere, for a design system whose controls do not move when pressed; a held
  `Switch`'s thumb still stretches (its own motion, `switch.md`, not a sink).
- **Motion**: `duration-fast` = duration × 2/3, `duration-slow` = duration × 5/3; derived durations are whole
  milliseconds (rounded). Easing curves are fixed in `foundation`; with reduced motion a press does not scale and
  transitions take no time.
- **Shadows**: the geometry of each tier is fixed in `foundation` (`xs`, `sm`, `md`, `lg`, as Tailwind's), colored
  with the `shadow` token. A component picks a tier with its number token `<component>-shadow`: 0 none, 1 `xs`,
  2 `sm`, 3 `md`, 4 `lg`.

### 3. Component tokens: one kind of component

Names: `<component>[-<variant>][-<part>]-<property>[-<state>]`. Colors follow one rule: a fill is the bare name, the
text on it `-foreground`, an edge `-border`. The only state suffixes are `-hover`, `-active`, `-focus`, `-invalid` and
`-disabled`.

- A control's form (`checked`, `indeterminate`, `open`) goes where a variant goes, not in a state suffix:
  `checkbox-checked-border`, `switch-checked-thumb`.
- The control itself (a box, a track, a ring) has the bare name; a secondary part adds its name (`switch-thumb`,
  `radio-group-item-dot`).
- Where a bare name is a semantic token: if it means the same, the component uses the semantic token and declares
  none (`card`, `card-foreground`; declaring it would refer to itself); if not, it adds `-background` (`input` is
  the semantic edge color of fields, so a field's fill is `input-background`).
- Focus tokens are `<component>-border-focus` (the edge while focused), `<component>-ring` (the ring) and
  `<component>-ring-invalid` (`ring-invalid` by default).
- Kinds: colors; lengths (type sizes, radii, sizes, gaps, in points); numbers (milliseconds, tiers, opacities,
  scales).

For example:

```
button-radius              = radius-md
button-height-sm           = control-height-sm (control-height-touch-sm on a touch screen)
button-default             = primary
button-default-foreground  = primary-foreground
button-default-hover       = button-default at 90%
button-outline-border      = border (input in dark)
input-border               = input
card-radius                = radius-xl
card-shadow                = 2 (sm)
```

Families share one set of tokens instead of each declaring its own: fields read `input-*` (`foundation::field`),
popup surfaces read `popover-*` (`foundation::popup`), menu-like lists read `menu-*` (`foundation::menu`). The
family's owner declares them; a member adds tokens only for what it alone has (`select-trigger-hover`).

Each component's tokens are listed in its spec (`docs/components/<component>.md`) in a block generated from its
`tokens!` (`<!-- tokens:<component> -->`), with the columns `| Token | Type | Derived default | Value |`: the derived
default as an expression (`light_dark(a, b)`, `pointer_touch(a, b)`, `a × 90%`, `spacing × 2`, `max(a, b)`,
`min(a, b)`), the value as it
resolves on `nsh-base`'s default theme, with its touch value. Notes go in a paragraph under the table. A test keeps
the block and the code the same.

## Scopes

```tsx
<ThemeScope tokens={{ primary: "#2563eb", "button-radius": "0px" }} appearance="dark">
  {/* this library's components in here use these values, in dark */}
</ThemeScope>
```

- `tokens`: CSS values (colors, `px` / `rem`, numbers); one that does not parse is ignored with a warning. Scopes
  nest, the inner one winning.
- `surface`: paints the scope with `background` and its text with `foreground`, so a part forced to dark is not left
  on the app's light page.
- `appearance`: `"light"`, `"dark"`, or unset (the app's). When set, this library takes both values of a color from
  that appearance. What this library does not draw (the app's own Tailwind classes, NSH's native controls) is not
  affected.
- A `ThemeScope` is a plain view the app's `class` and `style` lay out. Its scope reaches what is made inside it,
  however deep, overlays opened from inside it included.

### A scope without a view (Rust)

A Rust component that wraps this library's components (another component library's button built on `Button`) would
need a `ThemeScope` around every instance: a layout node of its own, the instance's size constraints moved onto it.
It provides the scope in its own body instead:

```rust
use std::sync::LazyLock;
use nsh_longbridge::{ButtonVariant, ScopeTokens, button, provide_theme_scope};

/// One table for every instance: parsed once, shared by all of them.
static TOOLBAR: LazyLock<ScopeTokens> =
    LazyLock::new(|| ScopeTokens::new().set("button-radius", "0px").set("control-height", 28));

#[component]
fn ToolbarButton(props: ToolbarButtonProps, _cx: Scope<NoEvent>) -> impl IntoElement {
    provide_theme_scope(TOOLBAR.clone());
    button().variant(ButtonVariant::Ghost).child(props.children)
}
```

- `provide_theme_scope(tokens)` provides the scope to what the current component makes after the call, however deep,
  and returns its [`Theme`](https://github.com/longbridge/nsh-longbridge/blob/main/docs/tokens.md#resolution). It adds no view. `provide_theme_scope_with(tokens, appearance)` also forces
  an appearance (`ThemeAppearance::Dark`; `None` keeps the one around it), the option as an argument of a `_with`
  function as NSH's Rust functions take theirs. `ThemeScope` is `provide_theme_scope_with` and a view.
- The rules are `ThemeScope`'s: the same resolution order; scopes nest with `ThemeScope`s and with each other, the
  inner one winning and the outer one's other values kept; defaults derived inside it follow it (`button-default`
  follows its `primary`, an app value equal to a default too); overlays opened from inside it read it.
- Each argument takes what `ThemeScope`'s setter of the same name takes (NSH's `IntoProp`, as every component's prop
  setter): a value, a signal, memo or prop of it (`props.tokens` of a wrapper passed on), or a closure returning one;
  a change reaches what read it.
- It paints nothing. A wrapper that wants `surface`'s look paints its own root with the returned `Theme`
  (`t.color(BACKGROUND)`).
- **Cost.** A `ScopeTokens` is parsed once, when it is first read, and its clones share that parse: one table kept by
  the wrapper (a `static`, a value made once) is parsed once however many instances read it. Each instance adds at most
  one small node pointing at the shared values and at the scope around it; nothing is copied. A changed table (`set`, a
  new value) is parsed again, once.
- **Rust only.** A TSX component provides a native component's context only by making an element, so a TSX app keeps
  `ThemeScope`: one around a whole list or region scopes every instance in it with a single view and a single parse,
  and one instance's look goes through `class` and `style`. A `tokens` object passed to many `ThemeScope`s is
  converted, and parsed, once per `ThemeScope`.

## Theme files

- `themes/default.json`: every token at its default, with references. Both a reference and a starting point.
  Derived lengths are written as `calc(...)`, even a single reference (`calc(var(--x))`): NSH skips `calc()`, so
  this library derives them, and NSH would read a bare `var()` as a color. Derived colors are written as `var()` and
  `color-mix()`, which NSH reads. So an app's Tailwind classes see the derived colors, not the derived lengths.
- `themes/*.json`: presets (indigo, blue, green, amber or rose colors, a compact density). The default's colors are
  the `neutral` palette.
- An app points `nsh.json`'s `"theme"` at its own file and writes only the tokens it changes; to use this library's
  tokens in its Tailwind classes, it copies their entries too.

How a read resolves and how the library declares its tokens: [docs/tokens.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/tokens.md).
