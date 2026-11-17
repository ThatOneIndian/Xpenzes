package com.hoshizora.xpenzes.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavDestination.Companion.hierarchy
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.hoshizora.xpenzes.feature.auth.AppRoute
import com.hoshizora.xpenzes.feature.auth.CreateProfileScreen
import com.hoshizora.xpenzes.feature.auth.LoadingScreen
import com.hoshizora.xpenzes.feature.auth.ProfileErrorScreen
import com.hoshizora.xpenzes.feature.auth.ResetLinkInvalidScreen
import com.hoshizora.xpenzes.feature.auth.SessionViewModel
import com.hoshizora.xpenzes.feature.auth.SetNewPasswordScreen
import com.hoshizora.xpenzes.feature.auth.SignInFlow
import com.hoshizora.xpenzes.feature.balances.PrefsViewModel
import com.hoshizora.xpenzes.feature.home.HomeScreen
import androidx.compose.runtime.LaunchedEffect
import com.hoshizora.xpenzes.ui.components.LinkButton

enum class AppTab(val route: String, val title: String, val icon: ImageVector) {
    Home("home", "Home", Icons.Filled.Home),
    Groups("groups", "Groups", Icons.Filled.Person),
    Notifications("notifications", "Notifications", Icons.Filled.Notifications),
    Settings("settings", "Settings", Icons.Filled.Settings);

    /** Same identifiers on iOS (`.accessibilityIdentifier`). */
    val testTag: String get() = "tab_$route"
}

private const val FRIENDS_ROUTE = "friends"

/** The routing gate from specs/auth.md rule 2. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun AppRoot(session: SessionViewModel, prefs: PrefsViewModel, forceSignedIn: Boolean = false) {
    val route by session.route.collectAsStateWithLifecycle()
    val userId by session.userId.collectAsStateWithLifecycle()

    // Auth rule 8: once fully signed in, load the home currency and today's rates.
    LaunchedEffect(route == AppRoute.Main, userId) {
        val id = userId
        if (route == AppRoute.Main && id != null && prefs.prefs.value.loadedFor != id) prefs.load(id)
    }

    // Expose testTags as resource-ids so UiAutomator / mobile-mcp find the same snake_case IDs
    // iOS uses, on every screen.
    Box(Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }) {
        when (val r = if (forceSignedIn) AppRoute.Main else route) {
            AppRoute.Loading -> LoadingScreen()
            AppRoute.SignIn -> SignInFlow(session)
            AppRoute.CreateProfile -> userId?.let { CreateProfileScreen(session, it) } ?: LoadingScreen()
            AppRoute.SetNewPassword -> SetNewPasswordScreen(session)
            AppRoute.ResetLinkInvalid -> ResetLinkInvalidScreen(session)
            is AppRoute.ProfileError -> ProfileErrorScreen(session, r.message)
            AppRoute.Main -> MainTabs(session, prefs)
        }
    }
}

@Composable
private fun MainTabs(session: SessionViewModel, prefs: PrefsViewModel) {
    val navController = rememberNavController()
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentDestination = backStackEntry?.destination

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        bottomBar = {
            NavigationBar {
                AppTab.entries.forEach { tab ->
                    NavigationBarItem(
                        modifier = Modifier.testTag(tab.testTag),
                        selected = currentDestination?.hierarchy?.any { it.route == tab.route } == true,
                        onClick = {
                            navController.navigate(tab.route) {
                                popUpTo(navController.graph.findStartDestination().id) { saveState = true }
                                launchSingleTop = true
                                restoreState = true
                            }
                        },
                        icon = { Icon(tab.icon, contentDescription = null) },
                        label = { Text(tab.title, style = MaterialTheme.typography.labelSmall) },
                    )
                }
            }
        },
    ) { innerPadding ->
        NavHost(
            navController = navController,
            startDestination = AppTab.Home.route,
            modifier = Modifier.padding(innerPadding),
        ) {
            composable(AppTab.Home.route) {
                HomeScreen(session, prefs, onFriends = { navController.navigate(FRIENDS_ROUTE) })
            }
            AppTab.entries.filter { it != AppTab.Home }.forEach { tab ->
                composable(tab.route) { PlaceholderScreen(tab, session) }
            }
            composable(FRIENDS_ROUTE) {
                // Temporary until the friends slice.
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text("Friends are coming next.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

/** Stand-in until each tab's feature slice lands. */
@Composable
private fun PlaceholderScreen(tab: AppTab, session: SessionViewModel) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .testTag("${tab.route}_screen"),
        verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(tab.title, style = MaterialTheme.typography.displayMedium)
        Text(
            "Coming soon",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (tab == AppTab.Settings) {
            // Temporary until the account slice builds Settings.
            LinkButton("Sign out", "sign_out_button", session::signOut, Modifier.padding(top = 24.dp))
        }
    }
}
