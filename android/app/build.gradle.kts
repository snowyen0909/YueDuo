plugins {
  id("com.android.application")
  id("org.jetbrains.kotlin.android")
  id("org.jetbrains.kotlin.plugin.compose")
}

android {
  namespace = "com.yueduo.reader"
  compileSdk = 36

  defaultConfig {
    // 測試版另用一個編號，之後的正式版可以並存
    applicationId = "com.yueduo.reader.test"
    minSdk = 26
    targetSdk = 36
    versionCode = 1
    versionName = "0.1.0"
    testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
  }

  signingConfigs {
    // 只給測試版用：每次打包簽章一樣，才能直接覆蓋安裝。正式版不能用這把
    create("test") {
      storeFile = file("../test.keystore")
      storePassword = "yueduo-test"
      keyAlias = "test"
      keyPassword = "yueduo-test"
    }
  }
  buildTypes {
    debug { signingConfig = signingConfigs["test"] }
    release {
      signingConfig = signingConfigs["test"]
      isMinifyEnabled = true
      isShrinkResources = true
      proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
    }
  }
  // 簡繁字典、目錄規則、圖示字型和 iOS 版共用同一份
  sourceSets["main"].assets.srcDirs("../../swift/Core/Resources", "../../swift/App/Resources")
  androidResources { ignoreAssetsPattern = "!adblock_lite.txt:!splash1.jpg:!splash2.jpg" }

  compileOptions {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
  }
  buildFeatures { compose = true; buildConfig = true }
  testOptions { unitTests.isReturnDefaultValues = true }
  packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
}
kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
  implementation(platform("androidx.compose:compose-bom:2025.10.01"))
  implementation("androidx.compose.foundation:foundation")
  implementation("androidx.compose.ui:ui")
  implementation("androidx.activity:activity-compose:1.11.0")
  implementation("androidx.core:core-ktx:1.17.0")
  implementation("androidx.profileinstaller:profileinstaller:1.4.1")
  implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
  implementation("org.jsoup:jsoup:1.21.2")

  testImplementation("junit:junit:4.13.2")
  testImplementation("org.json:json:20250517")
  androidTestImplementation("androidx.test:runner:1.7.0")
  androidTestImplementation("androidx.test.ext:junit:1.3.0")
  androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
