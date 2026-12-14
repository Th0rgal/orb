import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

// Build stamp for the version-skew notice (docs/specs/version-skew.md): commit, commit time
// and, unless the clone is shallow (a shallow count is wrong), commit count. CI may pass
// ORB_BUILD_SHA / ORB_BUILD_TIME / ORB_BUILD_COMMITS; empty means unknown (no notice).
fun gitOut(vararg args: String): String = runCatching {
    providers.exec {
        commandLine("git", *args)
        isIgnoreExitValue = true
    }.standardOutput.asText.get().trim()
}.getOrDefault("")
fun stampEnv(name: String): String? = System.getenv(name)?.trim()?.takeIf { it.isNotEmpty() }
val orbBuildSha = stampEnv("ORB_BUILD_SHA") ?: gitOut("rev-parse", "HEAD")
val orbBuildTime = stampEnv("ORB_BUILD_TIME") ?: gitOut("show", "-s", "--format=%ct", "HEAD")
val orbBuildCommits = stampEnv("ORB_BUILD_COMMITS")
    ?: if (gitOut("rev-parse", "--is-shallow-repository") == "false") gitOut("rev-list", "--count", "HEAD") else ""

// Resolve the SDK once through Gradle and its CI cache. Otherwise each isolated
// Robolectric JVM may fetch from Maven Central during test execution (HTTP 429).
// Keep this coordinate aligned with Robolectric 4.16 and @Config(sdk = [35]).
val robolectricSdk = configurations.create("robolectricSdk") {
    isCanBeConsumed = false
    isTransitive = false
}
val robolectricSdkDirectory = layout.buildDirectory.dir("robolectric-sdk")
val stageRobolectricSdk by tasks.registering(Sync::class) {
    from(robolectricSdk)
    into(robolectricSdkDirectory)
}

android {
    namespace = "sh.sandboxed.dashboard"
    compileSdk = 36

    defaultConfig {
        applicationId = "md.thomas.orb"
        minSdk = 33
        targetSdk = 36
        // AndroidX ships 32-bit libraries too. Only advertise ABIs that can load OrbKernel.
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
        // Single source: android_dashboard/gradle.properties. CI may override
        // the code with -PorbVersionCode=<n> or ORB_VERSION_CODE=<n>.
        versionCode = (providers.gradleProperty("orbVersionCode").orNull
            ?: System.getenv("ORB_VERSION_CODE")?.takeIf { it.isNotBlank() }
            ?: error("orbVersionCode missing from gradle.properties")).toInt()
        versionName = providers.gradleProperty("orbVersionName").get()
        manifestPlaceholders["orbAppLabel"] = "@string/app_name"
        buildConfigField("String", "ORB_BUILD_SHA", "\"${orbBuildSha.filter { it.isLetterOrDigit() }}\"")
        buildConfigField("String", "ORB_BUILD_TIME", "\"${orbBuildTime.filter { it.isDigit() }}\"")
        buildConfigField("String", "ORB_BUILD_COMMITS", "\"${orbBuildCommits.filter { it.isDigit() }}\"")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        vectorDrawables { useSupportLibrary = true }
    }

    signingConfigs {
        getByName("debug") {
            // Shared deterministic dev-only keystore so `adb install -r` updates
            // md.thomas.orb.preview in place across machines/CI without wiping
            // AndroidKeyStore (TokenCrypto) credentials or Magisk root grants.
            val sharedDebugKs = rootProject.file("debug.keystore")
            if (sharedDebugKs.exists()) {
                storeFile = sharedDebugKs
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
            }
        }
        create("release") {
            val ksPath = System.getenv("RELEASE_KEYSTORE")
            if (ksPath != null) {
                storeFile = file(ksPath)
                storePassword = System.getenv("RELEASE_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("RELEASE_KEY_ALIAS")
                keyPassword = System.getenv("RELEASE_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (System.getenv("RELEASE_KEYSTORE") != null) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
        debug {
            // Debug builds always install side by side with the release app
            // (md.thomas.orb) so a dev APK never overwrites the
            // user's real install or its data.
            applicationIdSuffix = ".preview"
            versionNameSuffix = "-dev"
            manifestPlaceholders["orbAppLabel"] = "Orb (dev)"
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
    }
    testOptions {
        // Robolectric-backed Compose tests (OrbSafeDrawingRootTest) need resources.
        unitTests.isIncludeAndroidResources = true
        unitTests.all {
            it.dependsOn(stageRobolectricSdk)
            it.inputs.files(robolectricSdk).withPathSensitivity(PathSensitivity.NAME_ONLY)
            it.systemProperty("robolectric.dependency.dir", robolectricSdkDirectory.get().asFile.relativeTo(it.workingDir).path)
            it.systemProperty("robolectric.offline", "true")
            // Tests read the cross-platform tables in shared/orb-spec straight from the repo.
            it.systemProperty("orb.spec.dir", rootProject.file("../shared/orb-spec").absolutePath)
            // The test resource is x86-64. The packaged freestanding ARM64
            // kernel also runs under Linux ARM64 without an Android runtime.
            val armLinux = System.getProperty("os.name") == "Linux" &&
                System.getProperty("os.arch") in setOf("aarch64", "arm64")
            val jni = if (armLinux) "src/main/jniLibs/arm64-v8a" else "src/test/resources/jni"
            it.inputs.file(file("$jni/liborb_kernel.so")).withPathSensitivity(PathSensitivity.RELATIVE)
            it.systemProperty("java.library.path", file(jni).relativeTo(it.workingDir).path)
            // A JVM loads liborb_kernel into one classloader only: a plain JUnit test
            // (OrbKernelTest) loading it first left Robolectric tests (OrbStreamCostTest,
            // own sandbox classloader) with "liborb_kernel JNI not loaded", depending on
            // test order. One JVM per test class keeps each load in its own classloader.
            it.forkEvery = 1
        }
    }
    lint {
        // Orb code is lint-error free; keep it that way (warnings stay warnings).
        abortOnError = true
        checkReleaseBuilds = false
        textReport = true
    }
}

kotlin {
    compilerOptions { jvmTarget.set(JvmTarget.JVM_17) }
}

dependencies {
    val composeBom = platform(libs.compose.bom)
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.fragment.ktx)
    implementation(libs.androidx.browser)
    implementation(libs.androidx.profileinstaller)

    implementation(libs.compose.ui)
    implementation(libs.compose.ui.graphics)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3)
    implementation(libs.compose.material.icons.extended)

    implementation(libs.okhttp)
    implementation(libs.okhttp.sse)

    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)

    debugImplementation(libs.compose.ui.tooling)
    debugImplementation(libs.compose.ui.test.manifest)

    testImplementation(libs.junit)
    testImplementation(composeBom)
    testImplementation(libs.robolectric)
    add(robolectricSdk.name, libs.androidInstrumentedSdk)
    testImplementation(libs.compose.ui.test.junit4)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.uiautomator)
}
