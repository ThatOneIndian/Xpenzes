package com.hoshizora.xpenzes

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.AppearanceStore
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.LanguageStore
import com.hoshizora.xpenzes.feature.auth.AppRoute
import com.hoshizora.xpenzes.feature.auth.SessionViewModel
import com.hoshizora.xpenzes.feature.balances.PrefsViewModel
import com.hoshizora.xpenzes.feature.groups.Invite
import com.hoshizora.xpenzes.feature.groups.InviteViewModel
import com.hoshizora.xpenzes.feature.notifications.NotificationBadgeViewModel
import com.hoshizora.xpenzes.feature.notifications.PushRoute
import com.hoshizora.xpenzes.feature.notifications.PushRouter
import com.hoshizora.xpenzes.feature.widget.BalanceWidget
import com.hoshizora.xpenzes.ui.AppRoot
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import com.hoshizora.xpenzes.ui.theme.XpenzesTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val session: SessionViewModel by viewModels()
    private val prefs: PrefsViewModel by viewModels()
    private val invites: InviteViewModel by viewModels()
    private val badge: NotificationBadgeViewModel by viewModels()

    override fun attachBaseContext(newBase: Context) = super.attachBaseContext(AppearanceStore.wrap(LanguageStore.wrap(newBase)))

    override fun onCreate(savedInstanceState: Bundle?) {
        // Strings built outside composables follow this activity's language (recreated on a change).
        AppStrings.use(this)
        // Keep the splash up until the session check has decided where to go.
        installSplashScreen().setKeepOnScreenCondition { session.route.value == AppRoute.Loading }
        // specs/appearance.md: a light / dark change recreates this activity, so reading it here is enough.
        val dark = AppearanceStore.isDark(this)
        XpenzesColors.isDark = dark
        val clear = android.graphics.Color.TRANSPARENT
        val bars = if (dark) SystemBarStyle.dark(clear) else SystemBarStyle.light(clear, clear)
        enableEdgeToEdge(statusBarStyle = bars, navigationBarStyle = bars)
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) handleDeepLink(intent)
        // Recreated on a language change: redraw the widget in it (specs/balance-widget.md rule 7).
        BalanceWidget.render(this)

        // Debug-only hook for UI checks of signed-in screens without a backend account.
        val forceSignedIn = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_UI_TEST_SIGNED_IN, false)
        setContent {
            XpenzesTheme {
                AppRoot(session, prefs, invites, badge, forceSignedIn)
            }
        }
    }

    override fun onStop() {
        super.onStop()
        // specs/balance-widget.md rule 3.2.
        if (!isChangingConfigurations && session.route.value == AppRoute.Main) {
            AppScope.launch { BalanceWidget.refresh(applicationContext) }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDeepLink(intent)
    }

    // Invites (join/<code>) are stored and opened once the tabs show (auth rule 7). Auth links
    // (auth/reset, auth/callback) go to the session.
    private fun handleDeepLink(intent: Intent?) {
        // A tapped push (specs/notifications.md P5): opened once the main tabs show.
        PushRoute.from(intent)?.let { PushRouter.received(it); return }
        val url = intent?.dataString ?: return
        // A tap on the balance widget (specs/balance-widget.md rule 8).
        if (url == BalanceWidget.HOME_URL) { PushRouter.received(PushRoute.Home); return }
        val code = Invite.code(url)
        if (code != null) invites.received(code) else session.handleLink(url)
    }

    companion object {
        const val EXTRA_UI_TEST_SIGNED_IN = "ui_test_signed_in"
    }
}
