package com.hoshizora.xpenzes.feature.balances

import android.app.Application
import android.content.Context
import androidx.core.content.edit
import androidx.lifecycle.AndroidViewModel
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExchangeRateService
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.core.money.RatesToUsd
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.math.BigDecimal
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

data class Prefs(
    val homeCurrency: Currency = Currency.USD,
    val rates: RatesToUsd = RatesToUsd.FALLBACK,
    val loadedFor: String? = null,
) {
    /**
     * Converts an amount (null currency = USD) to the home currency at today's rate. Only for new
     * amounts (e.g. pre-filling "Charged to card"); past expenses and debts use [converter].
     */
    fun toHome(amount: BigDecimal, currency: Currency?): BigDecimal = rates.convert(amount, currency, homeCurrency)

    /** Saved-rate conversion for past expenses and debts (specs/balances.md rule 4). */
    val converter: HomeConverter get() = HomeConverter(homeCurrency, rates)
}

/** Home currency and today's rates (specs/balances.md rules 4-6). Activity-scoped. */
class PrefsViewModel(app: Application) : AndroidViewModel(app) {
    private val rateService = ExchangeRateService()
    private val store = app.getSharedPreferences("xpenzes_prefs", Context.MODE_PRIVATE)
    private val _prefs = MutableStateFlow(Prefs())
    val prefs: StateFlow<Prefs> = _prefs.asStateFlow()

    @Serializable
    private data class HomeRow(@SerialName("home_currency") val homeCurrency: String? = null)

    private fun save(userId: String) = _prefs.value.let { p ->
        store.edit { putString(SavedPrefs.KEY, SavedPrefs.of(userId, p.homeCurrency, p.rates).encode()) }
    }

    /** Rule 7: this account's last currency and rates until the new ones arrive; another account starts from the defaults. */
    fun restore(userId: String) {
        if (_prefs.value.loadedFor != userId) {
            _prefs.value = SavedPrefs.decode(store.getString(SavedPrefs.KEY, null), userId)
                ?.let { Prefs(Currency.of(it.currency), it.ratesToUsd()) } ?: Prefs()
        }
    }

    suspend fun load(userId: String) = coroutineScope {
        restore(userId)
        val rates = async { rateService.todaysRatesOrNull() }
        val row = runCatching {
            Backend.client.from("profiles").select(Columns.list("home_currency")) {
                filter { eq("id", userId) }
            }.decodeSingleOrNull<HomeRow>()
        }.getOrNull()
        val fresh = rates.await()
        // Currency and rates change together: a new currency at old rates shows wrong totals.
        _prefs.update {
            // Unreadable (offline): keep the last known currency, and the last known rates.
            val home = if (row != null) Currency.of(row.homeCurrency) else it.homeCurrency
            it.copy(homeCurrency = home, rates = fresh ?: it.rates, loadedFor = userId)
        }
        if (row != null) save(userId)
    }

    /** Optimistic; rolls back if the update fails or changes 0 rows (rule 6). */
    suspend fun setHomeCurrency(currency: Currency, userId: String) {
        val previous = _prefs.value.homeCurrency
        _prefs.update { it.copy(homeCurrency = currency) }
        try {
            val rows = Backend.client.from("profiles").update(mapOf("home_currency" to currency.code)) {
                filter { eq("id", userId) }
                select(Columns.list("home_currency"))
            }.decodeList<HomeRow>()
            check(rows.isNotEmpty()) { str(R.string.your_home_currency_could_not_be_saved) }
            save(userId)
        } catch (e: Throwable) {
            _prefs.update { it.copy(homeCurrency = previous) }
            throw e
        }
    }
}

/** What [PrefsViewModel] remembers on this device. Rates are kept as text, never as Double. */
@Serializable
internal data class SavedPrefs(val user: String, val currency: String, val rates: Map<String, String>) {
    fun ratesToUsd(): RatesToUsd =
        Currency.entries.fold(RatesToUsd.FALLBACK) { acc, c -> acc.with(c, Money.parse(rates[c.code])) }

    fun encode(): String = Json.encodeToString(serializer(), this)

    companion object {
        const val KEY = "last"

        fun of(userId: String, home: Currency, rates: RatesToUsd) =
            SavedPrefs(userId, home.code, rates.values.entries.associate { it.key.code to it.value.toPlainString() })

        /** null when nothing is saved for this account. */
        fun decode(text: String?, userId: String): SavedPrefs? =
            text?.let { runCatching { Json.decodeFromString(serializer(), it) }.getOrNull() }?.takeIf { it.user == userId }
    }
}
