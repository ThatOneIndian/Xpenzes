package com.hoshizora.xpenzes.feature.balances

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExchangeRateService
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
class PrefsViewModel(private val rateService: ExchangeRateService = ExchangeRateService()) : ViewModel() {
    private val _prefs = MutableStateFlow(Prefs())
    val prefs: StateFlow<Prefs> = _prefs.asStateFlow()

    @Serializable
    private data class HomeRow(@SerialName("home_currency") val homeCurrency: String? = null)

    suspend fun load(userId: String) = coroutineScope {
        val rates = async { rateService.todaysRates() }
        val row = runCatching {
            Backend.client.from("profiles").select(Columns.list("home_currency")) {
                filter { eq("id", userId) }
            }.decodeSingleOrNull<HomeRow>()
        }.getOrNull()
        _prefs.value = Prefs(Currency.of(row?.homeCurrency), rates.await(), userId)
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
        } catch (e: Throwable) {
            _prefs.update { it.copy(homeCurrency = previous) }
            throw e
        }
    }
}
