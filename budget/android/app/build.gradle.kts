import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.tasks.testing.logging.TestExceptionFormat

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing reads android/key.properties (git-ignored): storeFile, storePassword, keyAlias,
// keyPassword. Without it, release builds are signed with the debug key so `flutter run --release`
// still works locally.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

android {
    namespace = "me.cvjd.cashcaval"
    compileSdk = 37
    ndkVersion = "30.0.16248370"

    compileOptions {
        // flutter_local_notifications needs core library desugaring.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "me.cvjd.cashcaval"
        minSdk = flutter.minSdkVersion
        targetSdk = 37
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // `flutter build apk --target-platform` builds Dart and Flutter for the named processor types
        // only, but Flutter still packages the libraries that plugins ship for all of its own types.
        // This packages plugin libraries for the named types only. An APK split per ABI has its own
        // filter, and Gradle refuses both at once.
        val targetPlatforms = (project.findProperty("target-platform") as String?)?.split(",")
        if (targetPlatforms != null && project.findProperty("split-per-abi") != "true") {
            val abis = mapOf(
                "android-arm" to "armeabi-v7a",
                "android-arm64" to "arm64-v8a",
                "android-x64" to "x86_64",
            )
            ndk {
                abiFilters.clear()
                abiFilters += targetPlatforms.map { abis.getValue(it) }
            }
        }
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    // The calls between the app's process and that of the scan's service (src/main/aidl).
    buildFeatures {
        aidl = true
    }

    // The unit tests run on the computer, where Android's own classes do nothing.
    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    buildTypes {
        release {
            signingConfig =
                if (keystorePropertiesFile.exists()) signingConfigs.getByName("release")
                else signingConfigs.getByName("debug")
        }
    }

    lint {
        disable += setOf("InvalidPackage", "Instantiatable")
        checkReleaseBuilds = false
        abortOnError = false
    }
}

// Prints why a test failed. The reports that Gradle writes stay on the machine that ran it.
tasks.withType<Test>().configureEach {
    testLogging.exceptionFormat = TestExceptionFormat.FULL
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    // DrivePicker.kt opens Google's file picker through the authorization client.
    implementation("com.google.android.gms:play-services-auth:22.0.0")
    // CashcavalBackgroundWorker.kt runs Dart while Cashcaval is closed.
    implementation("androidx.work:work-runtime-ktx:2.12.0")
    testImplementation("junit:junit:4.13.2")
    // Android has these classes built in, and its stand-ins for unit tests are empty.
    testImplementation("org.json:json:20250517")
}
