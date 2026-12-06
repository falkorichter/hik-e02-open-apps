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
        versionCode = 3
        versionName = "1.0.2"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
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
