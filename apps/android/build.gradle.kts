plugins {
    id("com.android.application") version "8.13.2"
}

val generated = layout.buildDirectory.dir("generated/prism")
val shared = tasks.register<Sync>("stagePrism") {
    from("../../contracts") {
        include("study-v1.json", "prism-v1.json")
        into("assets")
    }
    from("../../contracts") {
        include("search-v1.json", "discovery-vectors-v1.json")
        into("vectors")
    }
    from("../ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png") {
        rename { "prism.png" }
        into("res/drawable-nodpi")
    }
    into(generated)
}
android {
    namespace = "dev.revamped"
    compileSdk = 35
    defaultConfig {
        applicationId = "dev.revamped"
        minSdk = 30
        targetSdk = 35
        versionCode = 1
        versionName = "0.1-study"
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
    }
    flavorDimensions += "source"
    productFlavors {
        create("offline") { dimension = "source" }
        create("connected") { dimension = "source" }
    }
    sourceSets.getByName("test") {
        resources.srcDir(generated.map { it.dir("assets") })
        resources.srcDir(generated.map { it.dir("vectors") })
    }
    sourceSets.getByName("main") {
        assets.srcDir(generated.map { it.dir("assets") })
        res.srcDir(generated.map { it.dir("res") })
    }
    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt") }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    // The cloud test runner supplies a matching host JNI library and framework jars.
    testOptions.unitTests.isIncludeAndroidResources = true
}
tasks.named("preBuild") { dependsOn(shared) }
dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.16.1")
    testImplementation("org.json:json:20250517")
}
