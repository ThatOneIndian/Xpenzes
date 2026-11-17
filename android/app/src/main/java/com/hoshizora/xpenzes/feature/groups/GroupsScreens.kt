package com.hoshizora.xpenzes.feature.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.balances.BalanceSummary
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal

@Composable
private fun TopBar(title: String, onBack: (() -> Unit)? = null, actions: @Composable () -> Unit = {}) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp)) {
        if (onBack != null) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) {
                Icon(Icons.Filled.ArrowBack, contentDescription = "Back", tint = XpenzesColors.text)
            }
        } else Spacer(Modifier.size(12.dp))
        Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        actions()
    }
}

// Groups tab

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupsScreen(
    userId: String?,
    prefs: Prefs,
    onOpenGroup: (GroupSummary) -> Unit,
    onCreateGroup: () -> Unit,
    onAddFriend: () -> Unit,
) {
    val vm: GroupsViewModel = viewModel()
    val state by vm.state.collectAsStateWithLifecycle()
    LifecycleResumeEffect(userId) {
        userId?.let { vm.load(it) }
        onPauseOrDispose { }
    }
    val summary = userId?.let { BalanceSummary.summarize(state.debts, it, prefs::toHome) }

    Box(Modifier.fillMaxSize().testTag("groups_screen")) {
        Column(Modifier.fillMaxSize()) {
            TopBar("Groups") {
                TextButton(onClick = onAddFriend, modifier = Modifier.testTag("add_friend_button")) {
                    Text("+ Add Friend", color = XpenzesColors.accent)
                }
            }
            PullToRefreshBox(isRefreshing = state.refreshing, onRefresh = { userId?.let { vm.load(it, true) } }, modifier = Modifier.fillMaxSize()) {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 96.dp),
                    modifier = Modifier.fillMaxSize().testTag("groups_list"),
                ) {
                    when (val phase = state.phase) {
                        GroupsUiState.Phase.Loading -> item {
                            Box(Modifier.fillMaxWidth().padding(top = 40.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(color = XpenzesColors.accent)
                            }
                        }
                        is GroupsUiState.Phase.Failed -> item {
                            Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 40.dp)) {
                                MessageText(phase.message, isError = true)
                                PrimaryButton("Try again", "retry_button", { userId?.let { vm.load(it) } })
                            }
                        }
                        GroupsUiState.Phase.Loaded -> {
                            if (state.groups.isEmpty()) item {
                                Text("You aren't in any groups yet. Create one!", color = XpenzesColors.textMuted,
                                    textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 40.dp).testTag("groups_empty"))
                            }
                            items(state.sortedGroups, key = { it.id }) { group ->
                                GroupRow(
                                    group = group,
                                    net = summary?.netByGroup?.get(group.id) ?: BigDecimal.ZERO,
                                    currency = prefs.homeCurrency,
                                    pinned = group.id in state.pins,
                                    onOpen = { onOpenGroup(group) },
                                    onPin = { userId?.let { vm.togglePin(group.id, it) } },
                                )
                            }
                        }
                    }
                }
            }
        }
        ExtendedFloatingActionButton(
            onClick = onCreateGroup,
            containerColor = XpenzesColors.accent,
            contentColor = XpenzesColors.background,
            icon = { Icon(Icons.Filled.Add, contentDescription = null) },
            text = { Text("New Group", fontWeight = FontWeight.SemiBold) },
            modifier = Modifier.align(Alignment.BottomEnd).padding(20.dp).testTag("create_group_button"),
        )
    }
}

