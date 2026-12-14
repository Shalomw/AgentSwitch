// The logic of the phone app with no Android in it (the iPhone's AgentSwitchKit, in Kotlin): pairing links, the pinned
// connection, the Mac's API and its models, what the lists and records show. `./gradlew :kit:test` runs on the Mac.
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    api(libs.kotlinx.coroutines.core)
    api(libs.kotlinx.serialization.json)
    api(libs.okhttp)

    testImplementation(kotlin("test"))
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.tls)
    testImplementation(libs.okhttp.mockwebserver)
}

tasks.test {
    useJUnitPlatform()
    // OpenSourceLicensesTests reads the app's list of licenses (Settings › About › 开源许可).
    inputs.dir(rootProject.file("app/src/main/assets/licenses")).withPathSensitivity(PathSensitivity.RELATIVE).withPropertyName("licenses")
}
