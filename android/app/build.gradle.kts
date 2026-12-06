plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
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
            // R8 removes the unused parts of the Kotlin standard library and
            // of Compose; without it the APK would be several MB.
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

    buildFeatures {
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    // 2026.06.01 is the newest BOM that still builds with compileSdk 36;
    // later ones (material3 1.5) require compileSdk 37.
    val composeBom = platform("androidx.compose:compose-bom:2026.06.01")
    implementation(composeBom)
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.activity:activity-compose:1.13.0")
}
