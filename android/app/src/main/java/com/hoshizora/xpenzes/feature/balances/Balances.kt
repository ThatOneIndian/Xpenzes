@file:UseSerializers(BigDecimalAsText::class)

package com.hoshizora.xpenzes.feature.balances

import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.BigDecimalAsText
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.UseSerializers
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.JsonNull
import java.math.BigDecimal

/** One open debt between two people in a group, from the get_pair_debts RPC. Serializable for specs/saved-data.md. */
@Serializable
data class PairDebt(
    val groupId: String,
    val debtorId: String,
    val creditorId: String,
    /** null when several currencies are mixed; then [amount] is in USD. */
    val currency: Currency?,
    val amount: BigDecimal,
    val amountUsd: BigDecimal,
    /** Open net per original currency, from the debtor's side. */
    val breakdown: Map<Currency, BigDecimal>,
) {
    val amountCurrency: Currency get() = currency ?: Currency.USD
}

/** The RPC row as sent: money is text so it never passes through Double. */
@Serializable
data class PairDebtRow(
    @SerialName("group_id") val groupId: String,
    @SerialName("debtor_id") val debtorId: String,
    @SerialName("creditor_id") val creditorId: String,
    val currency: String? = null,
    val amount: String,
    @SerialName("amount_usd") val amountUsd: String? = null,
    val breakdown: Map<String, String>? = null,
) {
    fun toDebt(): PairDebt {
        val amount = Money.parse(amount) ?: error("Bad amount '$amount'")
        return PairDebt(
            groupId = groupId,
            debtorId = debtorId,
            creditorId = creditorId,
            currency = currency?.let(Currency::of),
            amount = amount,
            amountUsd = Money.parse(amountUsd) ?: amount,
            breakdown = breakdown.orEmpty().mapNotNull { (code, value) ->
                Money.parse(value)?.let { Currency.of(code) to it }
            }.toMap(),
        )
    }
}

object BalancesApi {
    /** Open debts in the caller's groups (all of them when [groupIds] is null). */
    suspend fun pairDebts(groupIds: List<String>? = null): List<PairDebt> {
        val params = buildJsonObject {
            if (groupIds == null) put("p_group_ids", JsonNull)
            else putJsonArray("p_group_ids") { groupIds.forEach { add(kotlinx.serialization.json.JsonPrimitive(it)) } }
        }
        return Backend.client.postgrest.rpc("get_pair_debts", params).decodeList<PairDebtRow>().map { it.toDebt() }
    }
}

/** One person's totals in their home currency (specs/balances.md rule 4). */
data class BalanceSummary(
    val owed: BigDecimal = BigDecimal.ZERO,
    val owe: BigDecimal = BigDecimal.ZERO,
    val netByGroup: Map<String, BigDecimal> = emptyMap(),
) {
    companion object {
        private val THRESHOLD = BigDecimal("0.005")

        /**
         * Groups are netted first: owed €10 and owing €4 in one group counts as owed €6.
         * [value] is a debt's worth in the home currency ([HomeConverter.value]: saved rates).
         */
        fun summarize(debts: List<PairDebt>, userId: String, value: (PairDebt) -> BigDecimal): BalanceSummary {
            val net = mutableMapOf<String, BigDecimal>()
            debts.filter { it.creditorId == userId || it.debtorId == userId }.forEach { d ->
                val value = value(d)
                net[d.groupId] = (net[d.groupId] ?: BigDecimal.ZERO) + if (d.creditorId == userId) value else value.negate()
            }
            var owed = BigDecimal.ZERO
            var owe = BigDecimal.ZERO
            net.values.forEach { v ->
                if (v > THRESHOLD) owed += v else if (v < THRESHOLD.negate()) owe += v.negate()
            }
            return BalanceSummary(owed, owe, net)
        }
    }
}

/** One person's net with the user across every group (specs/home.md rule 5). + = they owe the user. */
data class PersonNet(val id: String, val net: BigDecimal, val groupCount: Int)

object PeopleNet {
    /**
     * Rule 5: sums each open debt between the user and someone else, whatever the group, at its
     * home-currency value (the same [value] as the totals). Rows under half a minor unit of the home
     * currency are dropped; biggest first, ties by person id. The totals above stay group-netted.
     */
    fun byPerson(debts: List<PairDebt>, userId: String, home: Currency, value: (PairDebt) -> BigDecimal): List<PersonNet> {
        val net = mutableMapOf<String, BigDecimal>()
        val groups = mutableMapOf<String, MutableSet<String>>()
        debts.filter { it.creditorId == userId || it.debtorId == userId }.forEach { d ->
            val other = if (d.creditorId == userId) d.debtorId else d.creditorId
            if (other == userId) return@forEach
            val amount = value(d)
            net[other] = (net[other] ?: BigDecimal.ZERO) + if (d.creditorId == userId) amount else amount.negate()
            groups.getOrPut(other) { mutableSetOf() } += d.groupId
        }
        val threshold = BigDecimal("0.5").movePointLeft(home.decimals)
        return net.filter { it.value.abs() >= threshold }
            .map { PersonNet(it.key, it.value, groups[it.key]?.size ?: 0) }
            .sortedWith(compareByDescending<PersonNet> { it.net.abs() }.thenBy { it.id })
    }
}
