plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

val rustJniLibs = layout.buildDirectory.dir("rust/jniLibs")
val buildRustFfi = tasks.register<Exec>("buildRustFfi") {
    // Let Cargo track the workspace and sibling crate inputs on every assembly.
    commandLine("bash", rootProject.file("build-rust-ffi.sh"), "build", rustJniLibs.get().asFile)
}

tasks.named("preBuild") {
    dependsOn(buildRustFfi)
}

android {
    namespace = "org.vehicoule"
    buildToolsVersion = "37.0.0"
    ndkVersion = "30.0.16248370"

    sourceSets.getByName("main").apply {
        kotlin.directories.add(rootProject.file("../shared/src/hostMain/kotlin").absolutePath)
        jniLibs.directories.apply {
            clear()
            add(rustJniLibs.get().asFile.absolutePath)
        }
    }

    sourceSets.getByName("test").kotlin.directories.add(rootProject.file("../shared/src/hostTest/kotlin").absolutePath)

    compileSdk {
        version = release(37) {
            minorApiLevel = 1
        }
    }

    defaultConfig {
        applicationId = "org.vehicoule"
        minSdk = 28
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        targetSdk = 37
        versionCode = 1
        versionName = "0.1.0"

        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    implementation(project(":shared"))
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.media3.datasource)
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.androidx.media3.session)
    implementation("${libs.jna.aar.get()}@aar")

    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test)
    androidTestImplementation(libs.androidx.test.runner)
    testImplementation(libs.junit)
    testImplementation(libs.mockito.core)
    testImplementation(libs.jna.jvm)
}
