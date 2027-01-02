package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.addexpense.ExpenseMath.SplitMode
import java.math.BigDecimal

/** "Add again": a new expense filled in from an existing one (specs/duplicate-expense.md). */
object ExpenseCopy {
    /** The expense being copied, as saved. */
    data class Source(
        val description: String, val amount: BigDecimal, val currency: Currency, val paidBy: String?,
        val category: String, val pending: Boolean, val shares: List<Pair<String, BigDecimal>>,
        val note: String = "",
        /** Two or more; empty when [paidBy] paid it all. */
        val payers: List<ExpensePayer> = emptyList(),
    )

    /** [involved] is in member order; [customUnits] (minor units) is null for an equal split. */
    data class Form(val payer: String?, val involved: List<String>, val customUnits: Map<String, Long>?)

    /** Rules 3-4 (shared/fixtures/duplicateExpense.json): payer and split, given the group's [members] now. */
    fun form(payer: String?, shares: List<Pair<String, Long>>, members: List<String>, me: String?): Form {
        val copiedPayer = payer?.takeIf { it in members } ?: me ?: members.firstOrNull()
        val owed = shares.filter { it.second > 0 }
        val units = owed.toMap()
        val involved = members.filter { it in units }
        return when {
            involved.isEmpty() -> Form(copiedPayer, members, null)
            // Judged on everyone's shares, people who left included: 50 / 25 / 25 stays custom without the 50.
            ExpenseMath.looksEqual(owed.map { it.second }) -> Form(copiedPayer, involved, null)
            else -> Form(copiedPayer, involved, units.filterKeys { it in members })
        }
    }

    /** Rule 3: several payers are kept only while all of them are still members. */
    fun keepsPayers(payers: List<String>, members: List<String>): Boolean = payers.size > 1 && members.containsAll(payers)

    /** Rule 2. The saved rate, receipt photo and repeat aren't copied. */
    fun fill(state: AddExpenseUiState, source: Source, me: String?): AddExpenseUiState {
        val currency = source.currency
        // Rule 3: a deleted account counts as someone who left.
        val active = state.members.filterNot { it.isDeletedUser }.map { it.id }
        val form = form(source.paidBy, source.shares.map { (id, amount) -> id to amount.movePointRight(currency.decimals).toLong() }, active, me)
        val payers = source.payers.takeIf { p -> keepsPayers(p.map { it.userId }, active) }.orEmpty()
        return state.copy(
            description = source.description, amount = ExpenseMath.text(source.amount, currency), currency = currency,
            paidBy = form.payer, category = source.category, categoryPicked = true,
            involved = form.involved.toSet(),
            mode = if (form.customUnits == null) SplitMode.EQUAL else SplitMode.CUSTOM,
            custom = form.customUnits.orEmpty().mapValues { ExpenseMath.text(ExpenseMath.decimal(it.value, currency), currency) },
            pending = source.pending, note = source.note,
            severalPayers = payers.isNotEmpty(),
            payerAmounts = payers.associate { it.userId to ExpenseMath.text(it.amount, currency) },
        )
    }
}
