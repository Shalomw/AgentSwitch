import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// The release key, where there is one (README, "Signing"): `keystore.properties` beside `settings.gradle.kts` — never
// checked in — or the same four values from the environment (a release job). Without either a release build is signed
// with the debug key of the machine, so that anyone can still build one.
val releaseKey: Map<String, String>? = run {
    val env = mapOf(
        "storeFile" to "AGENTSWITCH_ANDROID_KEYSTORE", "storePassword" to "AGENTSWITCH_ANDROID_KEYSTORE_PASSWORD",
        "keyAlias" to "AGENTSWITCH_ANDROID_KEY_ALIAS", "keyPassword" to "AGENTSWITCH_ANDROID_KEY_PASSWORD",
    )
    val file = rootProject.file("keystore.properties")
    val saved = if (file.isFile) Properties().apply { file.inputStream().use { load(it) } } else null
    val values = env.mapValues { (name, variable) -> (saved?.getProperty(name) ?: System.getenv(variable))?.trim().orEmpty() }
    if (values.values.all { it.isNotEmpty() }) values else null
}

android {
    namespace = "com.agentswitch.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.agentswitch.android"
        minSdk = 29
        targetSdk = 36
        versionCode = 25
        versionName = "1.5.12"
        // The libraries that carry machine code (the terminal emulator) for the phones there are —
        // 64-bit ARM — and for an emulator on an Intel machine; the 32-bit ones would only make the package larger.
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    signingConfigs {
        releaseKey?.let { key ->
            create("release") {
                storeFile = rootProject.file(key.getValue("storeFile"))
                storePassword = key.getValue("storePassword")
                keyAlias = key.getValue("keyAlias")
                keyPassword = key.getValue("keyPassword")
            }
        }
    }

    // Termux's own native library opens a local shell, which this app never does (a terminal here is the Mac's, its
    // screen alone is drawn): left out. It is also the one library built for 4 KB pages, which Android 15 and later
    // warn about and a phone with 16 KB pages cannot load.
    packaging {
        jniLibs { excludes += "**/libtermux.so" }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        unitTests.all { it.useJUnitPlatform() }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
    }
}

dependencies {
    implementation(project(":kit"))
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.process)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.ui.tooling.preview)
    debugImplementation(libs.androidx.compose.ui.tooling)
    // A terminal's screen (docs/terminal-v0.md §0: not a terminal core of our own): Termux's emulator and renderer.
    implementation(libs.termux.terminal.view)
    // The QR scanner of the pairing flow: the camera through CameraX, the code read by ZXing (no Google Play services).
    implementation(libs.androidx.camera.core)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    implementation(libs.zxing.core)
    // The home screen's Channels widget (docs/app-v0.md §6) and its refresh while the app is away.
    implementation(libs.androidx.glance.appwidget)
    implementation(libs.androidx.work.runtime)

    testImplementation(kotlin("test-junit5"))
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")
}

// Settings › About › 开源许可 (OpenSourceLicenses.kt) lists every library a release carries, by its license, from
// `assets/licenses/libraries.txt`. That list is checked against what the release build actually resolves — what `kit`
// and `app` bring in, every library they bring in in turn, platforms (BOMs, which carry nothing) left out — so a
// library added, removed or moved to another version fails the release build until the list says so.
abstract class CheckOpenSourceLicenses : DefaultTask() {
    @get:Input abstract val shipped: SetProperty<String>
    @get:InputFile @get:PathSensitive(PathSensitivity.RELATIVE) abstract val listed: RegularFileProperty
    @get:OutputFile abstract val stamp: RegularFileProperty

    @TaskAction
    fun check() {
        val lines = listed.get().asFile.readLines().map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }
        val listedCoordinates = lines.map { it.split('\t').first() }.toSet()
        val missing = shipped.get() - listedCoordinates
        val extra = listedCoordinates - shipped.get()
        if (missing.isNotEmpty() || extra.isNotEmpty()) throw GradleException(
            "assets/licenses/libraries.txt is not what a release carries (Settings › About › 开源许可):\n" +
                missing.sorted().joinToString("") { "  not listed: $it\n" } +
                extra.sorted().joinToString("") { "  not carried: $it\n" },
        )
        stamp.get().asFile.writeText(listedCoordinates.sorted().joinToString("\n"))
    }
}

val checkOpenSourceLicenses = tasks.register<CheckOpenSourceLicenses>("checkOpenSourceLicenses") {
    listed.set(layout.projectDirectory.file("src/main/assets/licenses/libraries.txt"))
    stamp.set(layout.buildDirectory.file("licenses/checked.txt"))
    shipped.set(
        configurations.named("releaseRuntimeClasspath").flatMap { it.incoming.resolutionResult.rootComponent }.map { root ->
            val seen = mutableSetOf<ResolvedComponentResult>()
            val queue = ArrayDeque(listOf(root))
            while (queue.isNotEmpty()) {
                val component = queue.removeFirst()
                if (!seen.add(component)) continue
                component.dependencies.filterIsInstance<ResolvedDependencyResult>().forEach { queue.add(it.selected) }
            }
            seen.mapNotNull { component ->
                val id = component.id as? ModuleComponentIdentifier ?: return@mapNotNull null
                val platform = component.variants.isNotEmpty() && component.variants.all { variant ->
                    variant.attributes.keySet().any { key ->
                        key.name == Category.CATEGORY_ATTRIBUTE.name && variant.attributes.getAttribute(key).toString().let { it == Category.REGULAR_PLATFORM || it == Category.ENFORCED_PLATFORM }
                    }
                }
                if (platform) null else "${id.group}:${id.module}:${id.version}"
            }.toSet()
        },
    )
}
tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(checkOpenSourceLicenses) }
tasks.named("check") { dependsOn(checkOpenSourceLicenses) }
