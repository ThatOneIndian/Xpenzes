package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.AmountExpression
import com.hoshizora.xpenzes.core.money.Money
import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

/**
 * Split math and validation for add/edit expense (specs/add-expense.md rules 1-5,
 * shared/fixtures/splitMath.json). Integer minor units and BigDecimal only.
 */
object ExpenseMath {
    enum class SplitMode { EQUAL, PERCENT, SHARES, CUSTOM }

    private val UNSIGNED_INPUT = Regex("[0-9.,]*")

    private val SHARE_INPUT = Regex("(?![-−])[0-9.,+−*×/÷() -]*")

    /** Rule 16: a custom share accepts maths too, but no leading minus (a share can't be negative). */
    fun isShareInput(text: String): Boolean = SHARE_INPUT.matches(text)

    /**
     * Keystrokes the %, tax and charged fields accept: digits and "." / ",". Android's
     * decimal keyboard has a "-" key; iOS's decimal pad doesn't, and none of these can be negative.
     */
    fun isUnsignedNumberInput(text: String): Boolean = UNSIGNED_INPUT.matches(text)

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

    /** Rule 3: base share each; the first `remainder` of [involved] (in turn order, rule 18) get one more. */
    fun equalShares(totalUnits: Long, involved: List<String>): Map<String, Long> {
        if (involved.isEmpty()) return emptyMap()
        val base = totalUnits / involved.size
        val remainder = totalUnits % involved.size
        return involved.mapIndexed { i, id -> id to base + if (i < remainder) 1 else 0 }.toMap()
    }

    sealed class ValidationError {
        abstract val title: String
        abstract val message: String
        data object MissingInfo : ValidationError() { override val title get() = str(R.string.missing_info); override val message get() = str(R.string.please_enter_a_description_and_an_amount) }
        data object InvalidAmount : ValidationError() { override val title get() = str(R.string.invalid_amount); override val message get() = str(R.string.please_enter_a_valid_positive_number_for_the_expense_amount) }
        data object InvalidTax : ValidationError() { override val title get() = str(R.string.invalid_tax); override val message get() = str(R.string.tax_must_be_a_number_from_0_to_100) }
        data class RoundsToZero(val currency: Currency) : ValidationError() {
            override val title get() = str(R.string.invalid_amount)
            override val message get() = str(R.string.that_amount_rounds_to_n_enter_a_larger_amount, Money.format(BigDecimal.ZERO, currency))
        }
        data object NegativeShare : ValidationError() { override val title get() = str(R.string.unbalanced_split); override val message get() = str(R.string.custom_amounts_cant_be_negative) }
        data object InvalidShare : ValidationError() { override val title get() = str(R.string.invalid_amount); override val message get() = str(R.string.custom_amounts_must_be_valid_numbers) }
        data object NoMembers : ValidationError() { override val title get() = str(R.string.no_members_selected); override val message get() = str(R.string.at_least_one_group_member_must_be_included_to_split_the_bill) }
        data class Unbalanced(val remaining: BigDecimal, val currency: Currency) : ValidationError() {
            override val title get() = str(R.string.unbalanced_split)
            override val message get() = str(R.string.the_custom_amounts_dont_add_up_to_the_total_remaining_n, Money.format(remaining, currency))
        }
        data object InvalidPercent : ValidationError() { override val title get() = str(R.string.invalid_percentage); override val message get() = str(R.string.percentages_must_be_numbers_from_0_to_100) }
        data object InvalidShareCount : ValidationError() { override val title get() = str(R.string.invalid_shares); override val message get() = str(R.string.shares_must_be_numbers_from_0_to_1000) }
        data object NoShares : ValidationError() { override val title get() = str(R.string.invalid_shares); override val message get() = str(R.string.at_least_one_person_needs_a_share_above_0) }
        data class UnbalancedPercent(val remaining: BigDecimal) : ValidationError() {
            override val title get() = str(R.string.unbalanced_split)
            override val message get() = str(R.string.the_percentages_dont_add_up_to_100_percent_remaining_n_perce, percentText(remaining))
            // Compare by value: 10 and 10.00 are the same remainder.
            override fun equals(other: Any?) = other is UnbalancedPercent && other.remaining.compareTo(remaining) == 0
            override fun hashCode() = remaining.stripTrailingZeros().hashCode()
        }
    }

