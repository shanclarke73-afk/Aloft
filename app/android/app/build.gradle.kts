import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The upload key for Google Play. android/key.properties and the key file it points to are
// never committed (see android/.gitignore and docs/android-signing.md). Without that file a
// release build is signed with the debug key, which installs on a phone over USB but which
// Google Play rejects.
val keyProperties = Properties()
val keyPropertiesFile = rootProject.file("key.properties")
val hasUploadKey = keyPropertiesFile.exists()
if (hasUploadKey) {
    keyPropertiesFile.inputStream().use { keyProperties.load(it) }
}

// "Aloft Beta": a separate Android app for trying test builds next to the store app, with its
// own data. Built by `fastlane android beta_app`, which passes -P aloftBeta=true. Purchases
// don't work in it (RevenueCat and Play billing are set up for the store app only).
val isBeta = (project.findProperty("aloftBeta") as String?) == "true"

android {
    namespace = "com.shannonsonlinebookkeeping.aloft"
    compileSdk = 37 // flutter_local_notifications and androidx.core need 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Needed by flutter_local_notifications for scheduled reminders.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.shannonsonlinebookkeeping.aloft" + if (isBeta) ".beta" else ""
        manifestPlaceholders["appLabel"] = if (isBeta) "Aloft Beta" else "Aloft"
        manifestPlaceholders["appIcon"] = if (isBeta) "@mipmap/ic_launcher_beta" else "@mipmap/ic_launcher"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasUploadKey) {
            create("release") {
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (hasUploadKey) "release" else "debug")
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // AppCompat themes are used by the launch styles and the biometric prompt (local_auth).
    implementation("androidx.appcompat:appcompat:1.7.0")
    // Reads vial labels on the phone. The model is bundled (about 4 MB), so scanning works
    // offline and nothing is downloaded from Google Play services.
    implementation("com.google.mlkit:text-recognition:16.0.1")
}
