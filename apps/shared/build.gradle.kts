import com.android.build.api.dsl.KotlinMultiplatformAndroidLibraryExtension
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.compose.multiplatform)
}

// Isolate outputs under each consuming root build so Android and Desktop never share a build dir.
layout.buildDirectory.set(rootProject.layout.buildDirectory.dir("shared"))

val enableAndroidTarget = rootProject.name == "vehicoule-android"
if (enableAndroidTarget) {
    apply(plugin = libs.plugins.android.kotlin.multiplatform.library.get().pluginId)
}

kotlin {
    if (enableAndroidTarget) {
        extensions.configure<KotlinMultiplatformAndroidLibraryExtension>("android") {
            namespace = "org.vehicoule.shared"
            buildToolsVersion = "37.0.0"
            compileSdk {
                version = release(37) {
                    minorApiLevel = 1
                }
            }
            minSdk = 28
            androidResources.enable = true
            withHostTest {}
        }
    }

    jvm("desktop") {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
    }

    sourceSets {
        commonMain.dependencies {
            implementation(libs.compose.multiplatform.runtime)
            implementation(libs.compose.multiplatform.foundation)
            api(libs.compose.multiplatform.ui)
            implementation(libs.compose.multiplatform.backhandler)

            api(libs.compose.multiplatform.material3)
            implementation(libs.compose.multiplatform.components.resources)
        }

        commonTest.dependencies {
            implementation(kotlin("test"))
        }

        named("desktopTest") {
            dependencies { implementation(libs.compose.multiplatform.ui.test) }
        }
    }
}

compose.resources {
    publicResClass = false
    packageOfResClass = "org.vehicoule.shared.resources"
    generateResClass = always
}
