# UI references

For app architecture and milestone scope, see [PLAN.md](PLAN.md). For visual tokens, adaptive layout rules, and iconography, see [DESIGN.md](DESIGN.md). For verified 120 Hz benchmarks and Desktop GraalVM CE packaging rationale, see [UI-DECISION.md](UI-DECISION.md).

## First integration check (M2)

1. Smoke-test `vehicoule_ffi.kt` (UniFFI `0.33` JNA bindings + native `libvehicoule_ffi.dylib` / `.so` / `.dll`) inside a minimal **Compose Multiplatform `1.13` + Nucleus `3.0.4` + GraalVM CE 25 (`-Os`, `128m`)** desktop binary before building full screens.
2. Build **Slice 1 (Shell & Player)** inside shared `commonMain` driving both `apps/android/` (Media3 `VehicoulePlaybackService`) and Desktop (Nucleus Tao + `libmpv 0.42`) from reactive `SnapshotObserver` updates. Verify 120 Hz scrolling, zero idle CPU when paused, real local/signed-plugin playback, and Light/Dark visual sign-off before adding screens.

## Official documentation

| Target | References |
| --- | --- |
| Compose Multiplatform & M3E | [Compose Multiplatform docs](https://www.jetbrains.com/help/kotlin-multiplatform-dev/compose-multiplatform-getting-started.html), [Compose Material 3 releases](https://developer.android.com/jetpack/androidx/releases/compose-material3), [Material 3 Adaptive layouts](https://developer.android.com/develop/ui/compose/layouts/adaptive). |
| Desktop Packaging (Nucleus + GraalVM CE) | [Nucleus Framework](https://github.com/kdroidFilter/Nucleus), [GraalVM Community Edition Native Image](https://www.graalvm.org/latest/reference-manual/native-image/). Pin GraalVM CE (GPLv2+CPE) — never Oracle GraalVM GFTC. |
| Android Media & Platform | [Android Media3](https://developer.android.com/media/media3), [Google's Android agent skills](https://developer.android.com/tools/agents/android-skills/browse). |
| iOS (M3) | [Compose Multiplatform iOS interop](https://www.jetbrains.com/help/kotlin-multiplatform-dev/compose-uikit-integration.html), [Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/). |

## Upstream skills in this repository

| Skill | Upstream snapshot |
| --- | --- |
| [adaptive](../.agents/skills/adaptive/SKILL.md) and [jetpack-compose-performance](../.agents/skills/jetpack-compose-performance/SKILL.md) | [Google Android skills](https://github.com/android/skills/tree/7f7b21730a605d112ca9f79b6e40105ce7b670ee/jetpack-compose) |
| [android-jni-security](../.agents/skills/android-jni-security/SKILL.md) | Repository JNI / FFI security checklist |
| [code-review](../.agents/skills/code-review/SKILL.md) | Repository parallel PR review workflow (Standards + Spec + Concurrency & Seams) |

The upstream snapshots include their bundled references and licenses. Update a skill and its references together, record the new source revision here, and keep Vehicoule-specific guidance in the project docs rather than editing upstream copies.
