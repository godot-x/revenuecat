plugins {
    id("com.android.library") version "8.13.2"
    id("org.jetbrains.kotlin.android") version "2.4.10"
}

android {
    namespace = "com.godotx.revenuecat"
    compileSdk = 35

    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
    }

    buildTypes {
        getByName("release") {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlin {
        compilerOptions {
            jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11
        }
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    val godot = "org.godotengine:godot:4.8.0.stable"
    compileOnly(godot)
    testImplementation(godot)

    // RevenueCat
    implementation("com.revenuecat.purchases:purchases:11.9.0")
    implementation("com.revenuecat.purchases:purchases-ui:11.9.0")
    implementation("androidx.appcompat:appcompat:1.7.1")
}
