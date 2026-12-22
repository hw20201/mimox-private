import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: android/key.properties (kept out of git) points at the
// keystore. Without it the release build falls back to the debug key, so a
// local `flutter build apk --release` still works.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

// jniLibs carries a prebuilt core for every ABI we ever build for, and
// Flutter's --target-platform does not filter them: an arm64 APK would
// otherwise ship the x86_64 libconcord.so as well (tens of megabytes).
// Keep only the ABIs this build targets.
val targetPlatforms = (project.findProperty("target-platform") as String?)
    ?.split(",")?.map { it.trim() }?.filter { it.isNotEmpty() }
val abiByPlatform = mapOf(
    "android-arm64" to "arm64-v8a",
    "android-arm" to "armeabi-v7a",
    "android-x64" to "x86_64",
    "android-x86" to "x86",
)
val abis = targetPlatforms?.mapNotNull { abiByPlatform[it] }?.distinct()

android {
    namespace = "io.github.hw20201.acra"
    compileSdk = flutter.compileSdkVersion
    // Pinned to the NDK core/build_android.ps1 builds the Go core with.
    ndkVersion = "27.0.12077973"

    // SPEC §6.4: libxray.so is an executable the core starts from
    // nativeLibraryDir, so native libraries must be extracted on install.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            if (!abis.isNullOrEmpty()) {
                val everyAbi = setOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
                excludes += everyAbi.minus(abis.toSet()).map { "lib/$it/**" }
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

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // The Acra application ID is a deliberate new install identity; it
        // does not migrate MimoX private app data or installation state.
        applicationId = "io.github.hw20201.acra"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26 // SPEC §11: Android 8.0
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        externalNativeBuild {
            cmake {
                arguments += "-DANDROID_STL=c++_shared"
            }
        }
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    // JNI shim to libconcord.so (src/main/cpp/concord_host.c). The Rust core
    // itself is a prebuilt library in jniLibs/<abi>/libconcord.so, dlopen()ed at
    // runtime, so the app still builds when it is absent.
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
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
    // FileProvider for in-app updates (the downloaded APK goes to the installer).
    implementation("androidx.core:core:1.13.1")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.14.1")
}
