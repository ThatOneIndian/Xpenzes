package com.hoshizora.xpenzes.core.text

/**
 * The trim set and code-point length shared by every user-written body (expense comments, group
 * chat; specs/expense-comments.md rule 2). The server trims with the same set and is authoritative.
 */
object UserText {
    /** Exact trim set: all single UTF-16 units, so a Char check is exact. */
    val TRIM_SET: Set<Char> = buildSet {
        for (c in '\u0009'..'\u000D') add(c)
        add(' '); add('\u0085'); add('\u00A0'); add('\u1680')
        for (c in '\u2000'..'\u200A') add(c)
        add('\u2028'); add('\u2029'); add('\u202F'); add('\u205F'); add('\u3000')
        add('\u200B'); add('\u200C'); add('\u200D'); add('\u2060'); add('\uFEFF')
    }

    fun trim(text: String): String = text.trim { it in TRIM_SET }

    /** Length in Unicode code points (Postgres char_length). */
    fun length(trimmed: String): Int = trimmed.codePointCount(0, trimmed.length)

    sealed interface Result {
        data class Valid(val body: String) : Result
        data object Empty : Result
        data object TooLong : Result
    }

    /** Trim, then 1..[max] code points. */
    fun validate(text: String, max: Int): Result {
        val trimmed = trim(text)
        if (trimmed.isEmpty()) return Result.Empty
        if (length(trimmed) > max) return Result.TooLong
        return Result.Valid(trimmed)
    }
}
