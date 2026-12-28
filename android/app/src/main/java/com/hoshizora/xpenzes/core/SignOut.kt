package com.hoshizora.xpenzes.core

import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.SignOutScope
import kotlinx.coroutines.CancellationException

/**
 * Signs out on the server when it can be reached, and on this device always (specs/auth.md rule 6).
 * supabase-kt's `signOut` calls the server for every scope, `LOCAL` too, and keeps the session when
 * that request can't be sent (airplane mode), so the session is cleared here instead.
 */
suspend fun Auth.signOutOrClear(scope: SignOutScope = SignOutScope.GLOBAL) {
    try {
        signOut(scope)
    } catch (e: Throwable) {
        if (e is CancellationException) throw e
        clearSession()
    }
}
