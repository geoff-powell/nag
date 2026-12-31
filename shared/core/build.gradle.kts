plugins {
    kotlin("multiplatform")
    kotlin("plugin.serialization")
    id("com.android.kotlin.multiplatform.library")
}

// Included builds substitute this module for the com.greenmiststudios.nag:core dependency.
group = "com.greenmiststudios.nag"

kotlin {
    jvm()
    android {
        namespace = "com.greenmiststudios.nag.core"
        compileSdk = 36
        minSdk = 26
    }
    sourceSets {
        commonMain.dependencies {
            api("org.jetbrains.kotlinx:kotlinx-datetime:0.7.1")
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
