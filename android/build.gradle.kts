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
}

// Ensure older third-party plugins (e.g. file_picker) compile against at least
// Android API 36 to match flutter_plugin_android_lifecycle on Flutter 3.50+.
subprojects {
    if (project.name == "file_picker") {
        val applyCompileSdk = {
            project.extensions.findByName("android")?.let { ext ->
                val setter = ext.javaClass.methods.firstOrNull {
                    (it.name == "setCompileSdk" || it.name == "setCompileSdkVersion") &&
                        it.parameterCount == 1 &&
                        (it.parameterTypes[0] == Int::class.javaPrimitiveType ||
                            it.parameterTypes[0] == Integer::class.java)
                }
                setter?.invoke(ext, 36)
                println("CupidChat: aligned :file_picker compileSdk -> 36 (setter=${setter?.name})")
            }
        }
        if (project.state.executed) {
            applyCompileSdk()
        } else {
            project.afterEvaluate { applyCompileSdk() }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
