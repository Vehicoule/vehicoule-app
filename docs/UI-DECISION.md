# Shared UI and desktop packaging

**Decision recorded 7–8 December 2026.** Use Compose Multiplatform 1.13.0 and Material 3 Expressive for shared screens. Package the desktop shell with Nucleus 3.0.4 (Tao windowing) and GraalVM Community Edition 25 Native Image. The Rust desktop host and Android Media3 shell exist. M2 delivers the shared UI foundation, native-image FFI proof and Shell & Player; M3 completes Music v1 screens and OS release packaging.

## Platform boundary

| Target | Shared screen renderer | Platform responsibilities |
| --- | --- | --- |
| Android | Compose on Android | Media3 `MediaSessionService`, file access through SAF, system bars, Android Auto and widgets |
| Desktop | Compose with Nucleus Tao | Native windows and file picker, LGPL libmpv, OS media controls through `nucleus.media-control` (Now Playing, MPRIS, SMTC) |
| iOS (M4) | Compose on Kotlin/Native with Skiko Metal | AVAudioSession, MPNowPlayingInfoCenter and system pickers |

Music needs background playback and OS transport controls on mobile. Compose keeps the first-party Android media integration while allowing all three targets to reuse the screen code. Keep packaging, windowing and player integration outside `commonMain`. The Rust engine owns the database, provider runtime, caches, network I/O and queue.

## Measurements behind the decision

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

Flutter sustained 120 Hz but used 225.8 MB PSS on the same Android workload. Qt Quick used 180.0 MB and would require separate mobile media integration. GPUI performed well on desktop but depended on a community Android port. The Kotlin/Native Desktop prototype showed lower CPU and startup costs, but its tested build lacked accessibility and native media integration and had trackpad scaling issues. Revisit it after launch when those gaps can be tested again.

## M2 implementation and acceptance

1. **Prove the FFI path first.** Package the generated UniFFI 0.33 Kotlin/JNA bindings and native library in a minimal Nucleus native image. Open the host and attach a snapshot observer. Call `refreshLibrary(FfiUniverse.MUSIC)` and wait with a timeout for a Library notification with the returned snapshot version. Detach the observer and dispose the host. A JVM-only run does not exercise native-image reachability or library loading.
2. **Configure desktop packaging.** Use Java 25, explicit Compose UI, Foundation and Material 3 dependencies, Nucleus Tao and its GraalVM reachability support. Select Community Edition, size optimization (`-Os`) and `maxHeapSize = "128m"`. The prototype used a 32 MB Skiko GPU cache. Leave the Serial GC young generation at its default: forcing `-Xmn12m` increased measured jank from 0.1% to 0.7%.
3. **Measure the first real slice.** Build Shell & Player with Android Media3 and desktop libmpv. Aim for a 3–20 MB live Kotlin heap, near-zero idle CPU and roughly 1 ms frame work at 120 Hz. Consume scoped snapshots, defer animated reads to draw, key lazy lists by stable IDs and supply content types. Stop animation clocks while paused or idle.
4. **Package per OS (M3).** Use the JVM for development and build native release packages on their target runners (DMG, NSIS, Deb). Include dynamic LGPL libraries with notices and corresponding source. A JDK AOT desktop bundle is the fallback if a future Compose version breaks native-image support.

The [milestone plan](PLAN.md#6-milestones) tracks delivery. The [design guide](DESIGN.md) defines the visual acceptance criteria.
