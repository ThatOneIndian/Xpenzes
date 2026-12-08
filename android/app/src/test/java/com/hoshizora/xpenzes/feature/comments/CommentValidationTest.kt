package com.hoshizora.xpenzes.feature.comments

import com.hoshizora.xpenzes.feature.comments.CommentValidation.Result
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CommentValidationTest {
    private fun v(s: String) = CommentValidation.validate(s)

    @Test fun emptyIsEmpty() = assertEquals(Result.Empty, v(""))

    @Test fun whitespaceOnlyIsEmpty() {
        assertEquals(Result.Empty, v("   \n\t "))
        assertEquals(Result.Empty, v("\u3000\u3000"))
        assertEquals(Result.Empty, v("\u200B\u200C\u200D\u2060"))
        assertEquals(Result.Empty, v("\uFEFF"))
        assertEquals(Result.Empty, v("\u0085\u00A0\u1680\u2028\u2029\u202F\u205F"))
        assertEquals(Result.Empty, v(" \u200B\n\u3000\uFEFF\u0085\t\u2003"))
    }

    @Test fun traversesExactTrimSet() {
        val expected = ((0x09..0x0D) + 0x20 + 0x85 + 0xA0 + 0x1680 + (0x2000..0x200A) + 0x2028 + 0x2029 + 0x202F + 0x205F + 0x3000 +
            0x200B + 0x200C + 0x200D + 0x2060 + 0xFEFF).map { it.toChar() }.toSet()
        assertEquals(expected, CommentValidation.TRIM_SET)
        // Not in the set: U+001C-U+001F (Kotlin's trim strips them) and U+180E.
        assertTrue('\u001C' !in CommentValidation.TRIM_SET)
    }

    @Test fun trimsEdgesKeepsInnerWhitespace() {
        assertEquals(Result.Valid("a \n b"), v("\u3000\u200B a \n b \uFEFF\n"))
        assertEquals("hi", CommentValidation.trim("\u0085hi\u00A0"))
        // Control chars outside the set are kept.
        assertEquals("\u001Chi", CommentValidation.trim(" \u001Chi "))
    }

    @Test fun lengthBoundaries() {
        assertEquals(Result.Valid("a"), v("a"))
        assertEquals(Result.Valid("a".repeat(1000)), v("a".repeat(1000)))
        assertEquals(Result.TooLong, v("a".repeat(1001)))
        // Trailing spaces beyond the limit are trimmed first.
        assertEquals(Result.Valid("a".repeat(1000)), v("a".repeat(1000) + " \n\u3000"))
    }

    @Test fun codePointsNotUtf16Units() {
        val emoji = "😀" // one code point, two chars
        assertEquals(1, CommentValidation.length(emoji))
        assertTrue(v(emoji.repeat(1000)) is Result.Valid)
        assertEquals(Result.TooLong, v(emoji.repeat(1001)))
    }
}
