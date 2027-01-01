package com.hoshizora.xpenzes.feature.account

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AccountTest {
    @Test fun passwordChecksInOrder() {
        assertEquals("Missing Password", AccountLogic.passwordProblem("", "x", "y")?.first)
        assertEquals("Too Short", AccountLogic.passwordProblem("old", "short", "short")?.first)
        assertEquals("Passwords Don't Match", AccountLogic.passwordProblem("old", "longenough", "different")?.first)
        assertEquals("Same Password", AccountLogic.passwordProblem("samepass1", "samepass1", "samepass1")?.first)
        assertNull(AccountLogic.passwordProblem("old", "newpass12", "newpass12"))
    }

    @Test fun deleteOutcomes() {
        assertEquals(AccountLogic.DeleteOutcome.DELETED, AccountLogic.deleteOutcome("deleted"))
        assertEquals(AccountLogic.DeleteOutcome.WRONG_CONFIRMATION, AccountLogic.deleteOutcome("wrong_confirmation"))
        assertEquals(AccountLogic.DeleteOutcome.TOO_MANY_ATTEMPTS, AccountLogic.deleteOutcome("too_many_attempts"))
        assertEquals(AccountLogic.DeleteOutcome.UNKNOWN, AccountLogic.deleteOutcome("weird"))
    }

    @Test fun onlyARefusedPasswordIsAWrongPassword() {
        assertFalse(AccountLogic.isWrongPassword(java.io.IOException("offline")))
        assertFalse(AccountLogic.isWrongPassword(IllegalStateException("Invalid login credentials")))
    }

    @Test fun passwordLogin() {
        assertTrue(AccountLogic.hasPasswordLogin(listOf("email", "google"), emptyList()))
        assertTrue(AccountLogic.hasPasswordLogin(listOf("google"), listOf("email")))
        assertFalse(AccountLogic.hasPasswordLogin(listOf("google"), listOf("google")))
    }
}