    /**
     * The value of the amount field (rule 13) or a custom share (rule 16): a plain number as typed, or an expression's result rounded
     * to the currency's minor unit (what the field shows once it loses focus).
     */
    fun amount(text: String, currency: Currency): BigDecimal? =
        if (!AmountExpression.hasOperator(text)) Money.parseInput(text)
        else AmountExpression.evaluate(text)?.let { Money.round(it, currency) }

    /** Rule 13: what an expression becomes when the field loses focus; null = leave the text as is. */
    fun evaluatedText(text: String, currency: Currency): String? =
        if (!AmountExpression.hasOperator(text)) null else amount(text, currency)?.takeIf { it.signum() > 0 }?.let { text(it, currency) }

    /** Rule 16.3: like [evaluatedText] for a custom share, where a result of 0 is fine. */
    fun evaluatedShareText(text: String, currency: Currency): String? =
        if (!AmountExpression.hasOperator(text)) null else amount(text, currency)?.takeIf { it.signum() >= 0 }?.let { text(it, currency) }

    /** Subtotal minus entered custom amounts (blank = 0). */
    fun remaining(amountText: String, custom: Map<String, String>, involved: List<String>, currency: Currency): BigDecimal =
        (amount(amountText, currency) ?: BigDecimal.ZERO) - involved.fold(BigDecimal.ZERO) { acc, id -> acc + (amount(custom[id].orEmpty(), currency) ?: BigDecimal.ZERO) }

