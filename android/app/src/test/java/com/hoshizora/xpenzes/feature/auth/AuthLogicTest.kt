package com.hoshizora.xpenzes.feature.auth

import com.hoshizora.xpenzes.feature.safety.TermsState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AuthGateTest {
    private fun route(init: Boolean = true, session: Boolean = true, profile: ProfileState = ProfileState.Exists,
                      recovery: RecoveryState = RecoveryState.NONE) = AuthGate.route(init, session, profile, recovery)

    @Test fun notInitializedIsLoading() = assertEquals(AppRoute.Loading, route(init = false))
    @Test fun noSessionGoesToSignIn() = assertEquals(AppRoute.SignIn, route(session = false, profile = ProfileState.Unknown))
    @Test fun missingProfileGoesToCreateProfile() = assertEquals(AppRoute.CreateProfile, route(profile = ProfileState.Missing))
    @Test fun profileGoesToMain() = assertEquals(AppRoute.Main, route())
    // specs/chat-safety.md rule 16
    @Test fun termsComeBetweenTheProfileAndTheTabs() {
        fun gate(terms: TermsState, profile: ProfileState = ProfileState.Exists) = AuthGate.route(true, true, profile, RecoveryState.NONE, terms)
        assertEquals(AppRoute.Loading, gate(TermsState.Checking))
        assertEquals(AppRoute.Terms, gate(TermsState.Needed))
        assertEquals(AppRoute.Main, gate(TermsState.Accepted))
        assertEquals(AppRoute.CreateProfile, gate(TermsState.Needed, ProfileState.Missing))
    }
    @Test fun checkingIsLoading() = assertEquals(AppRoute.Loading, route(profile = ProfileState.Checking))
    @Test fun failureShowsError() = assertEquals(AppRoute.ProfileError("x"), route(profile = ProfileState.Failed("x")))
    /** Rule 1.1: a known account opens at once and survives a failed check. */
    @Test fun knownProfile() {
        assertEquals(ProfileState.Exists, AuthGate.profileWhileChecking(known = true))
        assertEquals(ProfileState.Checking, AuthGate.profileWhileChecking(known = false))
        assertEquals(ProfileState.Exists, AuthGate.profileAfterFailedCheck(known = true, message = "x"))
        assertEquals(ProfileState.Failed("x"), AuthGate.profileAfterFailedCheck(known = false, message = "x"))
    }
    @Test fun recoveryOverridesMain() = assertEquals(AppRoute.SetNewPassword, route(recovery = RecoveryState.ACTIVE))
    @Test fun recoveryBeforeSessionIsSignIn() =
        assertEquals(AppRoute.SignIn, route(session = false, profile = ProfileState.Unknown, recovery = RecoveryState.ACTIVE))

    @Test fun invalidLinkWinsOverEverything() {
        assertEquals(AppRoute.ResetLinkInvalid, route(session = false, recovery = RecoveryState.INVALID_LINK))
        assertEquals(AppRoute.ResetLinkInvalid, route(recovery = RecoveryState.INVALID_LINK))
    }

    @Test fun refreshFailureBeforeProfileShowsErrorInsteadOfLoading() {
        val failed = AuthGate.profileAfterRefreshFailure(ProfileState.Unknown)
        assertEquals(ProfileState.Failed(AuthApiError.Network.userMessage), failed)
        assertEquals(AuthGate.profileAfterRefreshFailure(ProfileState.Checking), failed)
        assertEquals(AppRoute.ProfileError(AuthApiError.Network.userMessage), route(true, true, failed))
    }

    @Test fun refreshFailureKeepsAKnownProfile() {
        assertEquals(ProfileState.Exists, AuthGate.profileAfterRefreshFailure(ProfileState.Exists))
        assertEquals(ProfileState.Missing, AuthGate.profileAfterRefreshFailure(ProfileState.Missing))
    }
}

