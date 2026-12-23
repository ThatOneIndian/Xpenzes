package com.hoshizora.xpenzes.feature.widget

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneId

/** What the user owes and is owed, in the home currency. */
data class BalanceTotals(val owed: BigDecimal, val owe: BigDecimal, val currency: Currency)

/** The totals the widget shows and when they were loaded (specs/balance-widget.md rule 2). */
data class BalanceSnapshot(val totals: BalanceTotals, val updatedAt: Instant) {
    /** Money is stored as text so it never passes through Double. */
    fun encode(): String = Json.encodeToString(
        Stored.serializer(),
        Stored(totals.owed.toPlainString(), totals.owe.toPlainString(), totals.currency.code, updatedAt.toEpochMilli()),
    )

    /** Rule 6: today shows a time, any other day a date. */
    fun isFromToday(now: Instant, zone: ZoneId): Boolean =
        updatedAt.atZone(zone).toLocalDate() == now.atZone(zone).toLocalDate()

    @Serializable
    private data class Stored(val owed: String, val owe: String, val currency: String, val updatedAt: Long)

    companion object {
        /** null when nothing is saved or it can't be read. */
        fun decode(text: String?): BalanceSnapshot? = runCatching {
            val stored = Json.decodeFromString(Stored.serializer(), text ?: return null)
            BalanceSnapshot(
                BalanceTotals(
                    owed = Money.parse(stored.owed) ?: return null,
                    owe = Money.parse(stored.owe) ?: return null,
                    currency = Currency.entries.firstOrNull { it.code == stored.currency } ?: return null,
                ),
                Instant.ofEpochMilli(stored.updatedAt),
            )
        }.getOrNull()
    }
}

/** Where the snapshot is kept: private preferences in the app, a variable in tests. */
interface SnapshotStorage {
    var text: String?
}

/**
 * Saves the snapshot (rules 3-5). Every [clear] bumps a generation, so an update that was still
 * loading at sign-out can't bring the old totals back.
 */
class BalanceSnapshotStore(private val storage: SnapshotStorage) {
    private var generation = 0

    @get:Synchronized
    val snapshot: BalanceSnapshot? get() = BalanceSnapshot.decode(storage.text)

    @Synchronized
    fun save(totals: BalanceTotals, at: Instant = Instant.now()) {
        storage.text = BalanceSnapshot(totals, at).encode()
    }

    @Synchronized
    fun clear() {
        generation++
        storage.text = null
    }

    /** Loads and saves; a failure or a sign-out meanwhile keeps things as they are. True when saved. */
    suspend fun refresh(fetch: suspend () -> BalanceTotals): Boolean {
        val started = synchronized(this) { generation }
        val totals = try {
            fetch()
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            return false
        }
        return synchronized(this) {
            (generation == started).also { if (it) save(totals) }
        }
    }
}
