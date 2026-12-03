<!-- Generated from docs/components/shimmer.md by `NSH_LONGBRIDGE_WRITE=1 cargo test --test skill`: edit that file, not this one. -->

# Shimmer

## Usage

- A status line for a wait of unknown length whose words say what is going on: an assistant thinking, a reply being
  generated, sources being searched, a file being read.
- Search terms: shimmer, text shimmer, shimmering text, shiny text, loading text, thinking indicator.

## When not to use

- Content of a known shape is loading: use `Skeleton`, which holds its place.
- A small area or a control is busy and there is nothing to say: use `Spinner` (a button's own `loading` has one).
- The progress is known: use `Progress`.
- Text the user must read carefully or act on: it is muted and moves, which draws the eye without being easy to read.

## API

| TSX | Rust | Type | Default | Description |
|---|---|---|---|---|
| `children` | `children` | `string` | Required | The words: one string (`<Shimmer>Thinking…</Shimmer>`, `.children("Thinking…")`; words and values as one template string), which may change |
| `class` / `style` | `class` / `style` | | | The root: the type (`text-sm font-medium`), which both the words and the highlight take; the words' color (`text-…`, over `shimmer-foreground`); layout |

No events, no parts, no slots, no ref methods.

Each name is checked against [api-design.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/api-design.md):

- `Shimmer`: X1, X2 (`Shimmer`, `ShimmerElement`, `shimmer()`, `ShimmerProps`, no events: `NoEvent`). A3: the name
  of the same component in shadcn/ui's AI elements.
- `children`: D1 (required: the component means nothing without its words). **Deviates from L3 (A4)**: L3 makes
  `children` a `Prop<Children>` and wraps a string child in a `label` part (conventions.md "API"); here it is a
  `string` and there is no `label` part, because the words are drawn twice and NSH places an app's child elements
  once (see "Built on" and "Decisions"). The name stays `children`, so TSX writes the words as a child.
- `class` / `style`: P1 (NSH's host props on the root, not declared).
- Tokens: K1 (`shimmer-*`).

## Examples

```tsx
import { Shimmer } from "nsh-longbridge";

<Shimmer class="text-sm">Thinking…</Shimmer>

<Shimmer class="text-sm font-medium">{status()}</Shimmer>

<ThemeScope tokens={{ "shimmer-duration": 3000 }}>
  <Shimmer>Generating…</Shimmer>
</ThemeScope>
```

```rust
use nsh_longbridge::shimmer;

shimmer()
    .children("Thinking…")
    .app_class(Some("text-sm".into()))
```

## Tokens

What a theme file or a `ThemeScope` can set for it (types, derived defaults and values in the full spec; how tokens work in [Theming](theming.md)): `shimmer-foreground`, `shimmer-highlight-foreground`, `shimmer-highlight-width`, `shimmer-duration`, `shimmer-animate`.

## Full spec

[docs/components/shimmer.md](https://github.com/longbridge/nsh-longbridge/blob/main/docs/components/shimmer.md) also has how it is built on `nsh/base`, its variants, sizes, states, accessibility, tokens, NSH gaps and design decisions.
