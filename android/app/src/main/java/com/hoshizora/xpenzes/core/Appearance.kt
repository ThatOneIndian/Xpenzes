package com.hoshizora.xpenzes.core

import android.app.Activity
import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import androidx.core.content.edit

/** Light, dark, or whatever the phone uses (specs/appearance.md). */
enum class AppAppearance(val key: String) {
    System("system"), Light("light"), Dark("dark");

    companion object {
        /** Nothing stored, or a value this version doesn't know: follow the phone. */
        fun of(key: String?): AppAppearance = entries.firstOrNull { it.key == key } ?: System
    }
}

/**
 * The appearance picked in Settings, kept on this device only (rule 3). Android 12+ is told about it
 * too, so the splash screen matches; older versions apply it in [wrap] when the activity is created.
 */
object AppearanceStore {
    private const val PREFS = "appearance"
    private const val KEY = "choice"

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun choice(context: Context): AppAppearance = AppAppearance.of(prefs(context).getString(KEY, null))

    /** Saves the choice. The activity is recreated if the colors change. */
    fun select(activity: Activity, appearance: AppAppearance) {
        prefs(activity).edit { putString(KEY, appearance.key) }
        if (Build.VERSION.SDK_INT >= 31) {
            // The system recreates the activity itself. AUTO here means "follow the phone".
            activity.getSystemService(UiModeManager::class.java).setApplicationNightMode(
                when (appearance) {
                    AppAppearance.System -> UiModeManager.MODE_NIGHT_AUTO
                    AppAppearance.Light -> UiModeManager.MODE_NIGHT_NO
                    AppAppearance.Dark -> UiModeManager.MODE_NIGHT_YES
                },
            )
        } else {
            activity.recreate()
        }
    }

    /** Below Android 12: the base context in the chosen appearance (no-op for System or 12+). */
    fun wrap(base: Context): Context {
        if (Build.VERSION.SDK_INT >= 31) return base
        val night = when (choice(base)) {
            AppAppearance.System -> return base
            AppAppearance.Light -> Configuration.UI_MODE_NIGHT_NO
            AppAppearance.Dark -> Configuration.UI_MODE_NIGHT_YES
        }
        val config = Configuration(base.resources.configuration)
        config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night
        return base.createConfigurationContext(config)
    }

    fun isDark(context: Context): Boolean =
        context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
}
