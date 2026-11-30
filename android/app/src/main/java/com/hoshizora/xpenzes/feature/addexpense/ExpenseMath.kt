package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.AmountExpression
import com.hoshizora.xpenzes.core.money.Money
import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode

/**
 * Split math and validation for add/edit expense (specs/add-expense.md rules 1-5,
 * shared/fixtures/splitMath.json). Integer minor units and BigDecimal only.
 */
object ExpenseMath {
    enum class SplitMode { EQUAL, CUSTOM }

    /**
     * Splits [totalUnits] across ids in proportion to their weights: floor each share, then give
     * leftover units to the largest fractional remainders; ties go to the earlier entry.
     * Negative weights count as 0. All zeros if the total or the weight sum is not positive.
     */
    fun splitUnitsByWeight(totalUnits: Long, weights: List<Pair<String, BigDecimal>>): Map<String, Long> {
        val clamped = weights.map { (id, w) -> id to w.max(BigDecimal.ZERO) }
        val sum = clamped.fold(BigDecimal.ZERO) { acc, (_, w) -> acc + w }
        if (sum.signum() <= 0 || totalUnits <= 0) return clamped.associate { it.first to 0L }

        val units = LongArray(clamped.size)
        val fractions = Array(clamped.size) { BigDecimal.ZERO }
        clamped.forEachIndexed { i, (_, w) ->
            val exact = BigDecimal(totalUnits).multiply(w).divide(sum, MathContext.DECIMAL128)
            val whole = exact.setScale(0, RoundingMode.FLOOR)
            units[i] = whole.longValueExact()
            fractions[i] = exact - whole
        }
        var leftover = totalUnits - units.sum()
        // Stable sort: equal fractions keep list order, so ties go to the earlier member.
        val order = clamped.indices.sortedWith(compareByDescending<Int> { fractions[it] })
        var i = 0
        while (leftover > 0) {
            units[order[i % order.size]] += 1
            leftover -= 1
            i++
        }
        return clamped.mapIndexed { idx, (id, _) -> id to units[idx] }.toMap()
    }

    fun factor(currency: Currency): BigDecimal = BigDecimal.TEN.pow(currency.decimals)

    /** Rule 2: total units = round((amount x (1 + tax%/100)) x factor), half away from zero. */
    fun totalUnits(amount: BigDecimal, taxPercent: BigDecimal?, currency: Currency): Long {
        val multiplier = BigDecimal.ONE + (taxPercent ?: BigDecimal.ZERO).divide(BigDecimal(100), MathContext.DECIMAL128)
        return (amount * multiplier * factor(currency)).setScale(0, RoundingMode.HALF_UP).longValueExact()
    }

    fun decimal(units: Long, currency: Currency): BigDecimal = BigDecimal(units).movePointLeft(currency.decimals)

    /** Rule 3: base share each; the first `remainder` involved members (list order) get one more. */
    fun equalShares(totalUnits: Long, involved: List<String>): Map<String, Long> {
        if (involved.isEmpty()) return emptyMap()
        val base = totalUnits / involved.size
        val remainder = totalUnits % involved.size
        return involved.mapIndexed { i, id -> id to base + if (i < remainder) 1 else 0 }.toMap()
    }

    sealed class ValidationError(val title: String) {
        abstract val message: String
        data object MissingInfo : ValidationError("Missing Info") { override val message = "Please enter a description and an amount." }
        data object InvalidAmount : ValidationError("Invalid Amount") { override val message = "Please enter a valid positive number for the expense amount." }
        data object InvalidTax : ValidationError("Invalid Tax") { override val message = "Tax must be a number from 0 to 100." }
        data class RoundsToZero(val currency: Currency) : ValidationError("Invalid Amount") {
            override val message get() = "That amount rounds to ${Money.format(BigDecimal.ZERO, currency)}. Enter a larger amount."
        }
        data object NegativeShare : ValidationError("Unbalanced Split") { override val message = "Custom amounts can't be negative." }
        data object InvalidShare : ValidationError("Invalid Amount") { override val message = "Custom amounts must be valid numbers." }
        data object NoMembers : ValidationError("No Members Selected") { override val message = "At least one group member must be included to split the bill." }
        data class Unbalanced(val remaining: BigDecimal, val currency: Currency) : ValidationError("Unbalanced Split") {
            override val message get() = "The custom amounts don't add up to the total. Remaining: ${Money.format(remaining, currency)}"
        }
    }

    /** Subtotal minus entered custom amounts (blank = 0). */
    /**
     * The amount field's value (rule 13): a plain number as typed, or an expression's result rounded
     * to the currency's minor unit (what the field shows once it loses focus).
     */
    fun amount(text: String, currency: Currency): BigDecimal? =
        if (!AmountExpression.hasOperator(text)) Money.parseInput(text)
        else AmountExpression.evaluate(text)?.let { Money.round(it, currency) }

    /** Rule 13: what an expression becomes when the field loses focus; null = leave the text as is. */
    fun evaluatedText(text: String, currency: Currency): String? =
        if (!AmountExpression.hasOperator(text)) null else amount(text, currency)?.takeIf { it.signum() > 0 }?.let { text(it, currency) }

