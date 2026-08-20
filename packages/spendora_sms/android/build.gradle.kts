group = "com.spendora.spendora_sms"
version = "1.0-SNAPSHOT"

buildscript {
    val kotlinVersion = "2.4.0"
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:9.1.0")
        classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:$kotlinVersion")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "com.spendora.spendora_sms"

    // Kept in step with the host app by hand: a plugin module cannot read
    // `flutter.compileSdkVersion`, and these are the values Flutter 3.47
    // defaults an app to. A plugin minSdk above the app's would fail the
    // manifest merge outright, so this pair is the safe floor.
    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main") {
            java.srcDirs("src/main/kotlin")
        }
    }

    defaultConfig {
        minSdk = 24
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // ActivityCompat.requestPermissions / shouldShowRequestPermissionRationale
    // and ContextCompat.checkSelfPermission. The app pulls core-ktx in
    // transitively through other plugins, but a library module that compiles
    // against it must say so itself.
    implementation("androidx.core:core-ktx:1.13.1")
}
