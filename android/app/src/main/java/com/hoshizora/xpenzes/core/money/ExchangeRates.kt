package com.hoshizora.xpenzes.core.money

import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.math.BigDecimal
import java.math.MathContext
import java.net.HttpURLConnection
import java.net.URL

/** Today's rates (specs/balances.md rule 5): live service, then fx_rates, then estimates. */
class ExchangeRateService {
    suspend fun todaysRates(): RatesToUsd = todaysRatesOrNull() ?: RatesToUsd.FALLBACK

    /** null when neither service could be read. */
    suspend fun todaysRatesOrNull(): RatesToUsd? =
        runCatching { liveRates() }.getOrNull() ?: runCatching { savedRates() }.getOrNull()

    private suspend fun liveRates(): RatesToUsd = withContext(Dispatchers.IO) {
        val connection = URL(LIVE_URL).openConnection() as HttpURLConnection
        connection.connectTimeout = 8_000
        connection.readTimeout = 8_000
        try {
            parseLive(connection.inputStream.bufferedReader().use { it.readText() })
        } finally {
            connection.disconnect()
        }
    }

    private suspend fun savedRates(): RatesToUsd {
        // Read numerics as raw JSON text so rates never pass through Double.
        val rows = Backend.client.from("fx_rates").select(Columns.list("currency", "rate_to_usd"))
            .decodeList<JsonObject>()
        return rows.fold(RatesToUsd.FALLBACK) { rates, row ->
            val code = row["currency"]?.jsonPrimitive?.content
            val currency = Currency.entries.firstOrNull { it.code == code } ?: return@fold rates
            rates.with(currency, row["rate_to_usd"]?.jsonPrimitive?.content?.toBigDecimalOrNull())
        }
    }

    companion object {
        const val LIVE_URL = "https://open.er-api.com/v6/latest/USD"

        /** The service returns "units per 1 USD"; invert to "USD per unit". */
        fun parseLive(body: String): RatesToUsd {
            val json = Json.parseToJsonElement(body).jsonObject
            require(json["result"]?.jsonPrimitive?.content == "success") { "Rate service returned no rates" }
            val rates = json["rates"]?.jsonObject ?: error("Rate service returned no rates")
            return Currency.entries.fold(RatesToUsd.FALLBACK) { acc, currency ->
                val perUsd = rates[currency.code]?.jsonPrimitive?.content?.toBigDecimalOrNull()
                if (perUsd == null || perUsd.signum() <= 0) acc
                else acc.with(currency, BigDecimal.ONE.divide(perUsd, MathContext.DECIMAL128))
            }
        }
    }
}
