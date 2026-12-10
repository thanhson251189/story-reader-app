import java.io.File
import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "dev.storyreader.story_reader"
    // androidx.core 1.19 (theo WorkManager/notifications) đòi compileSdk 37.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications cần desugaring cho java.time trên máy cũ.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.storyreader.story_reader"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // WorkManager (kiểm chương mới nền) đòi API 23.
        minSdk = maxOf(flutter.minSdkVersion, 23)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String?
            keyPassword = keystoreProperties["keyPassword"] as String?
            storeFile = (keystoreProperties["storeFile"] as String?)?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String?
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    packaging {
        jniLibs {
            // Nén .so trong APK (libonnxruntime.so, libflutter.so, libapp.so) để giảm mạnh dung lượng tải về.
            useLegacyPackaging = true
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
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.31.1")
}

// Tự động biên dịch Rust story_core (.so) trước khi Android đóng gói jniLibs,
// đảm bảo `flutter run` hoặc `flutter build apk` trực tiếp luôn dùng bản Rust mới nhất.
val rustDir = rootProject.file("../rust")
val jniLibsDir = file("src/main/jniLibs")
val buildRustAndroidLibs by tasks.registering(Exec::class) {
    group = "build"
    description = "Compile Rust story_core shared libraries for Android via cargo-ndk"
    workingDir = rustDir

    val isRelease = gradle.startParameter.taskNames.any {
        it.contains("Release", ignoreCase = true)
    }
    inputs.property("isRelease", isRelease)
    inputs.files(fileTree(rustDir.resolve("src")), rustDir.resolve("Cargo.toml"), rustDir.resolve("Cargo.lock"))
    outputs.dir(jniLibsDir)

    val cargoArgs = mutableListOf(
        "cargo", "ndk",
        "-t", "arm64-v8a",
        "-t", "armeabi-v7a",
        "-t", "x86_64",
        "-o", jniLibsDir.absolutePath,
        "build",
    )
    if (isRelease) {
        cargoArgs.add("--release")
    }
    commandLine(cargoArgs)

    val ndkDir = android.ndkDirectory
    if (ndkDir.exists()) {
        environment("ANDROID_NDK_HOME", ndkDir.absolutePath)
    }
    if (System.getenv("CARGO_TARGET_DIR").isNullOrBlank()) {
        // Tránh lỗi build script của dart-sys khi đường dẫn repo chứa khoảng trắng,
        // đồng thời không hardcode ổ D: để chạy được trên mọi máy / CI.
        val defaultTarget = File(System.getProperty("java.io.tmpdir"), "rust_target_story")
        val safeTarget = if (defaultTarget.absolutePath.contains(" ")) {
            File(rootProject.projectDir.toPath().root.toFile(), "rust_target_story")
        } else {
            defaultTarget
        }
        environment("CARGO_TARGET_DIR", safeTarget.absolutePath)
    }
}

tasks.matching { it.name.startsWith("merge") && it.name.endsWith("JniLibFolders") }.configureEach {
    dependsOn(buildRustAndroidLibs)
}
