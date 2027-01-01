package com.hoshizora.xpenzes.feature.groups

import androidx.compose.ui.platform.LocalContext
import android.app.Application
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
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.Star
import androidx.compose.material3.AlertDialog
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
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
import com.hoshizora.xpenzes.feature.chat.ChatUnreadBadge
import com.hoshizora.xpenzes.feature.chat.ChatUnreadViewModel
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.balances.BalanceSummary
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.SavedDataNotice
import com.hoshizora.xpenzes.ui.components.SavedDataSpinner
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.math.BigDecimal
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.l10n.strPlural
import com.hoshizora.xpenzes.ui.components.exposeTestTags

@Composable
private fun TopBar(title: String, onBack: (() -> Unit)? = null, actions: @Composable () -> Unit = {}) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 8.dp)) {
        if (onBack != null) {
            IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) {
                Icon(Icons.Filled.ArrowBack, contentDescription = str(R.string.back), tint = XpenzesColors.text)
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
    /** Loads again when it changes (specs/saved-data.md rule 10). */
    reconnects: Int = 0,
) {
    val app = LocalContext.current.applicationContext as Application
    val vm: GroupsViewModel = viewModel { GroupsViewModel(app, userId) }
    val state by vm.state.collectAsStateWithLifecycle()
    // Chat unread badges: refreshed on appear and on realtime (specs/group-chat.md rule 11).
    val chatUnread: ChatUnreadViewModel = viewModel(key = "chat-unread-groups")
    val unread by chatUnread.unread.collectAsStateWithLifecycle()
    LifecycleResumeEffect(userId, reconnects) {
        userId?.let { vm.load(it) }
        chatUnread.start(userId)
        onPauseOrDispose { }
    }
    var showArchived by rememberSaveable { mutableStateOf(false) }
    var showDeleted by rememberSaveable { mutableStateOf(false) }
    val sections = state.sections
    val summary = userId?.let { BalanceSummary.summarize(state.debts, it, prefs.homeCurrency, prefs.converter::value) }

    Box(Modifier.fillMaxSize().testTag("groups_screen")) {
        Column(Modifier.fillMaxSize()) {
            TopBar(str(R.string.groups)) {
                SavedDataSpinner(state.saved)
                TextButton(onClick = onAddFriend, modifier = Modifier.testTag("add_friend_button")) {
                    Text(str(R.string.plus_add_friend), color = XpenzesColors.accent)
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
                                PrimaryButton(str(R.string.try_again), "retry_button", { userId?.let { vm.load(it) } })
                            }
                        }
                        GroupsUiState.Phase.Loaded -> {
                            if (state.saved?.failed == true) item(key = "saved_data_notice") { SavedDataNotice(state.saved) }
                            if (state.groups.isEmpty()) item {
                                Text(str(R.string.you_arent_in_any_groups_yet_create_one), color = XpenzesColors.textMuted,
                                    textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 40.dp).testTag("groups_empty"))
                            }
                            items(sections.active, key = { it.id }) { group ->
                                GroupRow(
                                    group = group,
                                    net = summary?.netByGroup?.get(group.id) ?: BigDecimal.ZERO,
                                    currency = prefs.homeCurrency,
                                    pinned = group.id in state.pins,
                                    unread = unread[group.id]?.unreadCount ?: 0,
                                    onOpen = { onOpenGroup(group) },
                                    onPin = { userId?.let { vm.togglePin(group.id, it) } },
                                )
                            }
                            if (sections.archived.isNotEmpty()) {
                                item(key = "archived_groups_toggle") {
                                    SectionToggle(str(R.string.archived_n, sections.archived.size), "archived_groups_toggle", showArchived) { showArchived = !showArchived }
                                }
                                if (showArchived) items(sections.archived, key = { it.id }) { group ->
                                    GroupRow(
                                        group = group,
                                        net = summary?.netByGroup?.get(group.id) ?: BigDecimal.ZERO,
                                        currency = prefs.homeCurrency,
                                        pinned = false,
                                        unread = unread[group.id]?.unreadCount ?: 0,
                                        onOpen = { onOpenGroup(group) },
                                        onPin = null,
                                    )
                                }
                            }
                            if (state.deleted.isNotEmpty()) {
                                item(key = "deleted_groups_toggle") {
                                    SectionToggle(str(R.string.recently_deleted_n, state.deleted.size), "deleted_groups_toggle", showDeleted) { showDeleted = !showDeleted }
                                }
                                if (showDeleted) items(state.deleted, key = { "deleted_${it.id}" }) { group ->
                                    DeletedGroupRow(group, restoring = state.restoringId == group.id, enabled = state.restoringId == null) {
                                        userId?.let { vm.restore(group.id, it) }
                                    }
                                }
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
            text = { Text(str(R.string.new_group), fontWeight = FontWeight.SemiBold) },
            modifier = Modifier.align(Alignment.BottomEnd).padding(20.dp).testTag("create_group_button"),
        )
        state.restoreError?.let { message ->
            AlertDialog(
                modifier = Modifier.exposeTestTags(),
                onDismissRequest = vm::clearRestoreError,
                text = { Text(message) },
                confirmButton = { TextButton(onClick = vm::clearRestoreError) { Text(str(R.string.ok)) } },
            )
        }
    }
}

/** Shows or hides the groups under it (archive-group.md, deleted-groups.md). */
@Composable
private fun SectionToggle(title: String, tag: String, expanded: Boolean, onToggle: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(onClick = onToggle).testTag(tag),
    ) {
        Text(title, color = XpenzesColors.textMuted, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
        Icon(if (expanded) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown, contentDescription = null,
            tint = XpenzesColors.textMuted)
    }
}

/** deleted-groups.md rule 3: doesn't open, only comes back. */
@Composable
private fun DeletedGroupRow(group: DeletedGroup, restoring: Boolean, enabled: Boolean, onRestore: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .background(XpenzesColors.surface, RoundedCornerShape(Radii.lg))
            .border(1.dp, XpenzesColors.border, RoundedCornerShape(Radii.lg))
            .padding(start = 16.dp, end = 8.dp, top = 12.dp, bottom = 12.dp)
            .testTag("deleted_group_row_${group.id}"),
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.weight(1f)) {
            Text(group.name, color = XpenzesColors.textMuted, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(strPlural(R.plurals.n_days_left, group.daysLeft), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            group.deletedBy?.let {
                Text(str(R.string.deleted_by_n, it), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (restoring) CircularProgressIndicator(color = XpenzesColors.accent, strokeWidth = 2.dp, modifier = Modifier.padding(horizontal = 24.dp).size(20.dp))
        else {
            val label = str(R.string.restore_n, group.name)
            TextButton(onClick = onRestore, enabled = enabled,
                modifier = Modifier.testTag("restore_group_button_${group.id}").semantics { contentDescription = label }) {
                Text(str(R.string.restore), color = XpenzesColors.accent)
            }
        }
    }
}

/** [onPin] null hides the pin button (archived groups). */
@Composable
private fun GroupRow(group: GroupSummary, net: BigDecimal, currency: Currency, pinned: Boolean, unread: Int, onOpen: () -> Unit, onPin: (() -> Unit)?) {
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
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                ChatUnreadBadge(unread, "group_row_unread_badge_${group.id}")
            }
            Text(str(R.string.owed_n, Money.format(net.max(BigDecimal.ZERO), currency)), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            Text(str(R.string.to_pay_n, Money.format(net.negate().max(BigDecimal.ZERO), currency)), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        }
        if (onPin != null) IconButton(onClick = onPin, modifier = Modifier.testTag("group_pin_button_${group.id}").semantics { contentDescription = if (pinned) str(R.string.unpin) else str(R.string.pin) }) {
            Icon(if (pinned) Icons.Filled.Star else Icons.Outlined.Star, contentDescription = null,
                tint = if (pinned) XpenzesColors.accent else XpenzesColors.textMuted)
        }
    }
}

// Create group

@Composable
fun CreateGroupScreen(userId: String?, homeCurrency: Currency, onBack: () -> Unit, onCreated: (id: String, name: String) -> Unit) {
    val vm: CreateGroupViewModel = viewModel()
    val state by vm.state.collectAsStateWithLifecycle()
    LaunchedEffect(userId) { userId?.let(vm::loadFriends) }
    LaunchedEffect(state.createdId) { state.createdId?.let { onCreated(it, state.name.trim()) } }

    Column(Modifier.fillMaxSize().imePadding().testTag("create_group_screen")) {
        TopBar(str(R.string.new_group_2), onBack)
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            XTextField(state.name, vm::onName, str(R.string.group_name), "group_name_field")
            XTextField(state.description, vm::onDescription, str(R.string.description_optional), "group_description_field")
            GroupCurrencyPicker(state.currencyOrHome(homeCurrency), vm::onCurrency)
            Text(str(R.string.invite_friends), color = XpenzesColors.text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 12.dp))
            if (state.friends.isEmpty()) {
                Text(str(R.string.add_friends_first_to_invite_them_or_share_the_groups_invite),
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
                    Icon(Icons.Filled.CheckCircle, contentDescription = if (selected) str(R.string.selected_text) else str(R.string.not_selected_text),
                        tint = if (selected) XpenzesColors.accent else XpenzesColors.border)
                }
            }
            state.error?.let { MessageText(it, isError = true) }
            PrimaryButton(str(R.string.create_group), "create_group_submit", { vm.create(userId, homeCurrency) }, isLoading = state.isSaving,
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
                Text(str(R.string.couldnt_join), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
                Text(s.message, color = XpenzesColors.textMuted, textAlign = TextAlign.Center, modifier = Modifier.testTag("join_status_text"))
                PrimaryButton(str(R.string.go_to_groups), "join_back_button", onBackToGroups)
            }
            else -> {
                CircularProgressIndicator(color = XpenzesColors.accent)
                Text(str(R.string.joining_group), color = XpenzesColors.textMuted, modifier = Modifier.testTag("join_status_text"))
            }
        }
    }
}
