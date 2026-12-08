# UI Strategy & Desktop Packaging — CMP + Nucleus + GraalVM CE

> Decision record & verified benchmark notes (2026-12-07 / 2026-12-08) for Vehicoule v2 (`vehicoule-core` Rust + UniFFI `0.33`).

## 1. Decision Summary

Vehicoule is a **mobile-first music app** backed by a shared **Rust core** (`crates/vehicoule-core`, `vehicoule-plugins-host`, `vehicoule-egress`, `vehicoule-ffi`).

- **UI stack:** **Compose Multiplatform (CMP `1.13.0`, Material 3 Expressive)** across Android, iOS, and Desktop.
  - **Android:** native Jetpack Compose (~`50–103 MB` PSS, 120 Hz, `0.0 %` jank, first-party Media3 / `MediaSessionService` / Android Auto / widgets / Material 3 Expressive).
  - **iOS (M3):** Compose Multiplatform iOS (Kotlin/Native + Skiko Metal, direct `AVAudioSession` / `MPNowPlayingInfoCenter` interop).
  - **Desktop (macOS / Windows / Linux):** **Nucleus `3.0.4`** (no-AWT **Tao** Rust windowing backend + native OS integrations) compiled to a standalone native binary via **GraalVM Community Edition 25 (`-Os`, `maxHeapSize = "128m"`)**.
- **Phase 2+ Desktop evolution / escape hatch:** because the domain, database, Wasm plugins, downloads, and playback logic live in Rust behind UniFFI, Desktop can later swap to Kotlin/Native Desktop (`compose-desktop-native` or a custom Rust `tao`/`accesskit`/`souvlaki` host) or another native shell **without rewriting Android or the Rust core**.

---

## 2. Verified Benchmark Comparison (macOS M5 120 Hz & Android Xiaomi 14 120 Hz)

Same 4-phase workload (3 s `idle_fx_off`, 3 s 120 Hz shader `fx_on`, 4.5 s 18,000 dp continuous `scroll`, 3 s `search`, 500 items).

### A. Best CMP GraalVM CE vs Other Candidate Frameworks

| Framework | Desktop `.app` | macOS TTFF | macOS FPS / Jank | macOS Idle / FX / Scroll CPU | macOS RAM (Phys) | Android APK (`arm64`) | Android TTFF (Xiaomi 14) | Android FPS / Jank | Android PSS (Xiaomi 14) | Mobile Music Fit |
|---|---:|---:|---|---:|---:|---:|---:|---|---:|---|
| **CMP + Nucleus (GraalVM CE `-Os 128m`)** | `88.2 MB` *(~33 MB zip)* | `213 ms` | `119.9` · `0.1 %` | `0.6 / 15.8 / 27.7 %` | `164.7 MB` | **`1.11 MB`** *(Jetpack Compose)* | `162 ms` | **`120.3` · `0.0 %`** | **`103.3 MB`** | **Best** (native Media3 / Android Auto / iOS interop) |
| **Flutter 3.50 (Impeller)** | `19.9 MB` | `213 ms` | `119.9` · `0.6 %` | `0.1 / 16.4 / 34.7 %` | `219.2 MB` | `15.54 MB` | `209 ms` | **`120.4` · `0.0 %`** | `225.8 MB` | Very good (plugin-based MediaSession/Auto) |
| **Qt Quick 6.12 (AOT QML)** | `149 MB` | `291 ms` | **`120.0` · `0.2 %`** | `0.5 / 15.7 / 23.6 %` | `108.9 MB` | `15.37 MB` *(45.9 MB STORED)* | **`132 ms`** | **`120.3` · `0.0 %`** | `180.0 MB` | Weak (manual C++/JNI/ObjC++ media plumbing + custom QML UI) |
| **GPUI (Rust)** | **`5.1 MB`** | **`186 ms`** | **`120.0` · `0.0 %`** | **`0.0 / 8.7 / 16.1 %`** | `106.4 MB` | `12.88 MB` *(community)* | `325 ms` | **`120.3` · `0.0 %`** | `157.0 MB` | Poor on mobile (community port, no native widgets) |
| **Exact (`main`, Rust)** | `17.4 MB` | `244 ms` | `118.6` · `0.5 %` | `2.3 / 1.1 / 45.5 %` | **`74.4 MB`** | `22.19 MB` | `276 ms`* | `120.4` · `0.0 %`* | `235.6 MB`* | Pre-1.0 / fast-moving (no native M3E on Android) |
| **Rune (Rust)** | `27.3 MB` | **`152 ms`** | **`120.0` · `0.0 %`** | `0.4 / 23.4 / 25.1 %` (`+1.7 %` Δ) | `105.5 MB` | `27.83 MB` | `141 ms` | `49.5` · `82.5 %` | `150.1 MB` | Unusable on Android 120 Hz (60 Hz cap / 30 Hz drops) |
| **Avalonia 12 (.NET 10 AOT)** | — | — | — | — | — | `19.55 MB` | `622 ms` | `120.3` · `0.0 %` | `260.2 MB` | High Android RAM/TTFF; C# FFI overhead |

