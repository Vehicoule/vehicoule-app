---
name: code-review
description: Review a Vehicoule branch or PR against a fixed base using independent standards, specification and concurrency reviews.
---

Resolve the requested base (default `origin/main`) to a commit. Inspect its merge-base diff against the reviewed head, excluding generated files:

```sh
git diff "$base"...HEAD -- . ':!Cargo.lock' ':!apps/android/playback/src/main/java/org/vehicoule/ffi/vehicoule_ffi.kt'
git log --oneline "$base"..HEAD
```

For a working-tree review, include the requested staged, unstaged and untracked changes. Skip an empty diff. Give independent read-only sub-agents the same base, head, checkout and file scope. Run the applicable axes in parallel:

| Axis | Question and sources |
| --- | --- |
| Standards | Which change violates [repository rules](../../../AGENTS.md), [engineering invariants](../../../docs/ARCHITECTURE.md) or, for UI, the [design guide](../../../docs/DESIGN.md)? Distinguish rules from maintainability judgments such as duplication, misplaced ownership or speculative abstractions. |
| Spec | Compare the diff with the PR or linked issue, the user's brief and the relevant [plan](../../../docs/PLAN.md) or design decision. Identify missing requirements, incorrect behavior and scope creep. State if no spec is available. |
| Concurrency & Seams | For async, state, I/O or lifecycle changes, trace simultaneous operations, cancellation racing with completion, non-atomic updates, incomplete invalidation and the real downstream consumer. Check deterministic integration coverage. |

Report each axis separately, including skipped axes and the reason. Give actionable findings a severity, file and line, triggering condition and consequence. End with the count and highest severity per axis. Resolve P1/P2 findings before pushing or merging.
