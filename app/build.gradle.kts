plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "io.github.wmuxandroid"
    compileSdk = 35

    defaultConfig {
        applicationId = "io.github.wmuxandroid"
        minSdk = 26
        targetSdk = 35
        versionCode = 2
        versionName = "0.1"
    }

    // Release signing: pass your own key with -PwmuxKeystore=/path/to/key.jks -PwmuxKeystorePassword=…
    // -PwmuxKeyAlias=… -PwmuxKeyPassword=… (or the same names in ~/.gradle/gradle.properties).
    // Without them the release APK is unsigned.
    val keystorePath = findProperty("wmuxKeystore") as String?
    if (keystorePath != null) {
        signingConfigs {
            create("release") {
                storeFile = file(keystorePath)
                storePassword = findProperty("wmuxKeystorePassword") as String?
                keyAlias = findProperty("wmuxKeyAlias") as String?
                keyPassword = findProperty("wmuxKeyPassword") as String?
            }
        }
    }
    buildTypes {
        release {
            if (keystorePath != null) signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    packaging {
        resources.excludes += setOf(
            "/META-INF/{AL2.0,LGPL2.1}",
            // jsch + bcprov both ship multi-release OSGi manifests; Android needs neither.
            "META-INF/versions/*/OSGI-INF/MANIFEST.MF",
        )
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

// The checkout sits on an exFAT volume where macOS writes AppleDouble "._Foo.kt" / "._strings.xml"
// files next to every file it touches. They are binary junk that breaks Kotlin compilation and
// resource merging, so delete them before every build (they are also .gitignored).
// Note: Gradle's default excludes hide `._*` from fileTree(), so walk the disk directly.
val cleanAppleDouble by tasks.registering {
    description = "Deletes macOS AppleDouble ._* files under app/src"
    val srcDir = layout.projectDirectory.dir("src").asFile
    doLast {
        srcDir.walkTopDown()
            .filter { it.isFile && it.name.startsWith("._") }
            .forEach { it.delete() }
    }
}
tasks.named("preBuild") { dependsOn(cleanAppleDouble) }

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.appcompat)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material3.window.size)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.process)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.webkit)
    implementation(libs.androidx.security.crypto)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.okhttp)
    implementation(libs.okhttp.sse)
    implementation(libs.zxing.android.embedded)
    // Drag-to-reorder in the Fleet LazyColumn (Calvin-LL/Reorderable, Apache-2.0).
    implementation(libs.reorderable)
    // SSH transport (package .ssh): JSch fork with ed25519/curve25519 via BouncyCastle lightweight API.
    implementation(libs.jsch)
    implementation(libs.bouncycastle.bcprov)
    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver)
    // In-process SSH server for the .ssh end-to-end tests (JVM only, never packaged).
    testImplementation(libs.sshd.core)
    testRuntimeOnly(libs.slf4j.nop)
}
