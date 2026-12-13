# UI direction

## Compose Multiplatform for Android and Desktop

M2 delivers Android Shell & Player first, using Material 3 Expressive and Media3. Desktop Music remains in M4. Share portable UI as needed without requiring a Desktop version of each Android slice.

- `apps/shared/src/commonMain` holds the Zinc and Graphite themes, playback UI models, lyrics timing and reusable Compose controls. Keep generated bindings and platform APIs out of this code.
- `apps/shared/src/hostMain` maps generated UniFFI playback types to UI models. Both apps compile this directory alongside their Kotlin bindings.
- `apps/android` owns the Android lifecycle and Media3 service. `apps/desktop` owns windowing, OS integration and packaging. Rust owns playback state, including coordination with the libmpv backend on Desktop.

GPUI remains a Desktop fallback if Compose proves unsuitable. Switching would require a new Desktop UI over the [Rust Desktop host](../crates/vehicoule-desktop/src/lib.rs). Android and the Rust domain can stay in place.

Use the [design guide](DESIGN.md) for the controls in scope. Check resolved dependencies for available components. [Material 3 releases](https://developer.android.com/jetpack/androidx/releases/compose-material3) · [Media3](https://developer.android.com/media/media3)

## Desktop prototype scope

The December 7–8 JVM prototype used Compose Multiplatform 1.13.0 with Nucleus 3.0.4 for Tao windowing and GraalVM CE 25 Native Image for packaging. The [FFI probe](../README.md#verify-the-desktop-native-bridge-optional-prototype) verifies library loading, a shuffle command round trip and a versioned library callback in a packaged executable. Full playback, keyboard navigation, accessibility and release packaging still need validation in M4.

A separate Kotlin/Native experiment (`bitsycore/compose-desktop-native 1.13.0-2`) used SDL3 windowing and called Skia directly through Kotlin interop to render with Metal on macOS. The tested build lacked accessibility and native media controls and had trackpad scaling issues. Its measurements apply only to that experiment.

## Prototype measurements

The December prototype used 500 items and four phases on a 120 Hz display: 3 s idle, 3 s with shader effects, 4.5 s scrolling 18,000 dp and 3 s searching. Desktop results below are from an M5 Mac. They describe the benchmark app. Production startup, package size and memory need measurement with the Rust host and native media libraries included. The [original benchmark record](https://github.com/Vehicoule/vehicoule-app/blob/efc033ccef93941b1a83d8da4e9299f503970bb9/docs/UI-DECISION.md) includes the full framework comparison, GC timings and packaging recipe used for the prototype.

| Desktop configuration | App bundle | First frame | FPS | Jank | Physical footprint |
| --- | ---: | ---: | ---: | ---: | ---: |
| JDK 25 AOT, warm | 171 MB | 364 ms | 120.0 | 0.1% | 277.5 MB |
| GraalVM CE, `-O2`, 256 MB heap | 94.1 MB | 217 ms | 119.8 | 0.2% | 263.2 MB |
| **GraalVM CE, `-Os`, 128 MB heap** | **88.2 MB** | **213 ms** | **119.9** | **0.1%** | **164.7 MB** |
| Mandrel 25, `-Os`, 128 MB heap | 99.2 MB | 217 ms | 119.8 | 0.2% | 155.1 MB |
| Oracle GraalVM, PGO, 128 MB heap | 90.6 MB | 217 ms | 119.7 | 0.2% | 198.3 MB |
| Kotlin/Native Desktop prototype | 30.5 MB | 151.7 ms | 120.1 | 0.1% | 140.8 MB |

The selected CE configuration used 0.6% CPU idle and 27.7% while scrolling. Frame work measured 1.07 ms at the median and 2.68 ms at p99. The Xiaomi 14 Android Compose prototype reached its first frame in 162 ms, ran at 120.3 FPS with 0.0% measured jank and used 103.3 MB PSS. PSS and macOS physical footprint are platform-specific metrics.

Flutter sustained 120 Hz but used 225.8 MB PSS on the same Android workload. Qt Quick used 180.0 MB and would require separate mobile media integration. GPUI performed well on desktop but depended on a community Android port.
