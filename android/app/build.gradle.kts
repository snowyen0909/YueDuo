import javax.inject.Inject
import org.gradle.process.ExecOperations

plugins {
  id("com.android.application")
  id("org.jetbrains.kotlin.android")
  id("org.jetbrains.kotlin.plugin.compose")
}

// 正式版的金鑰只從環境變數給，不放進版控；沒給就打包成測試版
val formalKey: String? = System.getenv("YD_KEYSTORE")

android {
  namespace = "com.yueduo.reader"
  compileSdk = 36

  defaultConfig {
    // 測試版另用一個編號，和正式版可以並存
    applicationId = if (formalKey != null) "com.yueduo.reader" else "com.yueduo.reader.test"
    minSdk = 26
    targetSdk = 36
    // 測試版填 1、2、3…；正式版清空
    val beta = "4"
    versionName = "2.4.1" + if (beta.isEmpty()) "" else "b$beta"
    versionCode = 24100 - if (beta.isEmpty()) 0 else 100 - beta.toInt()
    manifestPlaceholders["label"] = "閱多"
    ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64") }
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
    if (formalKey != null) create("formal") {
      storeFile = file(formalKey)
      storePassword = System.getenv("YD_KEYSTORE_PASSWORD")
      keyAlias = "yueduo"
      keyPassword = System.getenv("YD_KEYSTORE_PASSWORD")
    }
  }
  buildTypes {
    debug { signingConfig = signingConfigs["test"] }
    release {
      signingConfig = signingConfigs[if (formalKey != null) "formal" else "test"]
      isMinifyEnabled = true
      isShrinkResources = true
      proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
    }
  }
  // 簡繁字典、目錄規則、圖示字型和 iOS 版共用同一份
  sourceSets["androidTest"].assets.srcDirs("../../test/fixtures/aidoku")
  sourceSets["main"].assets.srcDirs("../../swift/Core/Resources", "../../swift/App/Resources")

  compileOptions {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
  }
  externalNativeBuild { cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.22.1" } }
  ndkVersion = "27.2.12479018"
  buildFeatures { compose = true; buildConfig = true }
  testOptions { unitTests.isReturnDefaultValues = true }
  // 原生元件壓縮起來，下載的檔案小很多
  packaging { jniLibs.useLegacyPackaging = true }
  packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
}
// 書源相容層和 iOS 版共用同一份：打包時從 Prelude.swift 取出引號裡的 JS
abstract class PreludeTask : DefaultTask() {
  @get:InputFile abstract val swift: RegularFileProperty
  @get:OutputDirectory abstract val out: DirectoryProperty
  @TaskAction fun run() {
    val t = swift.get().asFile.readText()
    val q = "#" + "\"".repeat(3)
    val e = "\"".repeat(3) + "#"
    out.get().file("prelude.js").asFile.writeText(t.substring(t.indexOf(q) + q.length, t.lastIndexOf(e)))
  }
}
val prelude = tasks.register<PreludeTask>("prelude") { swift.set(file("../../swift/Core/Prelude.swift")) }
androidComponents { onVariants { v -> v.sources.assets?.addGeneratedSourceDirectory(prelude, PreludeTask::out) } }

// 測試在電腦上跑，腳本引擎也要有一份電腦版
val hostJs = tasks.register<Exec>("hostJs") {
  val dir = layout.buildDirectory.dir("host").get().asFile
  val home = System.getProperty("java.home")
  inputs.files("src/main/cpp/bridge.c", "src/main/cpp/quickjs/quickjs-amalgam.c")
  outputs.file("$dir/libydjs.so")
  doFirst { dir.mkdirs() }
  commandLine("cc", "-shared", "-fPIC", "-O1", "-w", "-D_GNU_SOURCE", "-DCONFIG_VERSION=\"yd\"", "-I$home/include", "-I$home/include/linux", "src/main/cpp/bridge.c", "src/main/cpp/quickjs/quickjs-amalgam.c", "-lm", "-lpthread", "-o", "$dir/libydjs.so")
}

// 去廣告引擎與 Aidoku 執行器（Rust）：各種手機一份，電腦上跑測試也一份
abstract class RustTask : DefaultTask() {
  @get:Inject abstract val run: ExecOperations
  @get:Internal abstract val ndk: DirectoryProperty
  @get:Internal abstract val source: DirectoryProperty
  @get:InputFiles abstract val inputs2: ConfigurableFileCollection
  @get:Input abstract val phones: MapProperty<String, String>
  @get:OutputDirectory abstract val out: DirectoryProperty
  @TaskAction fun build() {
    val dir = source.get().asFile
    val home = File(System.getProperty("user.home"), ".cargo/bin/cargo").let { if (it.exists()) it.path else "cargo" }
    fun cargo(vararg a: String, env: Map<String, String> = emptyMap()) = run.exec { workingDir = dir; commandLine(listOf(home, "build", "--release", "--locked", *a)); environment(env) }
    if (phones.get().isEmpty()) {
      cargo()
      File(dir, "target/release/libydnative.so").copyTo(File(out.get().asFile, "libydnative.so"), true)
      return
    }
    val bin = ndk.get().asFile.resolve("toolchains/llvm/prebuilt/linux-x86_64/bin")
    for ((abi, target) in phones.get()) {
      val key = target.replace('-', '_')
      val cc = bin.resolve((if (target.startsWith("armv7")) "armv7a-linux-androideabi" else target) + "26-clang").path
      cargo("--target", target, env = mapOf("CARGO_TARGET_${key.uppercase()}_LINKER" to cc, "CC_$key" to cc, "AR_$key" to bin.resolve("llvm-ar").path, "CARGO_TARGET_${key.uppercase()}_RUSTFLAGS" to "-C link-arg=-Wl,-z,max-page-size=16384"))
      File(dir, "target/$target/release/libydnative.so").copyTo(File(out.get().asFile, "$abi/libydnative.so"), true)
    }
  }
}
val rust = tasks.register<RustTask>("rust") {
  ndk.set(androidComponents.sdkComponents.ndkDirectory)
  phones.set(mapOf("arm64-v8a" to "aarch64-linux-android", "armeabi-v7a" to "armv7-linux-androideabi", "x86_64" to "x86_64-linux-android"))
}
val hostRust = tasks.register<RustTask>("hostRust") { phones.set(emptyMap()); out.set(layout.buildDirectory.dir("hostRust")) }
tasks.withType<RustTask>().configureEach { source.set(file("../native")); inputs2.from(fileTree("../native") { include("src/**", "Cargo.*") }) }
// 這個元件一份 6 MB：發出去的只放 64 位元手機用的，其他的沒有漫畫翻譯
androidComponents { onVariants(selector().withBuildType("release")) { v -> v.packaging.jniLibs.excludes.addAll("lib/armeabi-v7a/libonnx*", "lib/x86_64/libonnx*") } }
androidComponents { onVariants { v -> v.sources.jniLibs?.addGeneratedSourceDirectory(rust, RustTask::out) } }

tasks.withType<Test>().configureEach {
  dependsOn(hostJs, hostRust, prelude)
  jvmArgs("-Djava.library.path=${layout.buildDirectory.dir("host").get().asFile}:${layout.buildDirectory.dir("hostRust").get().asFile}", "-Dprelude=${file("../../swift/Core/Prelude.swift")}")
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
  implementation("androidx.webkit:webkit:1.14.0")
  implementation("org.jsoup:jsoup:1.21.2")
  implementation("com.squareup.okhttp3:okhttp:4.12.0")
  implementation("androidx.media3:media3-exoplayer:1.8.0")
  implementation("androidx.media3:media3-exoplayer-hls:1.8.0")
  implementation("androidx.media3:media3-exoplayer-dash:1.8.0")
  implementation("androidx.media3:media3-datasource-okhttp:1.8.0")

  // 漫畫翻譯：找氣泡、認字
  implementation("com.microsoft.onnxruntime:onnxruntime-android:1.22.0")

  testImplementation("junit:junit:4.13.2")
  testImplementation("com.microsoft.onnxruntime:onnxruntime:1.22.0")
  testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
  androidTestImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
  androidTestImplementation("androidx.test:runner:1.7.0")
  androidTestImplementation("androidx.test.ext:junit:1.3.0")
  androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
