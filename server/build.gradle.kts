plugins {
    kotlin("jvm") version "2.4.21"
    application
}

dependencies {
    implementation("com.greenmiststudios.nag:core")
    testImplementation(kotlin("test"))
}

application {
    mainClass = "com.greenmiststudios.nag.server.MainKt"
}

tasks.test {
    useJUnitPlatform()
}
