plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.kotlin.android) apply false
    alias(libs.plugins.kotlin.compose) apply false
    alias(libs.plugins.kotlin.serialization) apply false
}

// Optional: put build outputs outside the checkout with -PwmuxBuildRoot=/some/dir (useful when the
// checkout is on an exFAT volume, where macOS writes AppleDouble "._*" files next to everything
// Gradle writes and breaks its directory scans). Without it the standard build/ directories are used.
val wmuxBuildRoot: String? = findProperty("wmuxBuildRoot") as String?
if (wmuxBuildRoot != null) {
    allprojects {
        layout.buildDirectory.set(file("$wmuxBuildRoot/${project.path.replace(':', '_').ifEmpty { "_root" }}"))
    }
}
