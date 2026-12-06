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
        versionCode = 2
        versionName = "1.0.1"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
