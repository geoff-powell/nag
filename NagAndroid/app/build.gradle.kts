plugins {
    id("com.android.application")
    kotlin("plugin.compose")
    id("org.jetbrains.compose")
    id("app.cash.paparazzi")
}
val sharedConfig = providers.fileContents(rootProject.layout.projectDirectory.file("../Config/Base.xcconfig")).asText
fun xcconfigValue(key: String, pattern: String) = sharedConfig.map { config ->
    val assignment = Regex("""$key\s*=\s*($pattern)""")
    config.lineSequence().firstNotNullOfOrNull { assignment.matchEntire(it.trim())?.groupValues?.get(1) }
        ?: error("Missing $key in Config/Base.xcconfig")
}
val marketingVersion = xcconfigValue("MARKETING_VERSION", """[0-9]+(?:\.[0-9]+){1,2}""")
// Same build number as the Apple apps: NAG_BUILD_NUMBER when set (Deploy sets it for every platform),
// otherwise CURRENT_PROJECT_VERSION from Config/Base.xcconfig.
val buildNumber = providers.environmentVariable("NAG_BUILD_NUMBER")
    .orElse(xcconfigValue("CURRENT_PROJECT_VERSION", "[0-9]+"))
    .map {
        val code = it.toIntOrNull()
        require(code != null && code in 1..2_100_000_000) { "NAG_BUILD_NUMBER must be between 1 and 2100000000" }
        code
    }
// Play upload key. Release builds stay unsigned when NAG_UPLOAD_KEYSTORE isn't set.
val uploadKeystore = providers.environmentVariable("NAG_UPLOAD_KEYSTORE").orNull

android {
    namespace = "com.greenmiststudios.nag"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.greenmiststudios.nag"
        minSdk = 26
        targetSdk = 36
        versionCode = buildNumber.get()
        versionName = marketingVersion.get()
    }
    if (uploadKeystore != null) {
        signingConfigs {
            create("upload") {
                storeFile = file(uploadKeystore)
                storePassword = providers.environmentVariable("NAG_UPLOAD_KEYSTORE_PASSWORD").get()
                keyAlias = providers.environmentVariable("NAG_UPLOAD_KEY_ALIAS").get()
                keyPassword = providers.environmentVariable("NAG_UPLOAD_KEY_PASSWORD").get()
            }
        }
        buildTypes {
            getByName("release") {
                signingConfig = signingConfigs.getByName("upload")
            }
        }
    }
}
dependencies {
    implementation("com.greenmiststudios.nag:core")
    implementation("org.jetbrains.compose.material3:material3:1.9.0")
    implementation("org.jetbrains.compose.material3:material3-adaptive-navigation-suite:1.9.0")
    implementation("org.jetbrains.compose.material:material-icons-core:1.7.3")
    implementation("androidx.activity:activity-compose:1.12.4")
    implementation("androidx.glance:glance-appwidget:1.1.1")
    testImplementation("junit:junit:4.13.2")
}
