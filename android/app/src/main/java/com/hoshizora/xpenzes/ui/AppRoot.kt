package com.hoshizora.xpenzes.ui

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.consumeWindowInsets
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
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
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
import com.hoshizora.xpenzes.feature.groups.CreateGroupScreen
import com.hoshizora.xpenzes.feature.groupdetail.GroupDetailScreen
import com.hoshizora.xpenzes.feature.chat.ChatScreen
import com.hoshizora.xpenzes.feature.addexpense.AddExpenseScreen
import com.hoshizora.xpenzes.feature.friends.AddFriendScreen
import com.hoshizora.xpenzes.feature.friends.FriendsScreen
import com.hoshizora.xpenzes.feature.account.ChangePasswordScreen
import com.hoshizora.xpenzes.feature.account.DeleteAccountScreen
import com.hoshizora.xpenzes.feature.account.LanguageScreen
import com.hoshizora.xpenzes.feature.account.ProfileScreen
import com.hoshizora.xpenzes.feature.account.SettingsScreen
import com.hoshizora.xpenzes.feature.notifications.NotificationBadgeViewModel
import com.hoshizora.xpenzes.feature.notifications.NotificationsApi
import com.hoshizora.xpenzes.feature.notifications.NotificationsScreen
import com.hoshizora.xpenzes.feature.notifications.PushPermission
import com.hoshizora.xpenzes.feature.notifications.PushRegistry
import com.hoshizora.xpenzes.feature.notifications.PushRoute
import com.hoshizora.xpenzes.feature.notifications.PushRouter
import kotlinx.coroutines.launch
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import com.hoshizora.xpenzes.feature.groups.GroupsScreen
import com.hoshizora.xpenzes.feature.groups.InviteViewModel
import com.hoshizora.xpenzes.feature.groups.JoinGroupScreen
import androidx.navigation.compose.navigation
import androidx.navigation.navArgument
import androidx.compose.runtime.LaunchedEffect
import com.hoshizora.xpenzes.feature.safety.BlockStore
import com.hoshizora.xpenzes.feature.safety.BlockedPeopleScreen
import com.hoshizora.xpenzes.feature.safety.TermsScreen
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.l10n.AppLanguage
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.LocaleSync
import com.hoshizora.xpenzes.core.l10n.effective

enum class AppTab(val route: String, val icon: ImageVector) {
    Home("home", Icons.Filled.Home),
    Groups("groups", Icons.Filled.Person),
    Notifications("notifications", Icons.Filled.Notifications),
    Settings("settings", Icons.Filled.Settings);

    /** Read on use so it follows the app language. */
    val title: String get() = when (this) {
        Home -> str(R.string.home); Groups -> str(R.string.groups); Notifications -> str(R.string.notifications); Settings -> str(R.string.settings)
    }

    /** Same identifiers on iOS (`.accessibilityIdentifier`). */
    val testTag: String get() = "tab_$route"
}

private const val FRIENDS_ROUTE = "friends"
private const val ADD_FRIEND_ROUTE = "friends/add"

