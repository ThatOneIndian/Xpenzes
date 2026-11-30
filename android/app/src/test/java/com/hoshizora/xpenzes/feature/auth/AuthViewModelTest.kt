package com.hoshizora.xpenzes.feature.auth

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class FakeAuthApi : AuthApi {
    var signInError: Throwable? = null
    var signUpResult: Result<Boolean> = Result.success(true)
    var resetError: Throwable? = null
    var updateError: Throwable? = null
    var taken = setOf<String>()
    var createError: Throwable? = null

    val resetEmails = mutableListOf<String>()
    val created = mutableListOf<Triple<String, String, String>>()
    val passwords = mutableListOf<String>()
    var googleError: Throwable? = null
    val googleSignIns = mutableListOf<Pair<String, String>>()

    override suspend fun signInWithGoogle(idToken: String, nonce: String) {
        googleError?.let { throw it }; googleSignIns += idToken to nonce
    }

    override suspend fun signIn(email: String, password: String) { signInError?.let { throw it } }
    override suspend fun signUp(email: String, password: String) = signUpResult.getOrThrow()
    override suspend fun sendPasswordReset(email: String) { resetEmails += email; resetError?.let { throw it } }
    var verifyError: Throwable? = null
    val verifiedCodes = mutableListOf<Pair<String, String>>()
    override suspend fun verifyRecoveryCode(email: String, code: String) { verifiedCodes += email to code; verifyError?.let { throw it } }
    override suspend fun updatePassword(password: String) { updateError?.let { throw it }; passwords += password }
    override suspend fun isUsernameTaken(username: String) = username in taken
    override suspend fun createProfile(userId: String, username: String, fullName: String) {
        createError?.let { throw it }; created += Triple(userId, username, fullName)
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
abstract class MainDispatcherTest {
    @Before fun setMain() = Dispatchers.setMain(UnconfinedTestDispatcher())
    @After fun resetMain() = Dispatchers.resetMain()
}

class SignInViewModelTest : MainDispatcherTest() {
    @Test fun requiresBothFields() {
        val vm = SignInViewModel(FakeAuthApi())
        vm.submit()
        assertEquals("Please enter both email and password.", vm.state.value.error)
    }

    @Test fun showsServerText() {
        val api = FakeAuthApi().apply { signInError = AuthApiError.Server("Invalid login credentials") }
        val vm = SignInViewModel(api).apply { onEmail("a@b.co"); onPassword("x") }
        vm.submit()
        assertEquals("Invalid login credentials", vm.state.value.error)
        assertFalse(vm.state.value.isLoading)
    }

    @Test fun signUpNeedingConfirmation() {
        val api = FakeAuthApi().apply { signUpResult = Result.success(false) }
        val vm = SignInViewModel(api).apply { toggleMode(); onEmail("a@b.co"); onPassword("secret1") }
        vm.submit()
        assertNotNull(vm.state.value.info)
        assertFalse(vm.state.value.isSignUp)
        assertNull(vm.state.value.error)
    }
}

class ForgotPasswordViewModelTest : MainDispatcherTest() {
    private var now = 0L

    private fun vm(api: FakeAuthApi, email: String = "a@b.co") = ForgotPasswordViewModel(email, api) { now }

    @Test fun invalidEmailDoesNotCallServer() {
        val api = FakeAuthApi()
        vm(api, "nope").send()
        assertTrue(api.resetEmails.isEmpty())
    }

    @Test fun successShowsConfirmationAndCooldown() {
        val api = FakeAuthApi()
        val vm = vm(api, " a@b.co ")
        vm.send()
        assertEquals(listOf("a@b.co"), api.resetEmails)
        assertEquals("If an account exists for a@b.co, we've sent a code.", vm.state.value.confirmation)
        now = 10_000
        assertEquals(50, vm.secondsUntilResend())
    }

    @Test fun doesNotRevealWhetherAccountExists() {
        val api = FakeAuthApi().apply { resetError = AuthApiError.Server("User not found") }
        val vm = vm(api, "nobody@b.co")
        vm.send()
        assertEquals("If an account exists for nobody@b.co, we've sent a code.", vm.state.value.confirmation)
        assertNull(vm.state.value.error)
    }

    @Test fun rateLimitAndNetworkAreShown() {
        listOf(AuthApiError.RateLimited, AuthApiError.Network).forEach { error ->
            val vm = vm(FakeAuthApi().apply { resetError = error })
            vm.send()
            assertEquals(error.userMessage, vm.state.value.error)
            assertNull(vm.state.value.confirmation)
        }
    }

    @Test fun resendBlockedDuringCooldown() {
        val api = FakeAuthApi()
        val vm = vm(api)
        vm.send()
        now = 30_000; vm.send()
        assertEquals(1, api.resetEmails.size)
        now = 61_000; vm.send()
        assertEquals(2, api.resetEmails.size)
    }

    @Test fun codeVerifiedAgainstSentEmailAndEntersRecoveryFirst() {
        val api = FakeAuthApi()
        val vm = vm(api)
        vm.send()
        vm.onCode(" 123 456 ")
        val events = mutableListOf<String>()
        vm.verify(begin = { events += "begin" }, cancel = { events += "cancel" })
        assertEquals(listOf("a@b.co" to "123456"), api.verifiedCodes)
        assertEquals(listOf("begin"), events)
        assertNull(vm.state.value.error)
    }

    @Test fun rejectedCodeLeavesRecovery() {
        val api = FakeAuthApi().apply { verifyError = AuthApiError.Server("Token has expired or is invalid") }
        val vm = vm(api)
        vm.send()
        vm.onCode("654321")
        val events = mutableListOf<String>()
        vm.verify(begin = { events += "begin" }, cancel = { events += "cancel" })
        assertEquals(listOf("begin", "cancel"), events)
        assertEquals("That code is wrong or has expired. Check the email or send a new one.", vm.state.value.error)
    }

    @Test fun malformedCodeNeverReachesServer() {
        val api = FakeAuthApi()
        val vm = vm(api)
        vm.send()
        vm.onCode("12ab")
        var began = false
        vm.verify(begin = { began = true }, cancel = {})
        assertTrue(!began)
        assertTrue(api.verifiedCodes.isEmpty())
        assertEquals("Enter the code from the email.", vm.state.value.error)
    }
}

class SetNewPasswordViewModelTest : MainDispatcherTest() {
    @Test fun mismatchRejectedLocally() {
        val api = FakeAuthApi()
        val vm = SetNewPasswordViewModel(api).apply { onPassword("abcdef"); onConfirmation("abcdeg") }
        vm.save()
        assertEquals("The passwords don't match.", vm.state.value.error)
        assertTrue(api.passwords.isEmpty())
    }

    @Test fun serverRejectionShown() {
        val api = FakeAuthApi().apply { updateError = AuthApiError.Server("Password should be at least 6 characters.") }
        val vm = SetNewPasswordViewModel(api).apply { onPassword("abc"); onConfirmation("abc") }
        vm.save()
        assertEquals("Password should be at least 6 characters.", vm.state.value.error)
        assertFalse(vm.state.value.saved)
    }

    @Test fun saves() {
        val api = FakeAuthApi()
        val vm = SetNewPasswordViewModel(api).apply { onPassword("abcdef1"); onConfirmation("abcdef1") }
        vm.save()
        assertTrue(vm.state.value.saved)
        assertEquals(listOf("abcdef1"), api.passwords)
    }
}

class CreateProfileViewModelTest : MainDispatcherTest() {
    @Test fun requiresUsername() {
        val vm = CreateProfileViewModel("u1", api = FakeAuthApi()).apply { onUsername("   ") }
        vm.save()
        assertEquals("Please enter a username.", vm.state.value.error)
    }

    @Test fun takenIsCaseInsensitive() {
        val api = FakeAuthApi().apply { taken = setOf("darsh") }
        val vm = CreateProfileViewModel("u1", api = api).apply { onUsername(" Darsh ") }
        vm.save()
        assertEquals("This username has already been taken.", vm.state.value.error)
        assertTrue(api.created.isEmpty())
    }

    @Test fun insertRaceReportedAsTaken() {
        val api = FakeAuthApi().apply { createError = AuthApiError.UsernameTaken }
        val vm = CreateProfileViewModel("u1", api = api).apply { onUsername("darsh") }
        vm.save()
        assertEquals("This username has already been taken.", vm.state.value.error)
    }

    @Test fun fullNameDefaultsToUsername() {
        val api = FakeAuthApi()
        val vm = CreateProfileViewModel("u1", api = api).apply { onUsername("Darsh") }
        vm.save()
        assertTrue(vm.state.value.created)
        assertEquals(Triple("u1", "darsh", "darsh"), api.created.single())
    }
}
