package com.hoshizora.xpenzes.feature.notifications

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.comments.DELETED_USER_NAME
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.math.BigDecimal

/** Looks up a string resource and fills its format arguments. Defaults to the app language. */
typealias StringLookup = (Int, Array<out Any?>) -> String

/**
 * specs/localization.md rules 10-11 (and the "Notification kinds" table): a notification is a kind
 * plus params, rendered here with the app's own strings so it reads in the reader's language. The
 * argument and fallback rules match the server's `render_notification` exactly. User text is only
 * ever a format argument, never part of the format.
 */
object NotificationRenderer {
    private const val EXPENSE_ADDED = "expense_added"
    private const val SETTLEMENT = "settlement"
    private const val REMINDER = "reminder"
    private const val COMMENT = "comment"
    /** specs/pending-expenses.md rule 6. */
    private const val EXPENSE_PENDING_ADDED = "expense_pending_added"
    private const val EXPENSE_FINALIZED = "expense_finalized"
    /** specs/reactions-mentions.md M6-M7. */
    private const val COMMENT_MENTION = "comment_mention"
    private const val CHAT_MENTION = "chat_mention"
    private val KNOWN_KINDS = setOf(EXPENSE_ADDED, EXPENSE_PENDING_ADDED, EXPENSE_FINALIZED, SETTLEMENT, REMINDER, COMMENT,
        COMMENT_MENTION, CHAT_MENTION)

    /** Same code points as the server's `v_ws` list (Unicode White_Space). */
    private val WHITESPACE: Set<Int> = (listOf(9, 10, 11, 12, 13, 32, 133, 160, 5760, 8232, 8233, 8239, 8287, 12288) + (8192..8202)).toSet()

    private val AMOUNT = Regex("-?[0-9]+(\\.[0-9]+)?")

    private fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    /** The localized sentence, or null = show the row's English `message`. */
    fun text(kind: String?, params: JsonObject?, strings: StringLookup = AppStrings::get): String? {
        if (kind == null || kind !in KNOWN_KINDS || params == null || "sender" !in params) return null
        val who = firstName(params.string("sender"), strings)
        val description = params.string("description")
        val group = params.string("group_name")
        val amount = params.string("amount")?.takeIf { AMOUNT.matches(it) }?.let(::BigDecimal)
        val currency = params.string("currency")?.let { code -> Currency.entries.firstOrNull { it.code == code } }
        val direct = (params["is_direct"] as? JsonPrimitive)?.let { !it.isString && it.content == "true" } ?: false

        return when (kind) {
            EXPENSE_ADDED -> {
                if (description == null || amount == null || currency == null) return null
                strings(R.string.n_added_n2_your_share_is_n3, arrayOf(who, description, Money.format(amount, currency)))
            }
            EXPENSE_PENDING_ADDED -> {
                if (description == null || amount == null || currency == null) return null
                strings(R.string.n_added_n2_pending_your_share_will_be_about_n3, arrayOf(who, description, Money.format(amount, currency)))
            }
            EXPENSE_FINALIZED -> {
                if (description == null || amount == null || currency == null) return null
                val money = Money.format(amount, currency)
                // "(quoted …)" only when the share changed; an unusable old amount just leaves it out.
                val quoted = params.string("old_amount")?.takeIf { AMOUNT.matches(it) }?.let { Money.format(BigDecimal(it), currency) }
                if (quoted != null && quoted != money) strings(R.string.n_finalized_n2_your_share_is_n3_quoted_4, arrayOf(who, description, money, quoted))
                else strings(R.string.n_finalized_n2_your_share_is_n3, arrayOf(who, description, money))
            }
            SETTLEMENT, REMINDER -> {
                if (amount == null || currency == null || (!direct && group == null)) return null
                val money = Money.format(amount, currency)
                val id = when {
                    kind == SETTLEMENT && direct -> R.string.n_posted_a_settlement_payment_of_n2_with_you
                    kind == SETTLEMENT -> R.string.n_posted_a_settlement_payment_of_n2_with_you_in_n3
                    direct -> R.string.n_sent_a_friendly_reminder_you_owe_n2
                    else -> R.string.n_sent_a_friendly_reminder_you_owe_n2_in_n3
                }
                strings(id, if (direct) arrayOf(who, money) else arrayOf(who, money, group))
            }
            COMMENT_MENTION -> {
                val preview = params.string("preview")
                if (description == null || preview == null) return null
                strings(R.string.n_mentioned_you_on_n2_n3, arrayOf(who, description, preview))
            }
            CHAT_MENTION -> {
                val preview = params.string("preview")
                if (group == null || preview == null) return null
                strings(R.string.n_mentioned_you_in_n2_n3, arrayOf(who, group, preview))
            }
            else -> { // comment
                val preview = params.string("preview")
                if (description == null || preview == null) return null
                strings(R.string.n_commented_on_n2_n3, arrayOf(who, description, preview))
            }
        }
    }

    /** By kind when it is one we know, else by type as before ("Update" for anything else). */
    fun title(kind: String?, type: String, strings: StringLookup = AppStrings::get): String = when (if (kind in KNOWN_KINDS) kind else type) {
        EXPENSE_ADDED, EXPENSE_PENDING_ADDED, "expense" -> strings(R.string.new_expense, emptyArray())
        EXPENSE_FINALIZED -> strings(R.string.expense_finalized, emptyArray())
        SETTLEMENT -> strings(R.string.payment_received, emptyArray())
        REMINDER -> strings(R.string.payment_reminder, emptyArray())
        COMMENT -> strings(R.string.new_comment, emptyArray())
        COMMENT_MENTION, CHAT_MENTION -> strings(R.string.new_mention, emptyArray())
        else -> strings(R.string.update, emptyArray())
    }

    fun emoji(kind: String?, type: String): String = when (if (kind in KNOWN_KINDS) kind else type) {
        EXPENSE_ADDED, EXPENSE_PENDING_ADDED, "expense" -> "🧾"
        EXPENSE_FINALIZED -> "✅"
        SETTLEMENT -> "💸"
        REMINDER -> "🔔"
        COMMENT -> "💬"
        COMMENT_MENTION, CHAT_MENTION -> "@"
        else -> "ℹ️"
    }

    /** {1}: first word of the sender's name; exactly "Deleted user" -> localized; null or blank -> "Someone". */
    internal fun firstName(sender: String?, strings: StringLookup): String {
        if (sender == DELETED_USER_NAME) return strings(R.string.deleted_user, emptyArray())
        return sender?.let(::firstWord) ?: strings(R.string.someone, emptyArray())
    }

    private fun firstWord(s: String): String? {
        val out = StringBuilder()
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            i += Character.charCount(cp)
            if (cp in WHITESPACE) {
                if (out.isNotEmpty()) break
            } else {
                out.appendCodePoint(cp)
            }
        }
        return out.takeIf { it.isNotEmpty() }?.toString()
    }
}
