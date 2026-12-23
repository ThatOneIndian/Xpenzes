package com.hoshizora.xpenzes.feature.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.text.format.DateFormat
import android.view.View
import android.widget.RemoteViews
import androidx.core.content.edit
import androidx.core.net.toUri
import com.hoshizora.xpenzes.MainActivity
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.URL_SCHEME
import com.hoshizora.xpenzes.core.l10n.LanguageStore
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExchangeRateService
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.balances.BalanceSummary
import com.hoshizora.xpenzes.feature.balances.BalancesApi
import com.hoshizora.xpenzes.feature.balances.HomeConverter
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.ZoneId
import java.util.Date

/** The home screen widget (specs/balance-widget.md): saves the totals and draws them. */
object BalanceWidget {
    /** Rule 8: what a tap on the widget opens. */
    const val HOME_URL = "$URL_SCHEME://home"
    private const val PREFS = "balance_widget"
    private const val KEY = "snapshot"

    @Volatile private var store: BalanceSnapshotStore? = null

    /** One per process: the generation inside it must be shared by everything that saves or clears. */
    private fun store(context: Context): BalanceSnapshotStore = store ?: synchronized(this) {
        store ?: BalanceSnapshotStore(PrefsStorage(context.applicationContext)).also { store = it }
    }

    /** Rule 3.1: Home loaded these totals. */
    fun save(context: Context, totals: BalanceTotals) {
        store(context).save(totals)
        render(context)
    }

    /** Rule 5: signed out. */
    fun clear(context: Context) {
        store(context).clear()
        render(context)
    }

    /** Rules 3.2, 3.3 and 4. Does nothing when no widget is placed: adding one triggers an update. */
    suspend fun refresh(context: Context) {
        if (widgetIds(context).isEmpty()) return
        if (store(context).refresh(::fetchTotals)) render(context)
    }

    /** Redraws every placed widget from the saved snapshot, in the app's language (rule 7). */
    fun render(context: Context) {
        val ids = widgetIds(context)
        if (ids.isEmpty()) return
        AppWidgetManager.getInstance(context).updateAppWidget(ids, views(context))
    }

    private fun widgetIds(context: Context): IntArray =
        AppWidgetManager.getInstance(context)
            ?.getAppWidgetIds(ComponentName(context, BalanceWidgetProvider::class.java)) ?: IntArray(0)

    private fun views(context: Context): RemoteViews {
        val text = LanguageStore.wrap(context.applicationContext)
        val snapshot = store(context).snapshot
        return RemoteViews(context.packageName, R.layout.widget_balance).apply {
            val balance = if (snapshot != null) View.VISIBLE else View.GONE
            setViewVisibility(R.id.widget_totals, balance)
            setViewVisibility(R.id.widget_updated, balance)
            setViewVisibility(R.id.widget_empty, if (snapshot == null) View.VISIBLE else View.GONE)
            setTextViewText(R.id.widget_empty, text.getString(R.string.open_xpenzes_to_see_your_balance))
            if (snapshot != null) {
                val totals = snapshot.totals
                setTextViewText(R.id.widget_owed_label, text.getString(R.string.you_are_owed))
                setTextViewText(R.id.widget_owe_label, text.getString(R.string.you_owe))
                setTextViewText(R.id.widget_owed_total, Money.format(totals.owed, totals.currency))
                setTextViewText(R.id.widget_owe_total, Money.format(totals.owe, totals.currency))
                setTextViewText(R.id.widget_updated, text.getString(R.string.updated_n, updatedText(text, snapshot)))
            }
            setOnClickPendingIntent(android.R.id.background, openHome(context))
        }
    }

    /** Rule 6: "3:45 PM" today (the phone's 12/24-hour setting), otherwise "Dec 8". */
    private fun updatedText(context: Context, snapshot: BalanceSnapshot): String {
        val date = Date.from(snapshot.updatedAt)
        if (snapshot.isFromToday(Instant.now(), ZoneId.systemDefault())) return DateFormat.getTimeFormat(context).format(date)
        val locale = context.resources.configuration.locales[0]
        return java.text.SimpleDateFormat(DateFormat.getBestDateTimePattern(locale, "MMMd"), locale).format(date)
    }

    private fun openHome(context: Context): PendingIntent = PendingIntent.getActivity(
        context, 0,
        Intent(Intent.ACTION_VIEW, HOME_URL.toUri(), context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    @Serializable
    private data class HomeCurrencyRow(@SerialName("home_currency") val homeCurrency: String? = null)

    /** Rule 1: the same totals as Home. Throws when signed out or when any part can't be loaded. */
    private suspend fun fetchTotals(): BalanceTotals = coroutineScope {
        val userId = signedInUserId() ?: error("Not signed in")
        val home = async {
            // No row (or no session) throws, so a failed read never becomes zeros.
            Backend.client.from("profiles").select(Columns.list("home_currency")) { filter { eq("id", userId) } }
                .decodeSingle<HomeCurrencyRow>().homeCurrency
        }
        val debts = async { BalancesApi.pairDebts() }
        val rates = async { ExchangeRateService().todaysRates() }
        val converter = HomeConverter(Currency.of(home.await()), rates.await())
        val summary = BalanceSummary.summarize(debts.await(), userId, converter::value)
        BalanceTotals(summary.owed, summary.owe, converter.home)
    }

    /**
     * While the app is in the background supabase-kt forgets the loaded session and reloads it only
     * when the app is opened again, so an update that runs in between loads it itself.
     */
    private suspend fun signedInUserId(): String? {
        val auth = Backend.client.auth
        if (withTimeoutOrNull(1_000) { auth.awaitInitialization() } == null) {
            // Already running: a refresh is under way, and starting another would cancel it.
            if (!auth.isAutoRefreshRunning) auth.loadFromStorage()
            withTimeoutOrNull(5_000) { auth.awaitInitialization() }
        }
        return (auth.sessionStatus.value as? SessionStatus.Authenticated)?.session?.user?.id
    }

    private class PrefsStorage(context: Context) : SnapshotStorage {
        private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        override var text: String?
            get() = prefs.getString(KEY, null)
            set(value) = prefs.edit { if (value == null) remove(KEY) else putString(KEY, value) }
    }
}

/** Called when a widget is added, after a restart and about once an hour (res/xml/balance_widget_info.xml). */
class BalanceWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        BalanceWidget.render(context)
        val pending = goAsync()
        AppScope.launch {
            try {
                // Broadcasts must finish within 10 seconds.
                withTimeoutOrNull(9_000) { BalanceWidget.refresh(context.applicationContext) }
            } finally {
                pending.finish()
            }
        }
    }
}