*\*Exact Xiaomi 14 row from benchmark baseline (`30.57 MB` APK); `main` (`22.19 MB`) verified at `60.0 FPS` / `69.4 MB` PSS on emulator.*

### B. CMP Desktop Variants Tested (Why CE `-Os 128m` Won)

| CMP Variant | License | `.app` Bundle | TTFF | FPS / P99 / Max / Jank | `work` P50/P99 | Idle / FX / Scroll / Search | Phys Footprint |
|---|---|---:|---:|---|---:|---:|---:|
| **JDK 25 AOT (cold)** | OpenJDK | `170 MB` | `344 ms` | `120.0` · `9.36` · `13.7 ms` · `0.2 %` | `3.22 / 5.04 ms` | `1.0 / 38.8 / 53.4 / 23.6 %` | `289.4 MB` |
| **JDK 25 AOT (warm 10s)** | OpenJDK | `171 MB` | `364 ms` | `120.0` · `8.94` · `13.1 ms` · `0.1 %` | `3.78 / 5.46 ms` | `1.1 / 19.2 / 37.0 / 20.1 %` | `277.5 MB` |
| **JDK 28 JEP 544 (cold)** | OpenJDK | `166 MB` | `317 ms` | `120.0` · `9.34` · `13.0 ms` · `0.2 %` | `1.31 / 3.35 ms` | `1.0 / 25.3 / 47.3 / 21.8 %` | `292.1 MB` |
| **GraalVM CE (`-O2`, `256m`)** | GPLv2+CPE | `94.1 MB` | `217 ms` | `119.8` · `9.37` · `16.8 ms` · `0.2 %` | `0.97 / 2.60 ms` | `0.7 / 17.1 / 30.0 / 16.7 %` | `263.2 MB` |
| **GraalVM CE (`-Os`, `128m`)** | **GPLv2+CPE** | **`88.2 MB`** | **`213 ms`** | **`119.9` · `9.21` · `16.7 ms` · `0.1 %`** | **`1.07 / 2.68 ms`** | **`0.6 / 15.8 / 27.7 / 15.3 %`** | **`164.7 MB`** |
| **Mandrel 25 (`-Os`, `128m`)** | GPLv2+CPE | `99.2 MB` | `217 ms` | `119.8` · `9.34` · `16.6 ms` · `0.2 %` | `1.21 / 2.85 ms` | `1.1 / 17.7 / 26.9 / 17.0 %` | `155.1 MB` |
| **Oracle GraalVM (`-O3`, PGO, G1, `128m`)** | GFTC (avoid) | `90.6 MB` | `217 ms` | `119.7` · `9.33` · `24.9 ms` · `0.2 %` | `1.01 / 2.28 ms` | `0.8 / 16.4 / 27.8 / 19.0 %` | `198.3 MB` |
| **`compose-desktop-native 1.13.0-2` (K/N + SDL3)** | MIT (bus factor 1) | **`30.5 MB`** | **`151.7 ms`** | **`120.1` · `8.82` · `14.2 ms` · `0.1 %`** | **`0.30 / 0.67 ms`** | **`0.2 / 4.2 / 8.6 / 5.1 %`** | **`140.8 MB`** |

