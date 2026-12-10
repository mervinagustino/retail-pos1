plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

if (providers.gradleProperty("firebaseEnabled").orNull == "true") {
    apply(plugin = "com.google.gms.google-services")
}

android {
    namespace = "com.retailpos.retail_pos_app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        resValues = true
    }

    defaultConfig {
        // Flavor-specific application IDs keep the Admin and Store Owner apps separate.
        applicationId = "com.retailpos.owner"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "app"
    productFlavors {
        create("owner") {
            dimension = "app"
            applicationId = "com.retailpos.owner"
            resValue("string", "app_name", "Retail POS Owner")
        }
        create("admin") {
            dimension = "app"
            applicationId = "com.retailpos.admin"
            resValue("string", "app_name", "Retail POS Admin")
        }
        create("customer") {
            dimension = "app"
            applicationId = "com.retailpos.customerdisplay"
            resValue("string", "app_name", "Retail POS Customer Display")
        }
    }

    buildTypes {
        release {
            // Debug signing is retained for test/sideload builds.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
