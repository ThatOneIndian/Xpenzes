package com.hoshizora.xpenzes.feature.comments

import com.hoshizora.xpenzes.core.text.UserText

/** specs/expense-comments.md rule 2: the shared trim ([UserText]) with the 1000-character limit. */
object CommentValidation {
    const val MAX_LENGTH = 1000

    val TRIM_SET: Set<Char> get() = UserText.TRIM_SET

    fun trim(text: String): String = UserText.trim(text)

    /** Length in Unicode code points (Postgres char_length). */
    fun length(trimmed: String): Int = UserText.length(trimmed)

    sealed interface Result {
        data class Valid(val body: String) : Result
        data object Empty : Result
        data object TooLong : Result
    }

    fun validate(text: String): Result = when (val r = UserText.validate(text, MAX_LENGTH)) {
        is UserText.Result.Valid -> Result.Valid(r.body)
        UserText.Result.Empty -> Result.Empty
        UserText.Result.TooLong -> Result.TooLong
    }
}
