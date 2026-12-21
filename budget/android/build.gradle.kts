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
// flutter_avif_android ships its plugin class twice, in Java and in Kotlin, and builds only the Java one
// itself. The Kotlin plugin that the Flutter build applies to it would compile both, so its Kotlin
// compile leaves out the Kotlin copy and has nothing left to do. The plugin also compiles against
// Android 31, older than the AndroidX libraries it gets from Flutter allow, so it takes the app's
// compileSdk.
subprojects {
    if (name == "flutter_avif_android") {
        tasks.matching { it.name.startsWith("compile") && it.name.endsWith("Kotlin") }
            .configureEach { (this as PatternFilterable).exclude("**/FlutterAvifPlugin.kt") }
        afterEvaluate {
            val appCompileSdk = rootProject.project(":app").extensions.getByName("android")
                .withGroovyBuilder { getProperty("compileSdk") }
            extensions.getByName("android")
                .withGroovyBuilder { setProperty("compileSdk", appCompileSdk) }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
