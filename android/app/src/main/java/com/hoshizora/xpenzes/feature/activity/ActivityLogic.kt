package com.hoshizora.xpenzes.feature.activity

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money

/** Pure rules for the activity sheet: sentences (rule 4), edit details (rule 5), paging. Built when shown. */
object ActivityLogic {
    const val PAGE_SIZE = 50
    private const val DELETED_USER = "Deleted user"

    /** First word; missing profile or exactly "Deleted user" -> localized; blank -> "Unknown member"; no id -> "Someone". */
    fun name(person: ActivityPerson?, id: String?): String {
        if (person == null) return str(if (id == null) R.string.someone else R.string.deleted_user)
        if (person.fullName == DELETED_USER) return str(R.string.deleted_user)
        return person.fullName?.trim()?.split(Regex("\\s+"))?.firstOrNull()?.takeIf { it.isNotEmpty() } ?: str(R.string.unknown_member)
    }

    /** [Money.format], or "<amount> <CODE>" for an unsupported currency; null when the amount isn't a number. */
    fun money(text: String?, code: String?): String? {
        val amount = Money.parse(text) ?: return null
        val upper = (code ?: "USD").uppercase()
        val currency = Currency.entries.firstOrNull { it.code == upper } ?: return "${text!!.trim()} $upper"
        return Money.format(amount, currency)
    }

    fun sentence(e: ActivityEntry): String {
        val actor = name(e.actor, e.actorId)
        val desc = e.description ?: ""
        val total = money(e.amount, e.currency) ?: e.amount
        if (e.isSettlement) {
            val payer = name(e.payer, e.payerId)
            val recipient = name(e.recipient, e.recipientId)
            return when (e.action) {
                EDITED -> str(R.string.n_edited_a_payment_n2_paid_n3_4, actor, payer, recipient, total)
                DELETED -> str(R.string.n_deleted_a_payment_n2_paid_n3_4, actor, payer, recipient, total)
                else -> if (e.actorId != null && e.actorId == e.payerId) str(R.string.n_paid_n2_n3, payer, recipient, total)
                else str(R.string.n_recorded_that_n2_paid_n3_4, actor, payer, recipient, total)
            }
        }
        return when (e.action) {
            EDITED -> str(R.string.n_edited_n2, actor, desc)
            DELETED -> str(R.string.n_deleted_n2_n3, actor, desc, total)
            FINALIZED -> {
                val quoted = money(e.oldAmount, e.oldCurrency ?: e.currency)
                if (quoted != null && quoted != total) str(R.string.n_finalized_n2_at_n3_quoted_4, actor, desc, total, quoted)
                else str(R.string.n_finalized_n2_at_n3, actor, desc, total)
            }
            else -> when {
                e.isRecurring -> str(R.string.repeating_expense_n_was_added_n2, desc, total)
                e.isPending -> str(R.string.n_added_n2_pending_about_n3, actor, desc, total)
                else -> str(R.string.n_added_n2_n3, actor, desc, total)
            }
        }
    }

    /** Rule 5: one line per change, fixed order; edits only. */
    fun details(e: ActivityEntry): List<String> {
        if (e.action != EDITED) return emptyList()
        val c = e.changes.toSet()
        val lines = mutableListOf<String>()
        if ("amount" in c || "currency" in c) {
            val old = money(e.oldAmount, e.oldCurrency ?: e.currency)
            val new = money(e.amount, e.currency)
            if (old != null && new != null) lines += str(R.string.amount_n_n2, old, new)
        }
        if ("description" in c) e.oldDescription?.let { lines += str(R.string.renamed_from_n, it) }
        if ("payer" in c) lines += str(R.string.payer_changed)
        if ("split" in c) lines += str(R.string.split_changed)
        if ("category" in c) lines += str(R.string.category_changed)
        if ("receipt" in c) lines += str(R.string.receipt_changed)
        if ("note" in c) lines += str(R.string.note_changed)
        return lines
    }

    enum class Icon { Added, Edited, Deleted, Finalized, Settlement }

    fun icon(e: ActivityEntry): Icon = when {
        e.isSettlement -> Icon.Settlement
        e.action == EDITED -> Icon.Edited
        e.action == DELETED -> Icon.Deleted
        e.action == FINALIZED -> Icon.Finalized
        else -> Icon.Added
    }

    /** Appends a page, skipping ids already shown. */
    fun merge(current: List<ActivityEntry>, page: List<ActivityEntry>): List<ActivityEntry> {
        val seen = current.mapTo(HashSet()) { it.id }
        return current + page.filter { it.id !in seen }
    }

    const val EDITED = "edited"
    const val DELETED = "deleted"
    const val FINALIZED = "finalized"
}
