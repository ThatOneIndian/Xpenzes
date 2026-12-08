package com.hoshizora.xpenzes.core.l10n

import android.app.Activity
import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import androidx.core.content.edit
import java.util.Locale

/** Languages the app ships (specs/localization.md). `System` follows the phone. */
enum class AppLanguage(val tag: String?, val nativeName: String?) {
    System(null, null),
    En("en", "English"),
    Ja("ja", "日本語"),
    ZhHans("zh-Hans", "简体中文"),
    ZhHant("zh-Hant", "繁體中文");

    /** Same identifiers on iOS: `language_option_<system|en|ja|zh-Hans|zh-Hant>`. */
    val testTag: String get() = "language_option_" + (tag ?: "system")

    companion object {
        val shipped = listOf(En, Ja, ZhHans, ZhHant)

        /** The shipped language for a locale, or null. zh-TW / zh-HK / zh-MO and Hant mean Traditional. */
        fun of(locale: Locale): AppLanguage? = when (locale.language) {
            "en" -> En
            "ja" -> Ja
            "zh" -> if (locale.script == "Hant" || (locale.script.isEmpty() && locale.country in setOf("TW", "HK", "MO"))) ZhHant else ZhHans
            else -> null
        }
    }
}

/**
 * The in-app language choice. Android 13+ keeps it in the system's per-app language setting (the
 * same one Settings › Apps › Language shows). Older versions keep it in prefs and apply it in
 * [wrap] when the activity is created.
 */
object LanguageStore {
    private const val PREFS = "language"
    private const val KEY = "choice"

    fun choice(context: Context): AppLanguage {
        val tag = if (Build.VERSION.SDK_INT >= 33) {
            context.getSystemService(LocaleManager::class.java).applicationLocales.get(0)?.toLanguageTag()
        } else {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
        } ?: return AppLanguage.System
        return AppLanguage.of(Locale.forLanguageTag(tag)) ?: AppLanguage.System
    }

    /** Saves the choice and recreates the activity in the new language. */
    fun select(activity: Activity, language: AppLanguage) {
        if (Build.VERSION.SDK_INT >= 33) {
            // The system recreates the activity itself.
            activity.getSystemService(LocaleManager::class.java).applicationLocales =
                language.tag?.let { LocaleList.forLanguageTags(it) } ?: LocaleList.getEmptyLocaleList()
        } else {
            activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit { putString(KEY, language.tag) }
            activity.recreate()
        }
    }

    /** Below Android 13: the base context in the chosen language (no-op for System or 13+). */
    fun wrap(base: Context): Context {
        if (Build.VERSION.SDK_INT >= 33) return base
        val tag = base.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null) ?: return base
        val locale = Locale.forLanguageTag(tag)
        Locale.setDefault(locale)
        val config = Configuration(base.resources.configuration).apply { setLocales(LocaleList(locale)) }
        return base.createConfigurationContext(config)
    }
}
