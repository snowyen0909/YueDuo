allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
    // The Dart FFI packages carry a different libonnxruntime.so than the OCR
    // plugin. Android uses the statically linked Sherpa JNI package instead.
    if (name.startsWith("sherpa_onnx_android_")) {
        pluginManager.withPlugin("com.android.library") {
            extensions.configure<com.android.build.api.dsl.LibraryExtension> {
                sourceSets.getByName("main").jniLibs.setSrcDirs(emptyList<String>())
            }
        }
    }
}

// file_picker 11 assumes built-in Kotlin on AGP 9, but Flutter's compatibility
// mode disables it for all plugins. Compile its Kotlin sources explicitly.
project(":file_picker") {
    pluginManager.withPlugin("com.android.library") {
        pluginManager.apply("org.jetbrains.kotlin.android")
    }
    tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
        compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

// flutter_js 0.8.7 targets Kotlin 1.8 while AGP 9 compiles its Java sources for JVM 11.
project(":flutter_js") {
    tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinCompile>().configureEach {
        compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11)
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
