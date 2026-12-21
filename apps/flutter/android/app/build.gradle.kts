plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

import java.util.Properties

// Optional release signing. When all four inputs are present (environment
// variables or keystore.properties), the release build is signed. Otherwise
// (local dev, PR CI) the release APK stays unsigned so builds pass with zero
// secrets. Never commit keystores or credentials.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("keystore.properties")
    if (file.isFile) file.inputStream().use { load(it) }
}

fun signingInput(envName: String, propName: String): String? =
    System.getenv(envName)?.takeIf { it.isNotBlank() }
        ?: keystoreProperties.getProperty(propName)?.takeIf { it.isNotBlank() }

val releaseKeystorePath = signingInput("VEHICOULE_KEYSTORE_PATH", "keystorePath")
val releaseKeystorePassword = signingInput("VEHICOULE_KEYSTORE_PASSWORD", "keystorePassword")
val releaseKeyAlias = signingInput("VEHICOULE_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = signingInput("VEHICOULE_KEY_PASSWORD", "keyPassword")

val hasReleaseSigning = listOf(
    releaseKeystorePath,
    releaseKeystorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
).all { it != null }

val rustJniLibs = layout.buildDirectory.dir("rust/jniLibs")
val buildRustFfi = tasks.register<Exec>("buildRustFfi") {
    commandLine("bash", rootProject.file("../../android/build-rust-ffi.sh"), "build", rustJniLibs.get().asFile)
}

tasks.named("preBuild") { dependsOn(buildRustFfi) }

android {
    namespace = "org.vehicoule.flutter"
    compileSdk {
        version = release(37) { minorApiLevel = 1 }
    }
    buildToolsVersion = "37.0.0"
    ndkVersion = "30.0.16248370"

    sourceSets.getByName("main").apply {
        jniLibs.directories.add(rustJniLibs.get().asFile.absolutePath)
    }

    sourceSets.matching { it.name == "release" || it.name == "profile" }.configureEach {
        kotlin.directories.add("src/nonDebug/kotlin")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "org.vehicoule.flutter"
        minSdk = 28
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk { abiFilters += "arm64-v8a" }
    }

    if (hasReleaseSigning) {
        signingConfigs {
            create("release") {
                storeFile = file(releaseKeystorePath!!)
                storePassword = releaseKeystorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
            // Unsigned when no signing inputs are present: local dev and PR CI
            // release APK builds keep passing with zero secrets.
        }
    }
}

dependencies {
    testImplementation(libs.junit)
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:${libs.kotlinx.coroutines.android.get().version}")
    implementation(project(":playback"))
    implementation(libs.androidx.lifecycle.runtime.ktx)
}

kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}

flutter {
    source = "../.."
}
