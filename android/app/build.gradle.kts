plugins {
    id("com.android.application")
}

android {
    namespace = "falkorichter.opensource.android.hike02"
    compileSdk = 36

    defaultConfig {
        applicationId = "falkorichter.opensource.android.hike02"
        minSdk = 29          // MediaStore RELATIVE_PATH, no storage permission needed
        targetSdk = 36
        versionCode = 4
        versionName = "1.0.3"
    }

    buildTypes {
        release {
            // R8 removes the unused Kotlin standard library (about 2 MB of
            // the unminified APK); the app itself only uses platform APIs.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    packaging {
        resources {
            // Kotlin metadata for reflection and version files; not needed at runtime.
            excludes += listOf("kotlin/**", "META-INF/*.version", "META-INF/*.kotlin_module", "DebugProbesKt.bin")
        }
    }

    // No encrypted dependency-info block in the APK (F-Droid scanner).
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