/** The routing gate from specs/auth.md rule 2. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun AppRoot(session: SessionViewModel, prefs: PrefsViewModel, invites: InviteViewModel, badge: NotificationBadgeViewModel, forceSignedIn: Boolean = false) {
    val route by session.route.collectAsStateWithLifecycle()
    val userId by session.userId.collectAsStateWithLifecycle()

    // Auth rule 8: once fully signed in, load the home currency and today's rates.
    LaunchedEffect(route == AppRoute.Main, userId) {
        val id = userId
        if (route == AppRoute.Main && id != null && prefs.prefs.value.loadedFor != id) prefs.load(id)
        // Live unread badge while fully signed in; stopped on sign-out.
        if (route == AppRoute.Main) badge.start(id) else badge.stop()
    }

    // specs/chat-safety.md rule 2.
    LaunchedEffect(route == AppRoute.Main, userId) { BlockStore.shared.start(userId.takeIf { route == AppRoute.Main }) }

    // Realtime events are missed while the app is in the background: count again on return.
    val reconnected by session.reconnects.collectAsStateWithLifecycle()
    LifecycleResumeEffect(badge, reconnected) {
        badge.refresh()
        onPauseOrDispose { }
    }

    // specs/notifications.md P1-P3: ask for notification permission once after full sign-in
    // (Android 13+), then save this device's FCM token; forget it when the tabs go away.
    val context = androidx.compose.ui.platform.LocalContext.current
    val pushScope = androidx.compose.runtime.rememberCoroutineScope()
    val permissionLauncher = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.RequestPermission()
    ) { granted ->
        val id = session.userId.value
        if (granted && id != null) pushScope.launch { PushRegistry.signedIn(id) }
    }
    LaunchedEffect(route == AppRoute.Main, userId) {
        val id = userId
        if (route != AppRoute.Main || id == null || forceSignedIn) {
            PushRegistry.signedOut()
            return@LaunchedEffect
        }
        when (PushPermission.decide(context)) {
            PushPermission.Action.Ask -> {
                PushPermission.markAsked(context)
                permissionLauncher.launch(android.Manifest.permission.POST_NOTIFICATIONS)
            }
            PushPermission.Action.Register -> PushRegistry.signedIn(id)
            PushPermission.Action.Skip -> {}
        }
    }

    // Localization rule 14: keep the profile's locale in step with the app language. Keyed on the
    // effective tag, so it re-runs after every language change (the activity is recreated and
    // MainActivity.onCreate points AppStrings at the new language before composition), including
    // "System default" (the tag is the resolved language). LocaleSync skips duplicates.
    val localeTag = AppLanguage.effective(AppStrings.locale).tag
    LaunchedEffect(route == AppRoute.Main, userId, localeTag) {
        val id = userId
        when (LocaleSync.decide(route == AppRoute.Main, id)) {
            LocaleSync.Action.Save -> LocaleSync.save(id!!)
            LocaleSync.Action.Reset -> LocaleSync.reset()
            LocaleSync.Action.None -> {}
        }
    }

    val notice by session.notice.collectAsStateWithLifecycle()
    notice?.let { (title, message) ->
        androidx.compose.material3.AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { session.notice.value = null }, title = { Text(title) }, text = { Text(message) },
            confirmButton = { androidx.compose.material3.TextButton(onClick = { session.notice.value = null }) { Text(str(R.string.ok)) } })
    }

    // Expose testTags as resource-ids so UiAutomator / mobile-mcp find the same snake_case IDs
    // iOS uses, on every screen.
    Box(Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }) {
        when (val r = if (forceSignedIn) AppRoute.Main else route) {
            AppRoute.Loading -> LoadingScreen()
            // Screen-scoped ViewModels: each visit starts clean (no old email/password after sign-out,
            // no finished state from an earlier reset link).
            AppRoute.SignIn -> ScreenViewModelScope { SignInFlow(session) }
            AppRoute.CreateProfile -> userId?.let { ScreenViewModelScope { CreateProfileScreen(session, it) } } ?: LoadingScreen()
            AppRoute.Terms -> TermsScreen(session)
            AppRoute.SetNewPassword -> ScreenViewModelScope { SetNewPasswordScreen(session) }
            AppRoute.ResetLinkInvalid -> ResetLinkInvalidScreen(session)
            is AppRoute.ProfileError -> ProfileErrorScreen(session, r.message)
            // One tab tree (and one set of ViewModels) per account: signing in as someone else
            // starts every tab fresh, so no screen keeps the previous account's data (auth rule 6).
            AppRoute.Main -> key(userId) { ScreenViewModelScope { MainTabs(session, prefs, invites, badge) } }
        }
    }
}

@Composable
private fun MainTabs(session: SessionViewModel, prefsVm: PrefsViewModel, invites: InviteViewModel, badge: NotificationBadgeViewModel) {
    val navController = rememberNavController()
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentDestination = backStackEntry?.destination
    val userId by session.userId.collectAsStateWithLifecycle()
    val prefs by prefsVm.prefs.collectAsStateWithLifecycle()
    val pendingInvite by invites.pending.collectAsStateWithLifecycle()
    val unread by badge.unread.collectAsStateWithLifecycle()
    val reconnects by session.reconnects.collectAsStateWithLifecycle()

    // A tapped push (specs/notifications.md P5, P13): Notifications tab, the group's chat, or an expense.
    val pendingPush by PushRouter.pending.collectAsStateWithLifecycle()
    val pushScope = androidx.compose.runtime.rememberCoroutineScope()
    fun openPush(push: PushRoute) {
        when (push) {
            PushRoute.Notifications -> navController.navigate(AppTab.Notifications.route) {
                popUpTo(navController.graph.findStartDestination().id) { saveState = true }
                launchSingleTop = true
            }
            PushRoute.Home -> navController.navigate(AppTab.Home.route) {
                popUpTo(navController.graph.findStartDestination().id) { saveState = true }
                launchSingleTop = true
            }
            // No launchSingleTop: a fresh entry, so openChat runs even if this group is already open.
            is PushRoute.Chat -> navController.navigate("groups/group/${push.groupId}?name=&joined=false&openChat=true") {
                popUpTo(navController.graph.findStartDestination().id) { saveState = true }
            }
            // A fresh group entry that opens this expense's sheet once its list is loaded.
            is PushRoute.Expense -> navController.navigate("groups/group/${push.groupId}?name=&joined=false&openChat=false&openExpense=${push.expenseId}") {
                popUpTo(navController.graph.findStartDestination().id) { saveState = true }
            }
            // Read the notification row first. Not in the effect below: take() changes its key, which
            // would cancel the read. This scope ends with these tabs (sign out / another account).
            is PushRoute.Comment -> pushScope.launch {
                openPush(PushRoute.resolve(push) { NotificationsApi.commentTarget(it) })
            }
        }
    }
    LaunchedEffect(pendingPush) {
        openPush(PushRouter.take() ?: return@LaunchedEffect)
    }

    // Invite links (stored first, opened here once the tabs show): Groups tab -> Join.
    LaunchedEffect(pendingInvite) {
        val code = invites.take() ?: return@LaunchedEffect
        navController.navigate("groups/join/$code") {
            popUpTo(navController.graph.findStartDestination().id) { saveState = true }
            launchSingleTop = true
        }
    }

    fun openGroup(id: String, name: String?, replacing: String? = null, joined: Boolean = false) {
        val encoded = android.net.Uri.encode(name ?: "")
        navController.navigate("groups/group/$id?name=$encoded&joined=$joined") {
            if (replacing != null) popUpTo(replacing) { inclusive = true }
        }
    }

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
                                // Home is the start of every stack, so a group or Friends opened from it is saved
                                // as Home's own state too: restoring it here would keep reopening that screen.
                                restoreState = tab != AppTab.Home
                            }
                        },
                        icon = {
                            if (tab == AppTab.Notifications && unread > 0) {
                                BadgedBox(badge = { Badge { Text(if (unread > 99) "99+" else "$unread") } }) { Icon(tab.icon, contentDescription = null) }
                            } else Icon(tab.icon, contentDescription = null)
                        },
                        label = { Text(tab.title, style = MaterialTheme.typography.labelSmall) },
                    )
                }
            }
        },
    ) { innerPadding ->
        NavHost(
            navController = navController,
            startDestination = AppTab.Home.route,
            // consumeWindowInsets: screens that use imePadding() must not add the tab bar's
            // height on top of the keyboard (the bar above it floated ~110 dp too high).
            modifier = Modifier.padding(innerPadding).consumeWindowInsets(innerPadding),
        ) {
            composable(AppTab.Home.route) {
                HomeScreen(session, prefsVm, onFriends = { navController.navigate(FRIENDS_ROUTE) },
                    onOpenGroup = { id, name -> openGroup(id, name) })
            }
            // Groups tab: nested graph so pushed screens keep the tab selected.
            navigation(startDestination = "groups/list", route = AppTab.Groups.route) {
                composable("groups/list") {
                    GroupsScreen(
                        userId = userId,
                        prefs = prefs,
                        onOpenGroup = { openGroup(it.id, it.name) },
                        onCreateGroup = { navController.navigate("groups/create") },
                        onAddFriend = { navController.navigate(ADD_FRIEND_ROUTE) },
                        reconnects = reconnects,
                    )
                }
                composable("groups/create") {
                    CreateGroupScreen(userId, prefs.homeCurrency, onBack = { navController.popBackStack() },
                        onCreated = { id, name -> openGroup(id, name, replacing = "groups/create") })
                }
                composable("groups/join/{code}") { entry ->
                    val code = entry.arguments?.getString("code").orEmpty()
                    JoinGroupScreen(code,
                        onJoined = { id -> openGroup(id, null, replacing = "groups/join/{code}", joined = true) },
                        // Join was opened directly, so the list isn't on the back stack: go to it.
                        onBackToGroups = {
                            navController.navigate("groups/list") { popUpTo("groups/join/{code}") { inclusive = true } }
                        })
                }
                composable(
                    "groups/addExpense/{groupId}?expenseId={expenseId}&copyFrom={copyFrom}",
                    arguments = listOf(navArgument("expenseId") { defaultValue = "" }, navArgument("copyFrom") { defaultValue = "" }),
                ) { entry ->
                    AddExpenseScreen(
                        groupId = entry.arguments?.getString("groupId").orEmpty(),
                        expenseId = entry.arguments?.getString("expenseId")?.toLongOrNull(),
                        copyFrom = entry.arguments?.getString("copyFrom")?.toLongOrNull(),
                        userId = userId,
                        prefs = prefs,
                        onDone = { navController.popBackStack() },
                    )
                }
                composable(
                    "groups/group/{id}?name={name}&joined={joined}&openChat={openChat}&openExpense={openExpense}",
                    arguments = listOf(
                        navArgument("name") { defaultValue = "" }, navArgument("joined") { defaultValue = "false" },
                        navArgument("openChat") { defaultValue = "false" }, navArgument("openExpense") { defaultValue = "" },
                    ),
                ) { entry ->
                    GroupDetailScreen(
                        groupId = entry.arguments?.getString("id").orEmpty(),
                        initialName = entry.arguments?.getString("name")?.ifEmpty { null },
                        userId = userId,
                        prefs = prefs,
                        onBack = { navController.popBackStack() },
                        onDeleted = { navController.navigate("groups/list") { popUpTo("groups/list") { inclusive = true } } },
                        onAddExpense = { gid, eid -> navController.navigate("groups/addExpense/$gid" + (eid?.let { "?expenseId=$it" } ?: "")) },
                        onAddAgain = { gid, eid -> navController.navigate("groups/addExpense/$gid?copyFrom=$eid") },
                        justJoined = entry.arguments?.getString("joined") == "true",
                        openChat = entry.arguments?.getString("openChat") == "true",
                        openExpense = entry.arguments?.getString("openExpense")?.toLongOrNull(),
                        onOpenChat = { title ->
                            val gid = entry.arguments?.getString("id").orEmpty()
                            navController.navigate("groups/chat/$gid?name=${android.net.Uri.encode(title)}")
                        },
                    )
                }
                composable(
                    "groups/chat/{id}?name={name}",
                    arguments = listOf(navArgument("name") { defaultValue = "" }),
                ) { entry ->
                    ChatScreen(
                        groupId = entry.arguments?.getString("id").orEmpty(),
                        title = entry.arguments?.getString("name").orEmpty(),
                        userId = userId,
                        onBack = { navController.popBackStack() },
                        onGroupGone = { navController.navigate("groups/list") { popUpTo("groups/list") { inclusive = true } } },
                    )
                }
            }
            composable(AppTab.Notifications.route) {
                NotificationsScreen(userId, badge) { openPush(PushRoute.Expense(it.groupId, it.expenseId)) }
            }
            navigation(startDestination = "settings/main", route = AppTab.Settings.route) {
                composable("settings/main") {
                    SettingsScreen(session, prefsVm,
                        onProfile = { navController.navigate("settings/profile") },
                        onLanguage = { navController.navigate("settings/language") },
                        onChangePassword = { navController.navigate("settings/password") },
                        onDelete = { navController.navigate("settings/delete") },
                        onBlockedPeople = { navController.navigate("settings/blocked") })
                }
                composable("settings/profile") { ProfileScreen(session, onBack = { navController.popBackStack() }) }
                composable("settings/language") { LanguageScreen(onBack = { navController.popBackStack() }) }
                composable("settings/password") { ChangePasswordScreen(session, onBack = { navController.popBackStack() }) }
                composable("settings/blocked") { BlockedPeopleScreen(onBack = { navController.popBackStack() }) }
                composable("settings/delete") { DeleteAccountScreen(session, onBack = { navController.popBackStack() }) }
            }
            composable(FRIENDS_ROUTE) {
                FriendsScreen(
                    userId = userId,
                    onBack = { navController.popBackStack() },
                    onAddFriend = { navController.navigate(ADD_FRIEND_ROUTE) },
                    onDirectExpense = { gid -> navController.navigate("groups/addExpense/$gid") },
                )
            }
            composable(ADD_FRIEND_ROUTE) { AddFriendScreen(userId, onBack = { navController.popBackStack() }) }
        }
    }
}
