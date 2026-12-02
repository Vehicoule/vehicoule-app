---
name: code-review
description: "Review changes since a fixed point (commit, branch, tag, or merge-base) along three parallel axes: Standards (AGENTS.md, docs/DESIGN.md, docs/NOTES.md + smell baseline), Spec (docs/PLAN.md, docs/DESIGN.md, PR/issue requirements), and Concurrency & Seams (adversarial race, cancellation, persistence, invalidation, and cross-module integration checks). Use before opening or merging any Vehicoule PR, or whenever asked to review changes since a fixed point."
---

Multi-axis review of the diff between `HEAD` and a fixed point (typically `origin/main`):

- **Standards**: does the code conform to Vehicoule's documented coding & design standards (`AGENTS.md`, `docs/DESIGN.md`, `docs/NOTES.md`) and avoid baseline code smells?
- **Spec**: does the code faithfully implement the originating GitHub issue/PR description, `docs/PLAN.md`, and `docs/DESIGN.md` without missing requirements or scope creep?
- **Concurrency & Seams** *(run whenever the diff touches async tasks, locks, files, SQLite transactions, caches, lifecycle transitions, or UI task lifecycles)*: adversarial check for race conditions, stale-completion bugs, non-atomic read-modify-write, cache/token invalidation gaps, and broken cross-module producer/consumer seams.

All active axes run as **parallel read-only sub-agents** with fresh context windows so they never pollute each other's judgement, then this skill aggregates their reports side by side.

## Process

### 1. Pin the fixed point & exclude generated files

Pin the fixed point (`origin/main` by default, or the ref supplied by the caller). Confirm `git rev-parse <fixed-point>` succeeds and the diff is non-empty before spawning sub-agents.

Always exclude generated lockfiles and FFI bindings from the reviewed diff:

```bash
git diff <fixed-point>...HEAD -- ':!Cargo.lock' ':!android/app/src/main/java/org/vehicoule/ffi/vehicoule_ffi.kt'
```

Also capture the commit list via `git log <fixed-point>..HEAD --oneline`.

### 2. Identify the spec source

Locate the originating spec in this order:

1. GitHub PR description or linked issue(s) (`gh pr view` / `gh issue view`, or commit references like `#12`).
2. A task brief or file path supplied by the caller.
3. Relevant sections of `docs/PLAN.md` and `docs/DESIGN.md`.
4. If no spec exists, skip the **Spec** sub-agent and note `"no spec available"`.

### 3. Identify the standards sources

Always include:

- `AGENTS.md` (crate DAG, Rust style, Expo Exact architecture discipline, localization, anti-slop rules, security invariants)
- `docs/NOTES.md` (field invariants and Concurrency, Seams & End-to-End checklist)
- `docs/DESIGN.md` (when the diff touches `desktop/` or `android/` UI)
- `.agents/skills/exact-craft/SKILL.md` (when the diff touches `desktop/` or Exact UI — borderless `window-controls-overlay`, `.behindWindow` `backgroundMaterial="sidebar"`, `rusqlite 0.41.1` alignment, valid `Contract` attributes, WCAG-clamped dynamic accents, no silent `NullBackend` in prod, structural clarity without artificial LoC code-golfing)

On top of the repository standards, the **Standards** axis carries this **smell baseline** (Fowler, _Refactoring_, ch. 3):

- **The repo overrides.** A documented repo standard always wins; where it endorses something the baseline would flag, suppress the smell.
- **Always a judgement call.** Each smell is a labelled heuristic, never a hard violation. Skip anything `rustfmt`, `clippy`, or `shellcheck` already enforces.

Smells (*what it is* -> *how to fix*):

- **Mysterious Name**: name doesn't reveal what it does or holds -> rename it.
- **Duplicated Code**: same logic shape repeated across hunks/files -> extract the shared shape.
- **Feature Envy**: method reaches into another type's data more than its own -> move it onto the data it envies.
- **Data Clumps**: same fields/params travel together repeatedly -> bundle into a domain/UI state type.
- **Primitive Obsession**: raw primitive/string standing in for a domain concept -> give it a typed wrapper/enum.
- **Repeated Switches**: same `match`/`when` cascade repeated across files -> consolidate into one mapping/method.
- **Shotgun Surgery**: one logical change forces scattered edits across many unrelated files -> gather into one module.
- **Divergent Change**: one module edited for several unrelated reasons -> split along real ownership boundaries.
- **Speculative Generality**: abstractions/hooks/flags added for needs the spec doesn't have -> delete and inline.
- **Message Chains**: long `a.b().c().d()` chains -> expose one intention-revealing method.
- **Middle Man**: wrapper that only forwards without adding boundary value -> call the target directly.
- **Refused Bequest**: implementer ignores or overrides most of an interface -> use composition or narrow the trait.

### 4. Spawn active sub-agents in parallel

Launch all active read-only `research` sub-agents in parallel and aggregate their reports:

- **Standards sub-agent brief**: provide the exact diff command, commit list, standards files (`AGENTS.md`, `docs/NOTES.md`, plus `docs/DESIGN.md` for UI changes), and paste the smell baseline above in full. Ask it to report per file/hunk (a) documented-standard violations (citing file + rule — explicitly checking PR size discipline > ~1,200 hand-written LoC, unused speculative i18n/theme bloat, procedural mock-artwork generators, and duplicate chrome controls) and (b) baseline smell judgement calls, distinguishing hard violations from judgement calls and skipping linter-enforced style items, under 400 words.
- **Spec sub-agent brief**: provide the exact diff command, commit list, and spec source/contents. Ask it to report (a) missing or partial requirements, (b) unrequested behavior (scope creep), and (c) implemented requirements whose behavior looks wrong, quoting the spec for each finding, under 400 words.
- **Concurrency & Seams sub-agent brief** *(whenever the diff touches async tasks, locks, files, SQLite transactions, caches, lifecycle transitions, or UI async tasks)*: provide the exact diff command and commit list, and ask it to act as an adversarial concurrency & integration reviewer checking these 5 failure modes with concrete `file:line` citations (under 400 words):
  1. **Parallel invocations**: what breaks if this path runs twice concurrently with the same key or two different keys sharing a derived resource (filename, temp path, row, channel)?
  2. **Cancellation vs. in-flight completion**: if Stop/Cancel/Clear/Route-change/Search-change/Drop arrives right after an async task finishes computing or queuing a result, can the stale result still mutate state, overwrite a newer view, or trigger side effects (missing generation counter bump on cancel)?
  3. **Non-atomic read-modify-write**: are file, SQLite (`BEGIN IMMEDIATE`), or shared-memory state transitions guarded by a single lock/transaction so an older write cannot roll back or steal ownership from a newer one?
  4. **Replace/delete invalidation gaps**: when a resource/plugin/item/image is replaced, deleted, or evicted, are all derived caches, tokens, decoded image/artwork caches, handles, and subscriptions cleaned up?
  5. **Producer/consumer seams**: for every persisted state, table, event, or snapshot written by this diff, verify the real downstream consumer reads that exact field/table/variant end-to-end (no orphaned tables, duplicate error representations, missing borderless window drag regions, or un-wired offline/fallback paths).

### 5. Aggregate

Present findings under separate `## Standards`, `## Spec`, and (when active) `## Concurrency & Seams` headings without merging or reranking across axes. End with a one-line summary of total findings and worst issue within each axis. Fix all P1/P2 findings before pushing or merging.
