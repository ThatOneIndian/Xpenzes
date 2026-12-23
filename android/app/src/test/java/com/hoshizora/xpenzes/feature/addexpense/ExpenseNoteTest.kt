package com.hoshizora.xpenzes.feature.addexpense

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** specs/expense-notes.md */
class ExpenseNoteTest {
    @Test fun `rule 2 trims the ends and keeps inner line breaks`() {
        assertEquals("Booking 1234\nAsk for Ken", ExpenseNote.trim("  Booking 1234\nAsk for Ken \u200B\u3000"))
        assertEquals("", ExpenseNote.trim(" \n\t"))
    }

    @Test fun `rule 2 allows 1000 code points after trimming`() {
        assertFalse(ExpenseNote.isTooLong("\uD83D\uDCB8".repeat(1000) + "  "))
        assertTrue(ExpenseNote.isTooLong("x".repeat(1001)))
        assertTrue(AddExpenseUiState(note = "x".repeat(1001)).noteTooLong)
        assertFalse(AddExpenseUiState().noteTooLong)
    }

    @Test fun `rule 5 drafts keep the note and older drafts still decode`() {
        val draft = ExpenseDraft(description = "Dinner", note = "Booking 1234\nAsk for Ken")
        assertEquals(draft, Json.decodeFromString<ExpenseDraft>(Json.encodeToString(ExpenseDraft.serializer(), draft)))
        assertEquals("", Json.decodeFromString<ExpenseDraft>("""{"description":"Pizza","amount":"10.00"}""").note)
    }
}