### Key Takeaways from Benchmarks & Live Testing

- **GraalVM CE (`-Os`, `128m`) vs JVM 25/28 AOT:**
  - **−48 %** bundle size (`170 → 88 MB`), **−41 %** RAM (`278–292 → 165 MB`), **−33 to −41 %** TTFF (`317–364 → 213 ms`), **−25 to −41 %** scroll CPU, **no AOT training step** in CI.
- **Why NOT Oracle GraalVM (`-O3` + PGO + G1):**
  - **License trap (GFTC):** restricts charging fees for products or services involving a redistributed Oracle GraalVM binary — incompatible with paid services and non-free.
  - **No practical runtime win:** Kotlin/Java frame work is already ~`1.0 ms` in both CE and Oracle (the remaining ~`27 %` CPU is Skia/Metal/Tao). CE `-Os 128m` measured **lower RAM** (`164.7` vs `198.3 MB`), **smaller bundle** (`88.2` vs `90.6 MB`), and **equal/better 120 Hz pacing** (`119.9 FPS`, `0.1 %` jank).
- **GC pauses measured (`-XX:+PrintGC` on 14.5 s stress test):**
  - **GraalVM CE 25.6 Serial GC (`128m`, `Adaptive2` default young gen):** **1** incremental pause of **`12.56 ms`** (`32.5M -> 3.0M`, `0` Full GC) → 1 doubled frame (`16.7 ms`) out of `1,258` (`0.1 %` jank, better than Flutter's `0.6 %`).
  - **Mandrel 25.0 LTS (`-Os`, `128m`):** **2** Full GCs (`11.10 ms` + `12.05 ms`), larger bundle (`99.2` vs `88.2 MB`), worse `P90`/`work_ms` — GraalVM CE 25.6 wins cleanly.
  - **Do NOT force small `-Xmn` (e.g. `-Xmn12m`):** while individual pauses drop to `1.5–6.9 ms`, GC triggers 13× in 14.5 s and increases dropped frames (`0.7 %` jank). Leave Serial GC's young gen at default.
- **Known desktop trade-off:** subtle macOS 120 Hz trackpad micro-jitter/latency compared to C++/AppKit native scroll (`Qt 6.12`, `Exact`), and ~`88 MB` `.app` floor (`53 MB` native binary + `14 MB` Skiko + `14 MB` `libjvm.dylib` shim + ~`7 MB` Nucleus/AWT dylibs).
- **Phase 2+ Kotlin/Native Desktop option (`bitsycore/compose-desktop-native`, benchmarked 2026-12-08):** measured dramatically lighter/faster on macOS Metal (`30.5 MB`, `151.7 ms` TTFF, `0.30/0.67 ms` work, `4.2 %` shader CPU, `8.6 %` scroll CPU, `140.8 MB` phys footprint, full upstream M3E) via zero-JNI `cinterop` Skia calls and a single-thread Metal loop. **Not adopted for v2 launch** due to bus factor = 1, hardcoded Windows wheel scaling breaking macOS trackpad feel, no integrated OS titlebar/media controls, zero accessibility, untested Linux 1.13, and no LazyList prefetch. Kept as a clean Phase 2+ swap (or custom Rust `tao`/`accesskit`/`souvlaki` host) once v2 is stabilized — zero `commonMain` UI rewrite required.

---

## 3. Recommended Desktop Gradle Recipe (`build.gradle.kts`)

```kotlin
import dev.nucleusframework.desktop.application.dsl.NativeImageOptimization
import dev.nucleusframework.desktop.application.dsl.TargetFormat
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("org.jetbrains.kotlin.jvm") version "2.4.21"
    id("org.jetbrains.compose") version "1.13.0"
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.21"
    id("dev.nucleusframework") version "3.0.4"
}

java {
    sourceCompatibility = JavaVersion.VERSION_25
    targetCompatibility = JavaVersion.VERSION_25
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_25)
    }
}

dependencies {
    // Explicit Compose deps — avoid `compose.desktop.currentOs` which drags Material 2 into native-image
    implementation("org.jetbrains.compose.ui:ui:1.13.0")
    implementation("org.jetbrains.compose.foundation:foundation:1.13.0")
    implementation("org.jetbrains.compose.material3:material3:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")

    // Nucleus 3.0.4: Tao no-AWT windowing + automatic GraalVM reachability metadata
    implementation("dev.nucleusframework:nucleus.core-runtime:3.0.4")
    implementation("dev.nucleusframework:nucleus.window-runtime:3.0.4")
    implementation("dev.nucleusframework:nucleus.nucleus-application:3.0.4")
    implementation("dev.nucleusframework:nucleus.graalvm-runtime:3.0.4")
    // Optional for music app OS media controls:
    // implementation("dev.nucleusframework:nucleus.media-control:3.0.4")
}

nucleus.application {
    mainClass = "org.vehicoule.desktop.MainKt"

    graalvm {
        isEnabled = true
        javaLanguageVersion = 25          // Defaults to GraalVM Community Edition (GPLv2+CPE)
        imageName = "Vehicoule"
        optimization = NativeImageOptimization.SIZE  // -Os: smaller binary, better L1i locality, 0 FPS loss
        maxHeapSize = "128m"              // Key RAM lever (-98 MB vs 256m); keep default young gen (no -Xmn)
        buildArgs.addAll(
            "-Dskiko.gpu.resourceCacheLimit=32M",    // Cap Skia/Metal GPU cache
        )
    }

    nativeDistributions {
        targetFormats(TargetFormat.Dmg, TargetFormat.Nsis, TargetFormat.Deb)
        packageName = "Vehicoule"
        packageVersion = "1.0.0"
    }
}
```

### Dev vs Release Workflow

- **Local dev:** run on standard JVM (`./gradlew run` + Compose Hot Reload) for ~2 s incremental builds and normal debugging.
- **Release / CI:** `./gradlew createGraalvmNativeDistributable` / `packageGraalvmDmg` / `packageGraalvmNsis` / `packageGraalvmDeb` (separate macOS, Windows, Linux runners; ~90 s per OS).
- **Fallback safety net:** if a future CMP release temporarily breaks GraalVM native-image, Nucleus can ship a standard JVM + JDK 25/28 AOT bundle without any application code changes.

---

## 4. Architecture & Implementation Guardrails for M2

1. **Keep the Kotlin heap tiny (`~3–20 MB` live set):**
   - All heavy state (SQLite, Wasm plugins via `wasmi`, egress streams, downloads, singleflight artwork cache, playback coordinator, `libmpv`) stays in **Rust (`vehicoule-ffi` / `vehicoule-core`)**.
   - Avoid large in-memory Kotlin image/model caches so GraalVM CE Serial GC stays fast and never triggers long Full GCs.
   - Strict UDF/MVI: Compose renders immutable scoped snapshots pushed via `SnapshotObserver` and dispatches intents back to Rust.
2. **Keep idle CPU near 0 % and 120 Hz frame work ~1 ms:**
   - Never run `withFrameNanos` or infinite animations while idle or paused.
   - Read animated values in the draw phase (`drawWithContent` / `graphicsLayer { }`) to avoid 120 Hz recomposition.
   - Always supply stable keys (`entry_id`, `MediaId`) and `contentType` in `LazyColumn` / `LazyRow`.
3. **Validate early in M2:**
   - Smoke-test `vehicoule_ffi.kt` (UniFFI `0.33` JNA bindings + native `libvehicoule_ffi.dylib`) inside `./gradlew runGraalvmNative` on day 1 before building full desktop screens.
   - Deliver UI in small visual slices with explicit sign-off: **Shell & Player** → **1–2 screens per PR**.
