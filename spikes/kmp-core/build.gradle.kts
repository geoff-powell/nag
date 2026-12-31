import org.jetbrains.kotlin.gradle.plugin.mpp.apple.XCFramework

plugins {
    kotlin("multiplatform") version "2.4.21"
    kotlin("plugin.serialization") version "2.4.21"
}

kotlin {
    jvm()

    // Swift: an XCFramework through the Objective-C export.
    val xcframework = XCFramework("NagRules")
    listOf(iosArm64(), iosSimulatorArm64(), macosArm64()).forEach { target ->
        target.binaries.framework {
            baseName = "NagRules"
            xcframework.add(this)
        }
    }

    // C#: a shared library with a C ABI, called through P/Invoke. macosArm64 is for local runs;
    // mingwX64 is the Windows DLL.
    listOf(macosArm64(), mingwX64()).forEach { target ->
        target.binaries.sharedLib { baseName = "nagrules" }
    }

    sourceSets {
        commonMain.dependencies {
            implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
        }
        commonTest.dependencies { implementation(kotlin("test")) }
    }
}

tasks.named<Test>("jvmTest") {
    inputs.dir(layout.projectDirectory.dir("../../fixtures/core-conformance"))
        .withPropertyName("conformanceFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
}