    fun remaining(amountText: String, custom: Map<String, String>, involved: List<String>, currency: Currency): BigDecimal =
        (amount(amountText, currency) ?: BigDecimal.ZERO) - involved.fold(BigDecimal.ZERO) { acc, id -> acc + (Money.parseInput(custom[id]) ?: BigDecimal.ZERO) }

    /**
     * Rule 14, "Split remaining" in custom mode: what's left of the subtotal (whole minor units) goes
     * evenly to the involved members with a blank amount, or, when nobody is blank, on top of
     * everyone involved. Odd units go to the earlier members (rule 3). Returns the custom texts it
     * sets, or null when the button isn't offered.
     */
    fun splitRemaining(amountText: String, custom: Map<String, String>, involved: List<String>, currency: Currency): Map<String, String>? {
        if (involved.isEmpty()) return null
        val amount = amount(amountText, currency)?.takeIf { it.signum() > 0 } ?: return null
        val entered = mutableMapOf<String, BigDecimal>()
        for (id in involved) {
            val raw = custom[id]?.trim().orEmpty()
            if (raw.isEmpty()) continue
            entered[id] = Money.parseInput(raw)?.takeIf { it.signum() >= 0 } ?: return null
        }
        val left = entered.values.fold(amount) { acc, v -> acc - v }
        val units = left.movePointRight(currency.decimals).setScale(0, RoundingMode.DOWN).toLong()
        if (units < 1) return null
        val blanks = involved.filter { it !in entered }
        val targets = blanks.ifEmpty { involved }
        val shares = equalShares(units, targets)
        return targets.associateWith { id ->
            val value = (entered[id] ?: BigDecimal.ZERO) + decimal(shares[id] ?: 0, currency)
            // Keep any extra decimals the user typed rather than rounding their amount away.
            if (value.stripTrailingZeros().scale() <= currency.decimals) text(value, currency) else value.toPlainString()
        }
    }

    /** Tax % for the total: blank is 0 (null); 0..100 is used; anything else is invalid. */
    sealed interface Tax { data class Ok(val percent: BigDecimal?) : Tax; data object Invalid : Tax }
    fun taxPercent(taxText: String?): Tax {
        if (taxText.isNullOrBlank()) return Tax.Ok(null)
        val tax = Money.parseInput(taxText) ?: return Tax.Invalid
        return if (tax.signum() >= 0 && tax <= BigDecimal(100)) Tax.Ok(tax) else Tax.Invalid
    }

    /** Rule 1, in order. [taxText] is null when tax is off. */
    fun validate(description: String, amountText: String, involved: List<String>, mode: SplitMode,
                 custom: Map<String, String>, currency: Currency, taxText: String? = null): ValidationError? {
        if (description.isBlank() || amountText.isBlank()) return ValidationError.MissingInfo
        val amount = amount(amountText, currency)
        if (amount == null || amount.signum() <= 0) return ValidationError.InvalidAmount
        val tax = taxPercent(taxText) as? Tax.Ok ?: return ValidationError.InvalidTax
        if (totalUnits(amount, tax.percent, currency) < 1) return ValidationError.RoundsToZero(currency)
        if (involved.isEmpty()) return ValidationError.NoMembers
        if (mode == SplitMode.CUSTOM) {
            val nonBlank = involved.mapNotNull { custom[it]?.takeIf { t -> t.isNotBlank() } }
            val entered = nonBlank.map { Money.parseInput(it) ?: return ValidationError.InvalidShare }
            if (entered.any { it.signum() < 0 }) return ValidationError.NegativeShare
            val left = remaining(amountText, custom, involved, currency)
            // Nothing entered can't be split, even when the total is within the 0.01 tolerance.
            if (left.abs() > BigDecimal("0.01") || entered.none { it.signum() > 0 }) return ValidationError.Unbalanced(left, currency)
        }
        return null
    }

    /** Rule 5: a split row for every member, in member order; not involved = 0. */
    fun splitsForSave(memberIds: List<String>, involved: Set<String>, mode: SplitMode, custom: Map<String, String>,
                      totalUnits: Long, currency: Currency): List<Pair<String, BigDecimal>> {
        val inOrder = memberIds.filter { it in involved }
        val units = if (mode == SplitMode.EQUAL) equalShares(totalUnits, inOrder)
        else splitUnitsByWeight(totalUnits, inOrder.map { it to (Money.parseInput(custom[it]) ?: BigDecimal.ZERO) })
        return memberIds.map { it to decimal(units[it] ?: 0, currency) }
    }

    /** Edit mode: shares within one minor unit of each other were an equal split. */
    fun looksEqual(shareUnits: List<Long>): Boolean =
        shareUnits.isNotEmpty() && shareUnits.max() - shareUnits.min() <= 1

    /** Fixed-decimal text for a field ("10.00", "1000"). */
    fun text(value: BigDecimal, currency: Currency): String = Money.round(value, currency).toPlainString()
}
