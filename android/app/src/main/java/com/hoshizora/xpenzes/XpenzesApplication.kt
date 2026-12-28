package com.hoshizora.xpenzes

import android.app.Application
import android.content.Context
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.SavedScreens
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.LanguageStore

class XpenzesApplication : Application() {
    // Below Android 13 the in-app language is applied here and in MainActivity (specs/localization.md).
    override fun attachBaseContext(base: Context) = super.attachBaseContext(LanguageStore.wrap(base))

    override fun onCreate() {
        super.onCreate()
        AppStrings.use(this)
        Backend.init(this)
        SavedScreens.init(this)
        // specs/notifications.md P6: the channel pushes post into.
        com.hoshizora.xpenzes.feature.notifications.PushNotifications.ensureChannel(this)
    }
}
