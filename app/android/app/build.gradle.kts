// 文件名：build.gradle.kts。功能：定义安卓版本与签名。用途：凭据只在发布时从环境加载。
plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

// 许可与仓库原文共用，构建时再加入APK，避免维护第二份容易过期的副本。
val bundleLegal by tasks.registering(Copy::class) {
    from(rootProject.file("../..")) { include("LICENSE", "THIRD_PARTY_NOTICES.md", "THIRD_PARTY_LICENSES.txt") }
    into(layout.buildDirectory.dir("generated/legal"))
}

// 扫码在本地完成，依赖系统相机授权。
dependencies {
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    implementation("com.google.zxing:core:3.5.3")
}

android {
    ndkVersion = flutter.ndkVersion
    sourceSets.getByName("main").assets.srcDir(layout.buildDirectory.dir("generated/legal").get().asFile)

    namespace = "io.github.sq8161.diylisten"
    compileSdk = flutter.compileSdkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.sq8161.diylisten"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("production") {
            storeFile = System.getenv("DIYLISTEN_STORE")?.let { file(it) }
            storePassword = System.getenv("DIYLISTEN_PASSWORD")
            keyAlias = "diylisten"
            keyPassword = storePassword
        }
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("production")
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

tasks.named("preBuild") { dependsOn(bundleLegal) }

flutter {
    source = "../.."
}
