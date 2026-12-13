import dev.nucleusframework.desktop.application.dsl.NativeImageOptimization

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.multiplatform) apply false
    alias(libs.plugins.android.kotlin.multiplatform.library) apply false
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.compose.multiplatform)
    alias(libs.plugins.nucleus)
}

val ffiProbe = providers.gradleProperty("ffiProbe")
    .map { it.isEmpty() || it.equals("true", ignoreCase = true) }
    .getOrElse(false)
val applicationName = if (ffiProbe) "VehicouleFfiProbe" else "Vehicoule"

kotlin {
    jvmToolchain(25)
}

dependencies {
    implementation(project(":shared"))
    implementation(libs.compose.multiplatform.ui)
    implementation(libs.compose.multiplatform.foundation)
    implementation(libs.compose.multiplatform.material3)
    implementation(libs.nucleus.application)
    implementation(libs.nucleus.graalvm.runtime)
    implementation(libs.jna.jvm)
    testImplementation(libs.junit)
    testImplementation(libs.mockito.core)
}

val ffi = layout.buildDirectory.dir("generated/ffi")
val buildRustFfi = tasks.register<Exec>("buildRustFfi") {
    // Cargo already tracks the Rust sources and embedded inputs in both repositories.
    outputs.upToDateWhen { false }
    outputs.dir(ffi)
    commandLine("bash", "./build-rust-ffi.sh", ffi.get().asFile)
}

kotlin.sourceSets.main {
    kotlin.srcDir(buildRustFfi.map { ffi.get().dir("kotlin") })
    kotlin.srcDir("../shared/src/hostMain/kotlin")
    if (ffiProbe) kotlin.srcDir("src/ffiProbe/kotlin")
}
kotlin.sourceSets.test {
    kotlin.srcDir("../shared/src/hostTest/kotlin")
}
sourceSets.main {
    resources.srcDir(buildRustFfi.map { ffi.get().dir("resources") })
}

nucleus.application {
    mainClass = if (ffiProbe) "org.vehicoule.desktop.probe.FfiProbeKt" else "org.vehicoule.desktop.MainKt"
    graalvm {
        isEnabled = true
        javaLanguageVersion = 25
        jvmVendor = JvmVendorSpec.matching("GraalVM Community")
        toolchain { autoDownload = false }
        imageName = applicationName
        optimization = NativeImageOptimization.SIZE
        maxHeapSize = "128m"
        macOS { minimumSystemVersion = "14.0" }
    }
    nativeDistributions {
        packageName = applicationName
    }
}
