import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// Push (specs/notifications.md P2): FCM config comes from the git-ignored app/google-services.json
// (Firebase project xpenzes-b1325, apps com.hoshizora.xpenzes and .dev). Without it (CI) the app still
// builds; push just stays off because Firebase isn't initialized.
if (file("google-services.json").exists()) apply(plugin = "com.google.gms.google-services")

// Supabase URL + publishable key live in the git-ignored local.properties.
val localProperties = Properties().apply {
    val file = rootProject.file("local.properties")
    if (file.exists()) file.inputStream().use(::load)
}

fun secret(name: String): String = localProperties.getProperty(name, "").trim()

android {
    namespace = "com.hoshizora.xpenzes"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.hoshizora.xpenzes"
        minSdk = 26
        targetSdk = 36
        // Must stay above every versionCode Play has seen. EAS auto-incremented remotely and Play
        // rejected 10 as already used (2026-11-26), so the native app starts at 100. Raise by 1
        // for every upload.
        versionCode = 105
        versionName = "1.0.0"

        buildConfigField("String", "SUPABASE_URL", "\"${secret("SUPABASE_URL")}\"")
        buildConfigField("String", "SUPABASE_PUBLISHABLE_KEY", "\"${secret("SUPABASE_PUBLISHABLE_KEY")}\"")
        // Google sign-in (specs/auth.md rule 4): the *Web* OAuth client. Credential Manager asks
        // Google for an ID token addressed to it, which Supabase accepts. Public, not a secret.
        // The Android OAuth clients (package + SHA-1, one per build type) only need to exist in
        // the same Google Cloud project.
        buildConfigField(
            "String", "GOOGLE_WEB_CLIENT_ID",
            "\"73670165122-ns5dmn1ppn7cekd4saefa10rsr86b8vp.apps.googleusercontent.com\"",
        )
    }

    // Play upload key, from the git-ignored local.properties (see local.properties.example).
    val uploadStoreFile = secret("UPLOAD_STORE_FILE")
    signingConfigs {
        if (uploadStoreFile.isNotEmpty()) {
            create("upload") {
                storeFile = file(uploadStoreFile)
                storePassword = secret("UPLOAD_STORE_PASSWORD")
                keyAlias = secret("UPLOAD_KEY_ALIAS")
                keyPassword = secret("UPLOAD_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        debug {
            // Installs beside the store app (com.hoshizora.xpenzes, signed with the upload key)
            // instead of failing on a signature mismatch. Release keeps the real identity.
            applicationIdSuffix = ".dev"
            resValue("string", "app_name", "Xpenzes Dev")
        }
        // Debug build against the local test backend (supabase/local/README.md) with made-up accounts.
        // Its own app ID, so it sits beside "Xpenzes Dev" and leaves that sign-in alone. The address
        // and key are fixed here and never read from local.properties: 10.0.2.2 is this computer as
        // the emulator sees it, and the key is the one every local Supabase uses, not a secret.
        create("local") {
            initWith(getByName("debug"))
            matchingFallbacks += "debug"
            applicationIdSuffix = ".local"
            resValue("string", "app_name", "Xpenzes Local")
            buildConfigField("String", "SUPABASE_URL", "\"http://10.0.2.2:54321\"")
            buildConfigField(
                "String", "SUPABASE_PUBLISHABLE_KEY",
                "\"sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH\"",
            )
        }
        release {
            if (uploadStoreFile.isNotEmpty()) signingConfig = signingConfigs.getByName("upload")
            isMinifyEnabled = false
            resValue("string", "app_name", "Xpenzes")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
        resValues = true
    }

    // The in-app language picker (specs/localization.md) needs every language in the install,
    // not only the phone's: Play would otherwise split strings by device language.
    bundle {
        language { enableSplit = false }
    }

    testOptions {
        unitTests.all {
            // Golden fixtures shared with iOS and the legacy app.
            it.systemProperty("fixtures.dir", rootDir.resolve("../shared/fixtures").canonicalPath)
            // English text for str() in JVM tests (core/l10n/AppStrings.kt).
            it.systemProperty("strings.file", file("src/main/res/values/strings.xml").canonicalPath)
        }
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.core.splashscreen)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.process)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.navigation.compose)

    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3)
    implementation(libs.compose.material.icons)
    debugImplementation(libs.compose.ui.tooling)

    implementation(platform(libs.supabase.bom))
    implementation(libs.supabase.auth)
    implementation(libs.supabase.postgrest)
    implementation(libs.supabase.realtime)
    implementation(libs.supabase.storage)
    implementation(libs.supabase.functions)
    implementation(libs.ktor.client.okhttp)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.zxing.core)
    implementation(libs.mlkit.text)
    implementation(libs.mlkit.text.japanese)
    implementation(libs.kotlinx.coroutines.play.services)
    implementation(libs.androidx.credentials)
    implementation(libs.androidx.credentials.play.services)
    implementation(libs.googleid)
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.messaging)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.mockk)
    testImplementation(libs.ktor.client.mock)
}

// google-services.json has no entry for the ".local" app ID, and the local backend sends no pushes, so
// the local build goes without Firebase, like a build without the file.
tasks.matching { it.name == "processLocalGoogleServices" }.configureEach { enabled = false }

// A release bundle without the upload key would be rejected by Play; fail early and say why.
tasks.matching { it.name == "bundleRelease" || it.name == "assembleRelease" }.configureEach {
    doFirst {
        check(secret("UPLOAD_STORE_FILE").isNotEmpty()) {
            "Release signing not configured: set UPLOAD_STORE_FILE etc. in android/local.properties"
        }
    }
}
