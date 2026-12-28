package com.hoshizora.xpenzes.core

import android.content.Context
import com.hoshizora.xpenzes.BuildConfig
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.annotations.SupabaseInternal
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.FlowType
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.functions.Functions
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.realtime.Realtime
import io.github.jan.supabase.storage.Storage

const val URL_SCHEME = "hoshizora-xpenzes"
/** Shared invite links (specs/invite-links.md); App Links filter in AndroidManifest.xml. */
const val INVITE_BASE_URL = "https://hoshizora.app/xpenzes"
/** The terms of use (specs/chat-safety.md). */
const val TERMS_URL = "https://xpenzes.hoshizora.app/terms.html"
/** Linked from Settings and the sign-in screen (specs/account.md rule 9). */
const val PRIVACY_POLICY_URL = "https://xpenzes.hoshizora.app/privacy.html"
const val AUTH_CALLBACK_URL = "$URL_SCHEME://auth/callback"
const val PASSWORD_RESET_URL = "$URL_SCHEME://auth/reset"

/** The one shared Supabase client. Call [init] once from the Application. */
object Backend {
    private lateinit var appContext: Context

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    /** Shared with [com.hoshizora.xpenzes.feature.auth.SessionViewModel], which looks at the stored session before its token is refreshed. */
    val sessionManager by lazy { KeystoreSessionManager(appContext) }

    @OptIn(SupabaseInternal::class) // httpConfig: the only place a request can wait for the session
    val client: SupabaseClient by lazy {
        check(BuildConfig.SUPABASE_URL.isNotBlank() && BuildConfig.SUPABASE_PUBLISHABLE_KEY.isNotBlank()) {
            "Supabase config is missing. Copy android/local.properties.example to android/local.properties and fill it in."
        }
        createSupabaseClient(BuildConfig.SUPABASE_URL, BuildConfig.SUPABASE_PUBLISHABLE_KEY) {
            install(Auth) {
                flowType = FlowType.PKCE
                scheme = URL_SCHEME
                host = "auth"
                defaultRedirectUrl = AUTH_CALLBACK_URL
                enableLifecycleCallbacks = false // SessionLifecycle does this without dropping the session
                sessionManager = Backend.sessionManager
            }
            install(Postgrest)
            install(Realtime)
            install(Storage)
            install(Functions)
            httpConfig { install(SessionGate.plugin { client.auth }) }
        }.also { SessionLifecycle.attach(it.auth) }
    }
}