class AuthLinkTest {
    @Test fun classifies() {
        assertEquals(AuthLink.RESET_PASSWORD, AuthLink.classify("hoshizora-xpenzes://auth/reset?code=abc"))
        assertEquals(AuthLink.CALLBACK, AuthLink.classify("hoshizora-xpenzes://auth/callback?code=abc"))
        assertEquals(AuthLink.OTHER, AuthLink.classify("hoshizora-xpenzes://join/abc123"))
        assertEquals(AuthLink.OTHER, AuthLink.classify("https://example.com/auth/reset"))
        assertEquals(AuthLink.OTHER, AuthLink.classify("not a url"))
    }

    @Test fun readsCode() = assertEquals("abc", AuthLink.params("hoshizora-xpenzes://auth/reset?code=abc")["code"])

    @Test fun detectsErrorsInQueryOrFragment() {
        assertTrue(AuthLink.hasError("hoshizora-xpenzes://auth/reset?error=access_denied&error_code=otp_expired"))
        assertTrue(AuthLink.hasError("hoshizora-xpenzes://auth/reset#error_description=Email+link+is+invalid"))
        assertFalse(AuthLink.hasError("hoshizora-xpenzes://auth/reset?code=abc"))
    }
}

class AuthValidationTest {
    @Test fun emails() {
        listOf("a@b.co", " user@example.com ", "first.last+tag@sub.example.org").forEach { assertTrue(it, AuthValidation.isValidEmail(it)) }
        listOf("", "plain", "a@b", "a b@c.com", "@b.com").forEach { assertFalse(it, AuthValidation.isValidEmail(it)) }
    }

    @Test fun usernames() = assertEquals("darsh_01", AuthValidation.normalizedUsername("  Darsh_01 "))

    @Test fun newPassword() {
        assertEquals("123456", AuthValidation.resetCode("123456"))
        assertEquals("123456", AuthValidation.resetCode(" 123 456 "))
        assertEquals("12345678", AuthValidation.resetCode("1234-5678"))
        assertNull(AuthValidation.resetCode("12345"))
        assertNull(AuthValidation.resetCode("123456789"))
        assertNull(AuthValidation.resetCode("12345a"))
        assertNull(AuthValidation.resetCode("\uFF11\uFF12\uFF13\uFF14\uFF15\uFF16"))
        assertNotNull(AuthValidation.newPasswordError("", ""))
        assertEquals("The passwords don't match.", AuthValidation.newPasswordError("abc123", "abc124"))
        assertNull(AuthValidation.newPasswordError("abc123", "abc123"))
    }

    @Test fun cooldown() {
        assertEquals(0, ResendCooldown.secondsRemaining(null, 1_000))
        assertEquals(60, ResendCooldown.secondsRemaining(1_000, 1_000))
        assertEquals(1, ResendCooldown.secondsRemaining(1_000, 1_000 + 59_500))
        assertEquals(0, ResendCooldown.secondsRemaining(1_000, 1_000 + 60_000))
    }
}

class AuthApiErrorTest {
    @Test fun postgrestErrorsShowTheServerTextNotTheDebugDump() {
        val e = io.github.jan.supabase.postgrest.exception.PostgrestRestException(
            message = "You need to be signed in to join a group", hint = null, details = null, code = "P0001",
            response = io.mockk.mockk(relaxed = true),
        )
        assertEquals("You need to be signed in to join a group", AuthApiError.from(e).userMessage)
    }
}

/** specs/auth.md rule 1.1: which stored sessions open the tabs before their token is refreshed. */
class OpensAtOnceTest {
    @Test fun onlyTheKnownAccountThatIsStillSignedIn() {
        assertTrue(AuthGate.opensAtOnce("alex", "alex"))
        assertFalse(AuthGate.opensAtOnce(null, "alex")) // signed out: the known account is still remembered
        assertFalse(AuthGate.opensAtOnce("blair", "alex"))
        assertFalse(AuthGate.opensAtOnce(null, null))
    }
}
