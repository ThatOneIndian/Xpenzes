package com.hoshizora.xpenzes.feature.addexpense

import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.math.BigDecimal

/**
 * specs/add-expense.md rule 18 (shared/fixtures/extraUnits.json): who takes the extra cent of an
 * uneven split next. [byCurrency] is, per currency code, how many minor units each member has paid
 * above (+) or below (-) their exact share in this group so far.
 */
data class ExtraUnits(private val byCurrency: Map<String, Map<String, BigDecimal>> = emptyMap()) {
    /** [ids] (in member order) with whoever is furthest behind first; ties keep their order. */
    fun turnOrder(ids: List<String>, currency: Currency): List<String> {
        val extras = byCurrency[currency.code] ?: return ids
        return ids.sortedBy { extras[it] ?: BigDecimal.ZERO }
    }

    companion object {
        @Serializable private data class Row(@SerialName("user_id") val userId: String, val currency: String, val extra: String)

        /** Best effort: without it (offline), the turn falls back to member order. An edited expense leaves itself out. */
        suspend fun load(groupId: String, excluding: Long? = null): ExtraUnits = try {
            ExtraUnits(Backend.client.postgrest.rpc("get_extra_units", buildJsonObject {
                put("p_group_id", groupId)
                put("p_exclude_expense_id", excluding)
            }).decodeList<Row>().groupBy { it.currency }.mapValues { (_, rows) -> rows.associate { it.userId to BigDecimal(it.extra) } })
        } catch (e: Throwable) {
            if (e is CancellationException) throw e
            ExtraUnits()
        }
    }
}

/** The equal shares of the expense being edited; kept while its people and total stay the same (rule 18.4). */
data class SavedEqualShares(val currency: Currency, val units: Map<String, Long>) {
    fun matches(involved: Set<String>, totalUnits: Long, currency: Currency): Boolean =
        currency == this.currency && involved == units.keys && totalUnits == units.values.sum()
}
