package com.hoshizora.xpenzes.feature.comments

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class CommentModelTest {
    private val json = Json { ignoreUnknownKeys = true }

    private fun c(full: String?, missing: Boolean = false) =
        ExpenseComment(1, 2, "u", full, missing, "b", java.time.Instant.EPOCH, null).authorFirstName

    @Test fun firstNameIsFirstWord() {
        assertEquals("Alex", c("Alex Kim"))
        assertEquals("Alex", c("  Alex   Kim "))
        assertEquals("Madonna", c("Madonna"))
    }

    @Test fun deletedAndUnknownAuthors() {
        assertEquals("Deleted user", c(null, missing = true))
        assertEquals("Deleted user", c("Deleted user"))
        assertEquals("Unknown member", c(null))
        assertEquals("Unknown member", c(""))
        assertEquals("Unknown member", c("   "))
        // Only the exact string counts; the first word otherwise.
        assertEquals("Deleted", c("Deleted users"))
    }

    @Test fun decodesRealisticCommentRow() {
        val row = json.decodeFromString<CommentRow>(
            """{"id":34,"expense_id":12,"author_id":"6f1c","body":"I only had the salad","created_at":"2026-12-08T10:15:30.123456+00:00",
               "edited_at":"2026-12-08T11:00:00+00:00","author":{"full_name":"Alex Kim","username":"alex"}}""")
        val c = row.toComment()
        assertEquals(34L, c.id)
        assertEquals(12L, c.expenseId)
        assertEquals("Alex", c.authorFirstName)
        assertNotNull(c.editedAt)
        assertEquals(java.time.Instant.parse("2026-12-08T10:15:30.123456Z"), c.createdAt)
    }

    @Test fun decodesRowWithoutAuthorOrEdit() {
        val c = json.decodeFromString<CommentRow>(
            """{"id":1,"expense_id":2,"author_id":"x","body":"b","created_at":"2026-12-08T10:15:30+00:00","edited_at":null,"author":null}""").toComment()
        assertNull(c.editedAt)
        assertEquals(true, c.authorMissing)
        assertEquals("Deleted user", c.authorFirstName)
    }
}
