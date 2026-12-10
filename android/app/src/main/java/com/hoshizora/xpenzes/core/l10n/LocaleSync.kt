package com.hoshizora.xpenzes.core.l10n

import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.util.Locale
import kotlin.coroutines.cancellation.CancellationException

/** The language the app actually shows for [locale]: a shipped one, else English. Never `System`. */
fun AppLanguage.Companion.effective(locale: Locale): AppLanguage = of(locale) ?: AppLanguage.En

/**
 * specs/localization.md rule 14: saves the effective app language on the profile
 * (`set_my_locale`) so push text comes out in the reader's language. Fire and forget: errors are
 * ignored and nothing waits for it. Call after sign-in, on app start with a restored session and
 * on every language change.
 */
object LocaleSync {
    /** `{"p_locale": "ja"}`; the tag is one of en, ja, zh-Hans, zh-Hant. */
    fun payload(tag: String): JsonObject = buildJsonObject { put("p_locale", tag) }

    /** The RPC call. Replaced in JVM tests. */
    @Volatile internal var rpc: suspend (JsonObject) -> Unit = { Backend.client.postgrest.rpc("set_my_locale", it) }
    @Volatile internal var scope: CoroutineScope = AppScope

    private val lock = Any()
    private var last: Pair<String, String>? = null
    private var tail: Job? = null

    /** What [AppRoot] should do for the current session state. */
    enum class Action { Save, Reset, None }

    /** Save only when fully signed in (route Main, profile exists); reset when signed out; else wait. */
    fun decide(isMain: Boolean, userId: String?): Action = when {
        userId == null -> Action.Reset
        isMain -> Action.Save
        else -> Action.None
    }

    /** Forget what was sent (sign-out), so the next sign-in saves again. */
    fun reset() = synchronized(lock) { last = null; tail = null }

    /**
     * Saves [locale]'s effective language for [userId], unless that exact pair was already sent
     * (or is in flight). A failed call is forgotten so the next call retries. Returns the launched
     * job, or null when it was skipped as a duplicate.
     */
    fun save(userId: String, locale: Locale = AppStrings.locale): Job? {
        val tag = AppLanguage.effective(locale).tag ?: return null
        val key = userId to tag
        // Calls run one after another, so the server's last write is always the newest choice
        // (two parallel requests could land in either order).
        val job: Job
        synchronized(lock) {
            if (last == key) return null
            last = key
            val previous = tail
            job = scope.launch(start = CoroutineStart.LAZY) {
                previous?.join()
                try {
                    rpc(payload(tag))
                } catch (e: CancellationException) {
                    forget(key)
                    throw e
                } catch (_: Throwable) {
                    forget(key)
                }
            }
            tail = job
        }
        job.start()
        return job
    }

    private fun forget(key: Pair<String, String>) = synchronized(lock) { if (last == key) last = null }
}
