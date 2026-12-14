---
name: rust-dart-interop
description: Design or verify Flutter to Rust commands, snapshots, generated bindings and session lifetimes. Use android-jni-security for handwritten JNI.
---

Trace the real caller through the chosen adapter to the [host](../../../docs/ARCHITECTURE.md). Identify the owner of the session, callbacks and native buffers. Check the resolved generator and runtime versions before regenerating bindings. Keep the existing host authoritative during migration.

Separate command admission from backend confirmation. Fan out scoped changes from one owner when using UniFFI. Sample position only while needed. Reject stale generations and late samples after skips, revocation or disposal. Preserve opaque playback sources and typed errors across the boundary.

Exercise the real bridge with a command, a notification and teardown while work is pending. Reattach and verify the restored queue and playhead. Use deterministic synchronization and timeouts. Check that view disposal leaves service-owned playback intact.
