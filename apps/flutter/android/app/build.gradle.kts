plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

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
