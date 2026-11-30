package com.hoshizora.xpenzes.feature.account

import org.junit.Assert.assertEquals
import org.junit.Test

/** specs/account.md rule 7. Same cases as iOS (SignInMethodsTests.swift). */
class SignInMethodsTest {
    private fun row(rows: List<SignInMethods.Method>, id: String) = rows.firstOrNull { it.id == id }

    @Test fun emailOnlyCanConnectBoth() {
        val rows = SignInMethods.rows(listOf("email"), googleAvailable = true, appleAvailable = true)
        assertEquals(listOf("email", "google", "apple"), rows.map { it.id })
        assertEquals(SignInMethods.Method("email", "Email & password", true, canConnect = false, canDisconnect = false), row(rows, "email"))
        assertEquals(true, row(rows, "google")?.canConnect)
        assertEquals(true, row(rows, "apple")?.canConnect)
    }

    @Test fun linkedProviderCanBeDisconnectedWhileAnotherRemains() {
        val rows = SignInMethods.rows(listOf("email", "google"), googleAvailable = true, appleAvailable = true)
        assertEquals(SignInMethods.Method("google", "Google", true, canConnect = false, canDisconnect = true), row(rows, "google"))
        assertEquals(false, row(rows, "email")?.canDisconnect)
    }

    @Test fun onlyMethodCanNotBeDisconnected() {
        val rows = SignInMethods.rows(listOf("google"), googleAvailable = true, appleAvailable = true)
        assertEquals(false, row(rows, "google")?.canDisconnect)
        assertEquals(false, row(rows, "email")?.connected)
    }

    @Test fun unavailableProviderIsHiddenUnlessConnected() {
        assertEquals(listOf("email"), SignInMethods.rows(listOf("email"), googleAvailable = false, appleAvailable = false).map { it.id })
        val shown = SignInMethods.rows(listOf("email", "apple"), googleAvailable = false, appleAvailable = false)
        assertEquals(SignInMethods.Method("apple", "Apple", true, canConnect = false, canDisconnect = true), row(shown, "apple"))
    }

    @Test fun serverErrorMessages() {
        assertEquals("This Google account is already linked to another Xpenzes account.",
            SignInMethods.message("identity_already_exists", "Google", "x"))
        assertEquals("You can't disconnect your only way to sign in.", SignInMethods.message("single_identity_not_deletable", "Apple", "x"))
        assertEquals("Connecting sign-in methods isn't available right now. Please try again later.",
            SignInMethods.message("manual_linking_disabled", "Google", "x"))
        assertEquals("Server says no", SignInMethods.message("other", "Google", "Server says no"))
    }
}