@Composable
private fun GroupRow(group: GroupSummary, net: BigDecimal, currency: Currency, pinned: Boolean, onOpen: () -> Unit, onPin: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .background(XpenzesColors.surface, RoundedCornerShape(Radii.lg))
            .border(1.dp, if (pinned) XpenzesColors.accent.copy(alpha = 0.5f) else XpenzesColors.border, RoundedCornerShape(Radii.lg)),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.weight(1f).clickable(onClick = onOpen).padding(16.dp).testTag("group_row_${group.id}"),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (group.isDirect) Icon(Icons.Filled.Person, contentDescription = null, tint = XpenzesColors.accent, modifier = Modifier.size(14.dp))
                Text(group.name, color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text("Owed: ${Money.format(net.max(BigDecimal.ZERO), currency)}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            Text("To pay: ${Money.format(net.negate().max(BigDecimal.ZERO), currency)}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        }
        IconButton(onClick = onPin, modifier = Modifier.testTag("group_pin_button_${group.id}").semantics { contentDescription = if (pinned) "Unpin" else "Pin" }) {
            Icon(if (pinned) Icons.Filled.Star else Icons.Outlined.Star, contentDescription = null,
                tint = if (pinned) XpenzesColors.accent else XpenzesColors.textMuted)
        }
    }
}

// Create group

@Composable
fun CreateGroupScreen(userId: String?, onBack: () -> Unit, onCreated: (id: String, name: String) -> Unit) {
    val vm: CreateGroupViewModel = viewModel()
    val state by vm.state.collectAsStateWithLifecycle()
    LaunchedEffect(userId) { userId?.let(vm::loadFriends) }
    LaunchedEffect(state.createdId) { state.createdId?.let { onCreated(it, state.name.trim()) } }

    Column(Modifier.fillMaxSize().imePadding().testTag("create_group_screen")) {
        TopBar("New group", onBack)
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            XTextField(state.name, vm::onName, "Group name", "group_name_field")
            XTextField(state.description, vm::onDescription, "Description (optional)", "group_description_field")
            Text("Invite friends", color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 12.dp))
            if (state.friends.isEmpty()) {
                Text("Add friends first to invite them, or share the group's invite link later.",
                    color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            }
            state.friends.forEach { friend ->
                val selected = friend.id in state.selected
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth()
                        .background(XpenzesColors.surface, RoundedCornerShape(Radii.md))
                        .clickable { vm.toggle(friend.id) }
                        .padding(14.dp)
                        .testTag("invite_friend_${friend.id}"),
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(friend.displayName, color = XpenzesColors.text)
                        friend.username?.let { Text("@$it", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
                    }
                    Icon(Icons.Filled.CheckCircle, contentDescription = if (selected) "Selected" else "Not selected",
                        tint = if (selected) XpenzesColors.accent else XpenzesColors.border)
                }
            }
            state.error?.let { MessageText(it, isError = true) }
            PrimaryButton("Create group", "create_group_submit", { vm.create(userId) }, isLoading = state.isSaving,
                modifier = Modifier.padding(top = 8.dp))
        }
    }
}

// Join by invite

@Composable
fun JoinGroupScreen(code: String, onJoined: (String) -> Unit, onBackToGroups: () -> Unit) {
    val vm: JoinGroupViewModel = viewModel(key = "join-$code") { JoinGroupViewModel(code) }
    val state by vm.state.collectAsStateWithLifecycle()
    LaunchedEffect(state) { (state as? JoinGroupViewModel.State.Joined)?.let { onJoined(it.groupId) } }

    Column(
        verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier.fillMaxSize().padding(28.dp).testTag("join_screen"),
    ) {
        when (val s = state) {
            is JoinGroupViewModel.State.Failed -> {
                Text("⚠️", fontSize = 40.sp)
                Text("Couldn't join", fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
                Text(s.message, color = XpenzesColors.textMuted, textAlign = TextAlign.Center, modifier = Modifier.testTag("join_status_text"))
                PrimaryButton("Go to Groups", "join_back_button", onBackToGroups)
            }
            else -> {
                CircularProgressIndicator(color = XpenzesColors.accent)
                Text("Joining group…", color = XpenzesColors.textMuted, modifier = Modifier.testTag("join_status_text"))
            }
        }
    }
}

/** Temporary until the group-detail slice. */
@Composable
fun GroupDetailPlaceholder(name: String?, onBack: () -> Unit) {
    Column(Modifier.fillMaxSize().testTag("group_detail_screen")) {
        TopBar(name ?: "Group", onBack)
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("Group details are coming next.", color = XpenzesColors.textMuted)
        }
    }
}
