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

    private val notInSet = listOf('\u001C', '\u001D', '\u001E', '\u001F', '\u180E', '\u200E', '\u200F', '\u00AD', '\u0000', '\u2061', '\u2800', '\u3164')

    @Test fun everyTrimCharAloneIsEmptyAndAsLeadingAndTrailing() {
        for (c in CommentValidation.TRIM_SET) {
            val hex = c.code.toString(16)
            assertEquals(hex, Result.Empty, v(c.toString()))
            assertEquals(hex, Result.Valid("x"), v("$c$c" + "x" + "$c$c"))
            assertEquals(hex, Result.Valid("x$c" + "y"), v("x$c" + "y"))
        }
    }

    @Test fun charsOutsideTheSetAreKept() {
        for (c in notInSet) {
            val hex = c.code.toString(16)
            assertEquals(hex, Result.Valid(c.toString()), v(c.toString()))
            assertEquals(hex, Result.Valid("${c}x$c"), v(" ${c}x$c "))
        }
    }

    @Test fun surrogatePairsAroundTheLimit() {
        val emoji = "\uD83D\uDE00"
        val body1000 = "a".repeat(999) + emoji // 1000 code points, 1001 UTF-16 units
        assertEquals(1001, body1000.length)
        assertEquals(Result.Valid(body1000), v(body1000))
        assertEquals(Result.TooLong, v(body1000 + "a"))
        assertEquals(Result.TooLong, v("a".repeat(1000) + emoji))
        assertEquals(Result.Valid(emoji.repeat(1000)), v("\u3000" + emoji.repeat(1000) + "\u200B"))
        // A lone surrogate counts as one code point and is not trimmed.
        assertEquals(1, CommentValidation.length("\uD83D"))
        assertEquals(Result.Valid("\uD83D"), v(" \uD83D "))
    }

    @Test fun combiningMarksAreSeparateCodePoints() {
        val e = "e\u0301" // 2 code points
        assertEquals(Result.Valid(e.repeat(500)), v(e.repeat(500)))
        assertEquals(Result.TooLong, v(e.repeat(500) + "a"))
        // A zero-width joiner inside an emoji sequence is kept; only the ends are trimmed.
        val family = "\uD83D\uDC68\u200D\uD83D\uDC69"
        assertEquals(Result.Valid(family), v("\u200D$family\u200D"))
    }
}
