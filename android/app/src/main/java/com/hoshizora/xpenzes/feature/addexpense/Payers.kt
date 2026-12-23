package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.math.BigDecimal

/** What one of several payers paid (specs/multiple-payers.md). */
data class ExpensePayer(val userId: String, val amount: BigDecimal)

/** One entry of `expenses.payers`. The amount is text, so it never passes through Double. */
@Serializable
data class PayerRow(@SerialName("user_id") val userId: String, @SerialName("amount_paid") val amount: String) {
    companion object {
        /** Empty for an expense with one payer. */
        fun parse(rows: List<PayerRow>?): List<ExpensePayer> =
            rows.orEmpty().mapNotNull { r -> Money.parse(r.amount)?.let { ExpensePayer(r.userId, it) } }
    }
}

/** Several people paying for one expense: rules 2-3, shared/fixtures/payers.json. */
object Payers {
    sealed interface Result
    /** [payers] is empty when one person paid it all. */
    data class Ok(val paidBy: String, val payers: List<ExpensePayer>) : Result
    data object Invalid : Result
    data class Unbalanced(val remaining: BigDecimal) : Result

    /** Typed amounts in minor units, members in group order (blank = 0); null if one isn't valid. */
    private fun units(texts: Map<String, String>, memberIds: List<String>, currency: Currency): List<Pair<String, BigDecimal>>? =
        memberIds.map { id ->
            val raw = texts[id].orEmpty()
            val value = if (raw.isBlank()) BigDecimal.ZERO else Money.parseInput(raw) ?: return null
            if (value.signum() < 0) return null
            id to Money.round(value, currency)
        }

    /** What's left of the total for the line under the fields; invalid amounts count as 0. */
    fun remaining(texts: Map<String, String>, memberIds: List<String>, total: BigDecimal, currency: Currency): BigDecimal =
        memberIds.fold(total) { acc, id ->
            acc - Money.round(Money.parseInput(texts[id])?.max(BigDecimal.ZERO) ?: BigDecimal.ZERO, currency)
        }

    fun resolve(texts: Map<String, String>, memberIds: List<String>, total: BigDecimal, currency: Currency): Result {
        val entered = units(texts, memberIds, currency) ?: return Invalid
        val left = entered.fold(total) { acc, (_, v) -> acc - v }
        val payers = entered.filter { it.second.signum() > 0 }.map { (id, v) -> ExpensePayer(id, v) }
        // maxByOrNull keeps the first of equals: ties go to the earlier member.
        val main = payers.maxByOrNull { it.amount }
        if (left.signum() != 0 || main == null) return Unbalanced(left)
        return Ok(main.userId, if (payers.size > 1) payers else emptyList())
    }

    /** (title, message) for a result that can't be saved. */
    fun alert(result: Result, currency: Currency): Pair<String, String>? = when (result) {
        is Ok -> null
        Invalid -> str(R.string.check_who_paid) to str(R.string.paid_amounts_must_be_valid_numbers)
        is Unbalanced -> str(R.string.check_who_paid) to
            str(R.string.the_amounts_paid_dont_add_up_to_the_total_remaining_n, Money.format(result.remaining, currency))
    }
}
