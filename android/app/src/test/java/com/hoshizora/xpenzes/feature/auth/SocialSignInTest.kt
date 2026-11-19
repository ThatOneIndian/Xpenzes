package com.hoshizora.xpenzes.feature.auth

import com.hoshizora.xpenzes.BuildConfig
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SocialAuthTest {
    @Test fun sha256MatchesKnownVector() {
        assertEquals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", SocialAuth.sha256("abc"))
    }

    @Test fun noncesAreRandomAndUrlSafe() {
        val a = SocialAuth.makeNonce()
        assertEquals(32, a.length)
        assertNotEquals(a, SocialAuth.makeNonce())
        assertTrue(a.all { it.isLetterOrDigit() || it in "-._" })
    }

    @Test fun profileNamePrefersFullName() {
        assertEquals("Full", SocialAuth.profileName(buildJsonObject { put("name", "N"); put("full_name", " Full ") }))
        assertEquals("N", SocialAuth.profileName(buildJsonObject { put("name", "N") }))
        assertEquals("", SocialAuth.profileName(buildJsonObject { put("full_name", JsonPrimitive(3)) }))
        assertEquals("", SocialAuth.profileName(null))
    }

    @Test fun webClientIdIsConfigured() {
        assertTrue(BuildConfig.GOOGLE_WEB_CLIENT_ID.endsWith(".apps.googleusercontent.com"))
    }
}

class GoogleSignInViewModelTest : MainDispatcherTest() {
    @Test fun hashedNonceToGoogleRawToSupabase() {
        val api = FakeAuthApi()
        val vm = SignInViewModel(api)
        var hashed: String? = null
        vm.signInWithGoogle { hashed = it; "google-id" }
        val (idToken, nonce) = api.googleSignIns.single()
        assertEquals("google-id", idToken)
        assertEquals(SocialAuth.sha256(nonce), hashed)
        assertNull(vm.state.value.error)
        assertFalse(vm.state.value.isGoogleLoading)
    }

    @Test fun cancelShowsNothing() {
        val api = FakeAuthApi()
        val vm = SignInViewModel(api)
        vm.signInWithGoogle { null }
        assertTrue(api.googleSignIns.isEmpty())
        assertNull(vm.state.value.error)
        assertFalse(vm.state.value.isGoogleLoading)
    }

    @Test fun sheetFailureShowsItsMessage() {
        val vm = SignInViewModel(FakeAuthApi())
        vm.signInWithGoogle { throw GoogleSignInFailure("No Google account is available on this device.") }
        assertEquals("No Google account is available on this device.", vm.state.value.error)
    }

    @Test fun supabaseRejectionShowsServerText() {
        val api = FakeAuthApi().apply { googleError = AuthApiError.Server("Provider is not enabled") }
        val vm = SignInViewModel(api)
        vm.signInWithGoogle { "token" }
        assertEquals("Provider is not enabled", vm.state.value.error)
    }

    @Test fun createProfilePrefillsSuggestedName() {
        val vm = CreateProfileViewModel("u1", "Aiko Tanaka", FakeAuthApi())
        assertEquals("Aiko Tanaka", vm.state.value.fullName)
    }
}
