package com.hoshizora.xpenzes.core

import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import io.github.jan.supabase.auth.Auth
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/**
 * Pauses the token auto-refresh while the app is in the background and restarts it on return, but
 * keeps the session loaded all along (specs/auth.md rule 11). supabase-kt's own callbacks
 * (`enableLifecycleCallbacks`) also set the status back to Initializing, which sent the routing gate
 * to Loading: every open screen was thrown away and the app came back on Home.
 */
class SessionLifecycle(private val auth: Auth, private val scope: CoroutineScope) : DefaultLifecycleObserver {
    override fun onStart(owner: LifecycleOwner) {
        if (auth.isAutoRefreshRunning) return
        // The saved session is the current one. This refreshes it now if it is about to expire,
        // otherwise schedules the next refresh. Signed out: nothing is stored, nothing happens.
        scope.launch { auth.loadFromStorage() }
    }

    override fun onStop(owner: LifecycleOwner) = auth.stopAutoRefreshForCurrentSession()

    companion object {
        /** Starts observing once the first load has finished, so it can't run into it. */
        fun attach(auth: Auth) {
            AppScope.launch(Dispatchers.Main) {
                auth.awaitInitialization()
                ProcessLifecycleOwner.get().lifecycle.addObserver(SessionLifecycle(auth, AppScope))
            }
        }
    }
}
