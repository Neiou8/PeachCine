import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val localProps = Properties().apply {
    val localFile = rootProject.file("local.properties")
    if (localFile.isFile) localFile.inputStream().use(::load)
}

val signingFilePath = System.getenv("PEACHCINE_SIGNING_PROPERTIES")?.takeIf { it.isNotBlank() }
    ?: localProps.getProperty("peachcine.signingProperties")?.takeIf { it.isNotBlank() }

val signingFile = if (signingFilePath != null) {
    File(signingFilePath)
} else {
    rootProject.file("app.peachcine.android-signing.properties")
}

val signing = Properties().apply {
    if (signingFile.isFile) signingFile.inputStream().use(::load)
}

android {
    namespace = "app.peachcine.android"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.peachcine.android"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    if (signingFile.isFile) {
        signingConfigs.create("distribution") {
            val rawStore = signing.getProperty("storeFile").orEmpty()
            val storeCandidate = File(rawStore)
            storeFile = if (storeCandidate.isAbsolute) {
                storeCandidate
            } else {
                File(signingFile.parentFile, rawStore)
            }
            storePassword = signing.getProperty("storePassword")
            keyAlias = signing.getProperty("keyAlias")
            keyPassword = signing.getProperty("keyPassword")
        }
        buildTypes.getByName("release").signingConfig = signingConfigs.getByName("distribution")
    }
}

dependencies {
    implementation("androidx.appcompat:appcompat:1.7.1")
    val media3 = "1.9.3"
    implementation("androidx.media3:media3-exoplayer:$media3")
    implementation("androidx.media3:media3-exoplayer-hls:$media3")
    implementation("androidx.media3:media3-session:$media3")
    implementation("androidx.media3:media3-ui:$media3")
    implementation("androidx.media3:media3-datasource-okhttp:$media3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
