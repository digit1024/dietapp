import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Upload key for Google Play: android/key.properties, gitignored, never committed.
// Template: android/key.properties.example. A present but incomplete file fails
// the build here instead of silently producing a debug-signed release.
val keyPropertiesFile = rootProject.file("key.properties")
val uploadKey: Map<String, String>? =
    if (keyPropertiesFile.exists()) {
        val properties = Properties()
        keyPropertiesFile.inputStream().use { properties.load(it) }
        listOf("storeFile", "storePassword", "keyAlias", "keyPassword").associateWith { name ->
            properties.getProperty(name)?.takeIf { it.isNotBlank() }
                ?: throw GradleException("android/key.properties: '$name' is missing or empty")
        }
    } else {
        null
    }

android {
    // The Kotlin package. Deliberately different from applicationId below.
    namespace = "com.dietapp.dietapp_mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // The permanent Google Play identity: it cannot change after the first upload.
        // Keep in sync with AppConfig.androidApplicationId (lib/config.dart).
        applicationId = "io.github.digit1024.dietapp"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        uploadKey?.let { key ->
            create("upload") {
                // Absolute, or relative to app/android/.
                storeFile = rootProject.file(key.getValue("storeFile"))
                storePassword = key.getValue("storePassword")
                keyAlias = key.getValue("keyAlias")
                keyPassword = key.getValue("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // Without key.properties the debug key keeps `flutter run --release`
            // working. Google Play rejects it; scripts/build_play.sh refuses it.
            signingConfig = signingConfigs.getByName(if (uploadKey != null) "upload" else "debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
