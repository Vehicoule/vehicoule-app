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
        val androidHost = rootProject.file("../../android/app/src/main/java/org/vehicoule")
        val shared = rootProject.file("../../shared/src")
        kotlin.directories.addAll(listOf(
            androidHost.resolve("ffi").absolutePath,
            androidHost.resolve("playback").absolutePath,
            shared.resolve("hostMain/kotlin").absolutePath,
            shared.resolve("commonMain/kotlin/org/vehicoule/shared/player").absolutePath,
        ))
        jniLibs.directories.add(rustJniLibs.get().asFile.absolutePath)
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
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.media3.datasource)
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.androidx.media3.session)
    implementation("${libs.jna.aar.get()}@aar")
}

kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
}

flutter {
    source = "../.."
}
