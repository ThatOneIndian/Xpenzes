package com.hoshizora.xpenzes

import android.content.Intent
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import com.hoshizora.xpenzes.ui.AppRoot
import com.hoshizora.xpenzes.ui.theme.XpenzesTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        // Dark only: light icons on the system bars regardless of the device theme.
        val bars = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        enableEdgeToEdge(statusBarStyle = bars, navigationBarStyle = bars)
        super.onCreate(savedInstanceState)
        handleDeepLink(intent)
        setContent {
            XpenzesTheme {
                AppRoot()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDeepLink(intent)
    }

    // Auth callbacks (`auth/callback`) and invites (`join/<code>`) are routed by their feature
    // slices. Until then, opening the app is all that happens.
    private fun handleDeepLink(intent: Intent?) {
        intent?.data?.let { Log.d("Xpenzes", "Opened with URL: $it") }
    }
}
