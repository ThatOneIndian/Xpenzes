package com.hoshizora.xpenzes.core

import com.hoshizora.xpenzes.BuildConfig
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.FlowType
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.functions.Functions
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.realtime.Realtime
import io.github.jan.supabase.storage.Storage

const val URL_SCHEME = "hoshizora-xpenzes"

/** The one shared Supabase client. Created on first use. */
object Backend {
    val client: SupabaseClient by lazy {
        check(BuildConfig.SUPABASE_URL.isNotBlank() && BuildConfig.SUPABASE_PUBLISHABLE_KEY.isNotBlank()) {
            "Supabase config is missing. Copy android/local.properties.example to android/local.properties and fill it in."
        }
        createSupabaseClient(BuildConfig.SUPABASE_URL, BuildConfig.SUPABASE_PUBLISHABLE_KEY) {
            install(Auth) {
                flowType = FlowType.PKCE
                // Deep link the auth slice listens on: hoshizora-xpenzes://auth/callback
                scheme = URL_SCHEME
                host = "auth"
            }
            install(Postgrest)
            install(Realtime)
            install(Storage)
            install(Functions)
        }
    }
}
