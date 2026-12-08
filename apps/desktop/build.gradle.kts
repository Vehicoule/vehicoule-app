import dev.nucleusframework.desktop.application.dsl.NativeImageOptimization

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.compose)
    id("org.jetbrains.compose") version "1.13.0"
    id("dev.nucleusframework") version "3.0.4"
}

kotlin {
    jvmToolchain(25)
}

dependencies {
    implementation("org.jetbrains.compose.ui:ui:1.13.0")
    implementation("org.jetbrains.compose.foundation:foundation:1.13.0")
    implementation("org.jetbrains.compose.material3:material3:1.13.0")
    implementation("dev.nucleusframework:nucleus.nucleus-application:3.0.4")
    implementation("dev.nucleusframework:nucleus.graalvm-runtime:3.0.4")
    implementation(libs.jna.jvm)
}

val ffi = layout.buildDirectory.dir("generated/ffi")
val buildRustFfi = tasks.register<Exec>("buildRustFfi") {
    val repository = layout.projectDirectory.dir("../..")
    inputs.files(
        fileTree(repository) {
            include(
                "Cargo.toml", "Cargo.lock", "VEHICOULE_PLUGINS_REV", "flake.nix", "flake.lock",
                "crates/**/Cargo.toml", "crates/**/uniffi.toml", "crates/**/*.rs",
            )
        },
        "build-rust-ffi.sh",
    )
    inputs.property("pluginsRevision", providers.exec {
        workingDir(repository.dir("../vehicoule-plugins"))
        commandLine("git", "rev-parse", "HEAD")
    }.standardOutput.asText.map { it.trim() })
    outputs.dir(ffi)
    commandLine("bash", "./build-rust-ffi.sh", ffi.get().asFile)
}

kotlin.sourceSets.main {
    kotlin.srcDir(buildRustFfi.map { ffi.get().dir("kotlin") })
}
sourceSets.main {
    resources.srcDir(buildRustFfi.map { ffi.get().dir("resources") })
}

nucleus.application {
    mainClass = "org.vehicoule.desktop.MainKt"
    graalvm {
        isEnabled = true
        javaLanguageVersion = 25
        jvmVendor = JvmVendorSpec.matching("GraalVM Community")
        toolchain { autoDownload = false }
        imageName = "Vehicoule"
        optimization = NativeImageOptimization.SIZE
        maxHeapSize = "128m"
        macOS { minimumSystemVersion = "14.0" }
    }
    nativeDistributions {
        packageName = "Vehicoule"
    }
}