    /**
     * Rule 14, "Split remaining" in custom mode: what's left of the subtotal (whole minor units) goes
     * evenly to the involved members with a blank amount, or, when nobody is blank, on top of
     * everyone involved. Odd units go to the first of [involved] (rule 3). Returns the custom texts it
     * sets, or null when the button isn't offered.
     */
    fun splitRemaining(amountText: String, custom: Map<String, String>, involved: List<String>, currency: Currency): Map<String, String>? {
        if (involved.isEmpty()) return null
        val amount = amount(amountText, currency)?.takeIf { it.signum() > 0 } ?: return null
        val entered = mutableMapOf<String, BigDecimal>()
        for (id in involved) {
            val raw = custom[id]?.trim().orEmpty()
            if (raw.isEmpty()) continue
            entered[id] = amount(raw, currency)?.takeIf { it.signum() >= 0 } ?: return null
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

    // Rule 15, split by percentage

    private val HUNDRED = BigDecimal(100)

    /** Typed percentages: blank = absent (counts as 0); a number from 0 to 100; anything else -> null. */
    private fun percents(texts: Map<String, String>, involved: List<String>): Map<String, BigDecimal>? {
        val entered = mutableMapOf<String, BigDecimal>()
        for (id in involved) {
            val raw = texts[id]?.trim().orEmpty()
            if (raw.isEmpty()) continue
            entered[id] = Money.parseInput(raw)?.takeIf { it.signum() >= 0 && it <= HUNDRED } ?: return null
        }
        return entered
    }

    /** 100 minus the typed percentages (blank or invalid = 0). */
    fun remainingPercent(texts: Map<String, String>, involved: List<String>): BigDecimal =
        involved.fold(HUNDRED) { acc, id -> acc - (Money.parseInput(texts[id]) ?: BigDecimal.ZERO) }

    /**
     * Rule 15.1: the share shown beside each percentage. Until they add up to 100% that's simply
     * total × % (splitting by weight would stretch them to the whole total); at 100% null, so the
     * caller shows exactly what will be saved.
     */
    fun percentPreview(texts: Map<String, String>, involved: List<String>, totalUnits: Long, currency: Currency): Map<String, BigDecimal>? {
        if (remainingPercent(texts, involved).abs() <= BigDecimal("0.01")) return null
        val total = decimal(totalUnits, currency)
        return involved.associateWith { Money.round(total * (Money.parseInput(texts[it]) ?: BigDecimal.ZERO) / HUNDRED, currency) }
    }

    /** "33.33", "50", "-10": as few decimals as needed. */
    fun percentText(value: BigDecimal): String = value.stripTrailingZeros().toPlainString()

    /** Rule 15.4: like [splitRemaining], in hundredths of a percent out of 100%. */
    fun percentSplitRemaining(texts: Map<String, String>, involved: List<String>): Map<String, String>? {
        if (involved.isEmpty()) return null
        val entered = percents(texts, involved) ?: return null
        val left = entered.values.fold(HUNDRED) { acc, v -> acc - v }
        val units = left.movePointRight(2).setScale(0, RoundingMode.DOWN).toLong()
        if (units < 1) return null
        val blanks = involved.filter { it !in entered }
        val targets = blanks.ifEmpty { involved }
        val shares = equalShares(units, targets)
        return targets.associateWith { id -> percentText((entered[id] ?: BigDecimal.ZERO) + BigDecimal(shares[id] ?: 0).movePointLeft(2)) }
    }

    // Rule 17, split by shares

    private val MAX_SHARES = BigDecimal(1000)

    /**
     * One member's number of shares: blank = 1 (what the field's placeholder shows); a number from
     * 0 to 1000; anything else -> null.
     */
    fun shareCount(text: String?): BigDecimal? =
        if (text.isNullOrBlank()) BigDecimal.ONE
        else Money.parseInput(text)?.takeIf { it.signum() >= 0 && it <= MAX_SHARES }

    /** The involved members' shares added up (an invalid one counts as 0 until it's fixed). */
    fun totalShares(texts: Map<String, String>, involved: List<String>): BigDecimal =
        involved.fold(BigDecimal.ZERO) { acc, id -> acc + (shareCount(texts[id]) ?: BigDecimal.ZERO) }

    /** Tax % for the total: blank is 0 (null); 0..100 is used; anything else is invalid. */
    sealed interface Tax { data class Ok(val percent: BigDecimal?) : Tax; data object Invalid : Tax }
    fun taxPercent(taxText: String?): Tax {
        if (taxText.isNullOrBlank()) return Tax.Ok(null)
        val tax = Money.parseInput(taxText) ?: return Tax.Invalid
        return if (tax.signum() >= 0 && tax <= BigDecimal(100)) Tax.Ok(tax) else Tax.Invalid
    }

    /** Rule 1, in order. [taxText] is null when tax is off. */
    fun validate(description: String, amountText: String, involved: List<String>, mode: SplitMode,
                 custom: Map<String, String>, currency: Currency, taxText: String? = null,
                 percents: Map<String, String> = emptyMap(), shareCounts: Map<String, String> = emptyMap()): ValidationError? {
        if (description.isBlank() || amountText.isBlank()) return ValidationError.MissingInfo
        val amount = amount(amountText, currency)
        if (amount == null || amount.signum() <= 0) return ValidationError.InvalidAmount
        val tax = taxPercent(taxText) as? Tax.Ok ?: return ValidationError.InvalidTax
        if (totalUnits(amount, tax.percent, currency) < 1) return ValidationError.RoundsToZero(currency)
        if (involved.isEmpty()) return ValidationError.NoMembers
        if (mode == SplitMode.CUSTOM) {
            val nonBlank = involved.mapNotNull { custom[it]?.takeIf { t -> t.isNotBlank() } }
            val entered = nonBlank.map { amount(it, currency) ?: return ValidationError.InvalidShare }
            if (entered.any { it.signum() < 0 }) return ValidationError.NegativeShare
            val left = remaining(amountText, custom, involved, currency)
            // Nothing entered can't be split, even when the total is within the 0.01 tolerance.
            if (left.abs() > BigDecimal("0.01") || entered.none { it.signum() > 0 }) return ValidationError.Unbalanced(left, currency)
        }
        if (mode == SplitMode.PERCENT) {
            val entered = percents(percents, involved) ?: return ValidationError.InvalidPercent
            val left = entered.values.fold(HUNDRED) { acc, v -> acc - v }
            if (left.abs() > BigDecimal("0.01") || entered.values.none { it.signum() > 0 }) return ValidationError.UnbalancedPercent(left)
        }
        if (mode == SplitMode.SHARES) {
            if (involved.any { shareCount(shareCounts[it]) == null }) return ValidationError.InvalidShareCount
            if (totalShares(shareCounts, involved).signum() <= 0) return ValidationError.NoShares
        }
        return null
    }

    /**
     * Rule 5: a split row for every member, in member order; not involved = 0. Extra units go by
     * [turnOrder] (rule 18; member order without it); [savedEqual] is kept while it still fits.
     */
    fun splitsForSave(memberIds: List<String>, involved: Set<String>, mode: SplitMode, custom: Map<String, String>,
                      totalUnits: Long, currency: Currency, percents: Map<String, String> = emptyMap(),
                      shareCounts: Map<String, String> = emptyMap(), turnOrder: List<String> = memberIds,
                      savedEqual: SavedEqualShares? = null): List<Pair<String, BigDecimal>> {
        val inOrder = turnOrder.filter { it in involved }
        val units = when (mode) {
            SplitMode.EQUAL -> savedEqual?.takeIf { it.matches(inOrder.toSet(), totalUnits, currency) }?.units
                ?: equalShares(totalUnits, inOrder)
            SplitMode.CUSTOM -> splitUnitsByWeight(totalUnits, inOrder.map { it to (amount(custom[it].orEmpty(), currency) ?: BigDecimal.ZERO) })
            // Rule 15.3: the percentages are weights, so shares always sum to the total (tax included).
            SplitMode.PERCENT -> splitUnitsByWeight(totalUnits, inOrder.map { it to (Money.parseInput(percents[it]) ?: BigDecimal.ZERO) })
            // Rule 17.3: so are the numbers of shares.
            SplitMode.SHARES -> splitUnitsByWeight(totalUnits, inOrder.map { it to (shareCount(shareCounts[it]) ?: BigDecimal.ZERO) })
        }
        return memberIds.map { it to decimal(units[it] ?: 0, currency) }
    }

    /** Edit mode: shares within one minor unit of each other were an equal split. */
    fun looksEqual(shareUnits: List<Long>): Boolean =
        shareUnits.isNotEmpty() && shareUnits.max() - shareUnits.min() <= 1

    /**
     * specs/pending-expenses.md rule 5.3 (shared/fixtures/pendingExpense.json): shares when a pending
     * expense is finalized at [finalTotalUnits]. Non-zero shares within one unit of each other were an
     * equal split, so split equally again (unchanged when the total is); otherwise the old shares are
     * the weights. Members at 0 stay at 0. Extra units go by [turnOrder] (add-expense.md rule 18).
     */
    fun finalizeShares(oldShares: List<Pair<String, Long>>, finalTotalUnits: Long,
                       turnOrder: List<String> = oldShares.map { it.first }): Map<String, Long> {
        val old = oldShares.toMap()
        val involved = turnOrder.mapNotNull { id -> old[id]?.takeIf { it > 0 }?.let { id to it } }
        val shares = if (involved.sumOf { it.second } == finalTotalUnits) old
            else if (looksEqual(involved.map { it.second })) equalShares(finalTotalUnits, involved.map { it.first })
            else splitUnitsByWeight(finalTotalUnits, involved.map { it.first to BigDecimal(it.second) })
        return oldShares.associate { (id, _) -> id to (shares[id] ?: 0L) }
    }

    /** Fixed-decimal text for a field ("10.00", "1000"). */
    fun text(value: BigDecimal, currency: Currency): String = Money.round(value, currency).toPlainString()
}
