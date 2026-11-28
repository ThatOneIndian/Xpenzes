package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.layout.navigationBarsPadding
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.feature.groups.FriendProfile
import com.hoshizora.xpenzes.feature.groups.Invite
import com.hoshizora.xpenzes.ui.components.LinkButton
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.PrimaryButton
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.FontSizes
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

private val dateFormat = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withZone(ZoneId.systemDefault())

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupDetailScreen(
    groupId: String, initialName: String?, userId: String?, prefs: Prefs, onBack: () -> Unit, onDeleted: () -> Unit,
    onAddExpense: (groupId: String, expenseId: Long?) -> Unit,
    /** Opened right after joining by invite: suggest adding the members as friends (rule 5). */
    justJoined: Boolean = false,
) {
    val app = LocalContext.current.applicationContext as Application
    val vm: GroupDetailViewModel = viewModel(key = "group-$groupId") { GroupDetailViewModel(app, groupId) }
    val state by vm.state.collectAsStateWithLifecycle()
    // Coming back from add/edit: show the change right away (realtime also catches it).
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
        if (vm.state.value.phase == GroupDetailUiState.Phase.Loaded) {
            vm.load()
            vm.loadFriendLinks(userId) // friendships may have changed in Notifications/Friends
        }
        onPauseOrDispose { }
    }
    val data = state.data
    val me = userId
    var showJoinHint by rememberSaveable { mutableStateOf(justJoined) }
    LaunchedEffect(me) { vm.loadFriendLinks(me) }
    val isOwner = data?.info?.createdBy != null && data.info.createdBy == me
    val isDirect = data?.info?.isDirect == true
    val title = when {
        data == null -> initialName ?: "Group"
        isDirect -> "You & ${data.members.firstOrNull { it.userId != me }?.firstName ?: "Friend"}"
        else -> data.info.name
    }

    var selected by remember { mutableStateOf<GroupExpense?>(null) }
    var showInviteFriends by rememberSaveable { mutableStateOf(false) }
    var showInviteLink by rememberSaveable { mutableStateOf(false) }
    var showEdit by rememberSaveable { mutableStateOf(false) }
    var memberToRemove by remember { mutableStateOf<GroupMember?>(null) }
    var settling by remember { mutableStateOf<com.hoshizora.xpenzes.feature.balances.PairDebt?>(null) }
    var notInvolved by remember { mutableStateOf(false) }
    var nothingToExport by remember { mutableStateOf(false) }

    Box(Modifier.fillMaxSize().testTag("group_detail_screen")) {
        Column(Modifier.fillMaxSize()) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp)) {
                IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) {
                    Icon(Icons.Filled.ArrowBack, contentDescription = "Back", tint = XpenzesColors.text)
                }
                Spacer(Modifier.weight(1f))
                if (data != null) {
                    val ctx = LocalContext.current
                    TextButton(onClick = {
                        // Rule 4: nothing to export, or the CSV in the share sheet.
                        if (data.expenses.isEmpty()) nothingToExport = true
                        else runCatching { GroupCsv.share(ctx, GroupCsv.build(data.expenses, data.members, data.shares), GroupCsv.fileName(title)) }
                            .onFailure { vm.showError("Could not create the CSV file.") }
                    }, modifier = Modifier.testTag("export_csv_button")) { Text("Export", color = XpenzesColors.accent) }
                }
                if (data != null && !isDirect) {
                    TextButton(onClick = { showInviteLink = true }, modifier = Modifier.testTag("invite_link_button")) {
                        Text("Invite link", color = XpenzesColors.accent)
                    }
                    if (isOwner) TextButton(onClick = { showEdit = true }, modifier = Modifier.testTag("group_edit_button")) {
                        Text("Edit", color = XpenzesColors.accent)
                    }
                }
            }
            when (val phase = state.phase) {
                GroupDetailUiState.Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = XpenzesColors.accent)
                }
                is GroupDetailUiState.Phase.Failed -> Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    MessageText(phase.message, isError = true)
                    PrimaryButton("Try again", "retry_button", vm::load)
                }
                GroupDetailUiState.Phase.Loaded -> if (data != null) LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 96.dp),
                    modifier = Modifier.fillMaxSize().testTag("expense_list"),
                ) {
                    item {
                        Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 30.sp, color = XpenzesColors.text,
                            modifier = Modifier.testTag("group_title"))
                        if (data.info.description != null && !isDirect) {
                            Text(data.info.description, color = XpenzesColors.textMuted, modifier = Modifier.padding(top = 4.dp))
                        }
                    }
                    item {
                        Members(
                            data, me, isOwner, isDirect, onInvite = { showInviteFriends = true }, onRemove = { memberToRemove = it },
                            // Nothing until my friendships have loaded, so existing friends never flash "+ Friend".
                            friendState = { if (state.friendLinksLoaded) GroupDetailLogic.friendState(me, it.userId, state.friendLinks) else null },
                            onAddFriend = { vm.sendFriendRequest(it, me) },
                            onAcceptFriend = { id, m -> vm.acceptFriendRequest(id, m, me) },
                            showJoinHint = showJoinHint, onDismissJoinHint = { showJoinHint = false },
                        )
                    }
                    item {
                        Balances(data, me, prefs) { d ->
                            // Rule 2: only the two people in the debt.
                            if (d.debtorId == me || d.creditorId == me) settling = d else notInvolved = true
                        }
                    }
                    item { RecurringSection(groupId, data.expenses.size) }
                    item { ExpenseFilters(state, vm) }
                    if (data.expenses.isEmpty()) item { Text("No expenses yet. Add the first one!", color = XpenzesColors.textMuted) }
                    else if (state.visibleExpenses.isEmpty()) item { Text("No expenses match.", color = XpenzesColors.textMuted) }
                    items(state.visibleExpenses, key = { it.id }) { e -> ExpenseRow(e, data.members, me) { selected = e } }
                }
            }
        }
        ExtendedFloatingActionButton(
            onClick = { onAddExpense(groupId, null) },
            containerColor = XpenzesColors.accent, contentColor = XpenzesColors.background,
            icon = { Icon(Icons.Filled.Add, contentDescription = null) },
            text = { Text("Add expense", fontWeight = FontWeight.SemiBold) },
            modifier = Modifier.align(Alignment.BottomEnd).padding(20.dp).testTag("add_expense_button"),
        )
    }

    selected?.let { e ->
        ExpenseSheet(e, data, me, onDismiss = { selected = null }, onEdit = { selected = null; onAddExpense(groupId, e.id) },
            onDelete = { vm.deleteExpense(e); selected = null })
    }
    if (showInviteFriends && userId != null) InviteFriendsSheet(userId, groupId, vm) { showInviteFriends = false }
    if (showInviteLink && data != null) InviteLinkSheet(data, isOwner, vm) { showInviteLink = false }
    if (showEdit && data != null) EditGroupSheet(data, vm, userId, onDismiss = { showEdit = false }, onDeleted = { showEdit = false; onDeleted() })
    settling?.let { d ->
        if (data != null) SettleUpSheet(d, groupId, title, data, me, prefs.rates,
            onSaved = { settling = null; vm.load() }, onDismiss = { settling = null })
    }
    if (notInvolved) AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { notInvolved = false }, title = { Text("Permission Denied") },
        text = { Text("Only the two people in this debt can settle it.") },
        confirmButton = { TextButton(onClick = { notInvolved = false }) { Text("OK") } })
    memberToRemove?.let { m ->
        AlertDialog(modifier = Modifier.exposeTestTags(), 
            onDismissRequest = { memberToRemove = null },
            title = { Text("Remove member") },
            text = { Text("Remove ${m.fullName} from the group?") },
            confirmButton = { TextButton(onClick = { vm.removeMember(m); memberToRemove = null }) { Text("Remove", color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { memberToRemove = null }) { Text("Cancel") } },
        )
    }
    if (nothingToExport) AlertDialog(onDismissRequest = { nothingToExport = false },
        title = { Text("Nothing to Export") }, text = { Text("This group has no expenses yet.") },
        confirmButton = { TextButton(onClick = { nothingToExport = false }) { Text("OK") } })
    state.actionError?.let { msg ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = vm::clearError, title = { Text("Something went wrong") }, text = { Text(msg) },
            confirmButton = { TextButton(onClick = vm::clearError) { Text("OK") } })
    }
}

@Composable
private fun SectionTitle(text: String) =
    Text(text, color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 10.dp))

@Composable
private fun Members(
    data: GroupDetailData, me: String?, isOwner: Boolean, isDirect: Boolean, onInvite: () -> Unit, onRemove: (GroupMember) -> Unit,
    friendState: (GroupMember) -> MemberFriendState?, onAddFriend: (GroupMember) -> Unit,
    onAcceptFriend: (requestId: Long, GroupMember) -> Unit, showJoinHint: Boolean, onDismissJoinHint: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (showJoinHint && !isDirect && data.members.any { friendState(it) == MemberFriendState.NotFriends }) {
            Row(
                verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxWidth().background(XpenzesColors.accent.copy(alpha = 0.1f), RoundedCornerShape(Radii.md))
                    .padding(12.dp).testTag("join_friends_hint"),
            ) {
                Text("👥", fontSize = 16.sp)
                Text("You joined this group. Tap + next to someone to send them a friend request.",
                    color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                IconButton(onClick = onDismissJoinHint, modifier = Modifier.size(24.dp).testTag("join_friends_hint_dismiss")) {
                    Icon(Icons.Filled.Close, contentDescription = "Dismiss", tint = XpenzesColors.textMuted, modifier = Modifier.size(16.dp))
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle("Members")
            Spacer(Modifier.weight(1f))
            if (!isDirect) TextButton(onClick = onInvite, modifier = Modifier.testTag("invite_friend_button")) { Text("+ Invite", color = XpenzesColors.accent) }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState()).testTag("members_button")) {
            data.members.forEach { m ->
                val removable = isOwner && !isDirect && m.userId != me
                // Chip and its friend control stay together (and centred), so it's clear whose button it is.
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.background(XpenzesColors.fill, CircleShape)
                        .clickable(enabled = removable) { onRemove(m) }
                        .padding(horizontal = 12.dp, vertical = 8.dp)
                        .testTag(if (removable) "remove_member_button_${m.userId}" else "member_${m.userId}"),
                ) {
                    Text(if (m.userId == me) "You" else m.firstName, color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall)
                    if (m.userId == data.info.createdBy && !isDirect) Text("👑", fontSize = 10.sp)
                    if (removable) Icon(Icons.Filled.Close, contentDescription = "Remove", tint = XpenzesColors.textMuted, modifier = Modifier.size(14.dp))
                }
                if (!isDirect) MemberFriendControl(m, friendState(m), onAddFriend, onAcceptFriend)
                }
            }
        }
    }
}

/** Rule 5: add / accept / pending next to each member who isn't already a friend. */
@Composable
private fun MemberFriendControl(
    m: GroupMember, state: MemberFriendState?, onAdd: (GroupMember) -> Unit, onAccept: (Long, GroupMember) -> Unit,
) {
    when (state) {
        MemberFriendState.NotFriends -> TextButton(onClick = { onAdd(m) }, modifier = Modifier.testTag("member_add_friend_button_${m.userId}")) {
            Text("+ Friend", color = XpenzesColors.accent, style = MaterialTheme.typography.labelSmall)
        }
        is MemberFriendState.Incoming -> TextButton(onClick = { onAccept(state.requestId, m) },
            modifier = Modifier.testTag("member_accept_friend_button_${m.userId}")) {
            Text("Accept", color = XpenzesColors.accent, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold)
        }
        MemberFriendState.Requested -> Text("Requested", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall,
            modifier = Modifier.padding(horizontal = 8.dp).testTag("member_friend_status_${m.userId}"))
        MemberFriendState.Friends, null -> Unit
    }
}

@Composable
private fun Balances(data: GroupDetailData, me: String?, prefs: Prefs, onTap: (com.hoshizora.xpenzes.feature.balances.PairDebt) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SectionTitle("Balances")
        if (data.debts.isEmpty()) Text("Everyone is square! No open debts. ✓", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        data.debts.forEach { d ->
            fun name(id: String) = if (id == me) "You" else data.members.firstOrNull { it.userId == id }?.firstName ?: "Someone"
            val involved = d.debtorId == me || d.creditorId == me
            val color = when (me) { d.creditorId -> XpenzesColors.success; d.debtorId -> XpenzesColors.danger; else -> XpenzesColors.text }
            val detail = when {
                d.currency == null -> GroupDetailLogic.formula(d.breakdown)
                d.currency != prefs.homeCurrency -> "≈ ${Money.format(prefs.converter.value(d), prefs.homeCurrency)} ${prefs.homeCurrency.code}"
                else -> null
            }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth()
                    .background(XpenzesColors.surface, RoundedCornerShape(Radii.md))
                    .border(1.dp, if (involved) XpenzesColors.accent.copy(alpha = 0.4f) else XpenzesColors.border, RoundedCornerShape(Radii.md))
                    .clickable { onTap(d) }
                    .padding(14.dp)
                    .testTag("debt_row_${d.debtorId}_${d.creditorId}"),
            ) {
                Column(Modifier.weight(1f)) {
                    Text("${name(d.debtorId)} ${if (d.debtorId == me) "owe" else "owes"} ${name(d.creditorId)}", color = XpenzesColors.text, fontWeight = FontWeight.Medium)
                    detail?.let { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall) }
                }
                Text(Money.format(d.amount, d.amountCurrency), color = color, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun ExpenseFilters(state: GroupDetailUiState, vm: GroupDetailViewModel) {
    val data = state.data ?: return
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SectionTitle("Expenses")
        if (data.expenses.isNotEmpty()) {
            XTextField(state.query, vm::onQuery, "Search expenses", "expense_search_field")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.horizontalScroll(rememberScrollState())) {
                GroupDetailLogic.usedCategories(data.expenses).forEach { c ->
                    val on = state.categoryFilter == c.id
                    Text("${c.emoji} ${c.label}", color = if (on) XpenzesColors.background else c.color, style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.background(if (on) c.color else c.color.copy(alpha = 0.12f), CircleShape)
                            .clickable { vm.toggleCategory(c.id) }.padding(horizontal = 12.dp, vertical = 8.dp).testTag("category_filter_${c.id}"))
                }
            }
        }
    }
}

@Composable
private fun ExpenseRow(e: GroupExpense, members: List<GroupMember>, me: String?, onClick: () -> Unit) {
    val category = ExpenseCategory.of(if (e.isSettlement) "settlement" else e.category)
    val payer = if (e.paidBy == me) "You" else members.firstOrNull { it.userId == e.paidBy }?.firstName ?: "Someone"
    Row(
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).clickable(onClick = onClick)
            .padding(12.dp).testTag("expense_row_${e.id}"),
    ) {
        Box(Modifier.size(40.dp).background(category.color.copy(alpha = 0.1f), RoundedCornerShape(Radii.md)), contentAlignment = Alignment.Center) {
            Text(category.emoji, fontSize = 18.sp)
        }
        Column(Modifier.weight(1f)) {
            Text(e.description, color = XpenzesColors.text, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text("$payer paid · ${dateFormat.format(e.createdAt)}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
        }
        if (e.receiptPath != null) Text("📎", fontSize = 12.sp)
        Text(Money.format(e.amount, e.currency), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ExpenseSheet(e: GroupExpense, data: GroupDetailData?, me: String?, onDismiss: () -> Unit, onEdit: () -> Unit, onDelete: () -> Unit) {
    val members = data?.members.orEmpty()
    val category = ExpenseCategory.of(if (e.isSettlement) "settlement" else e.category)
    val shares = data?.shares.orEmpty().filter { it.expenseId == e.id && it.amount.signum() > 0 }
    val canManage = GroupDetailLogic.canManage(e, me, data?.info?.createdBy)
    var confirmDelete by remember { mutableStateOf(false) }
    var receipt by remember { mutableStateOf<Bitmap?>(null) }
    var receiptError by remember { mutableStateOf<String?>(null) }
    var loadReceipt by remember { mutableStateOf(false) }
    LaunchedEffect(loadReceipt) {
        if (loadReceipt && e.receiptPath != null) {
            runCatching { GroupDetailApi.receipt(e.receiptPath) }
                .onSuccess { receipt = it }.onFailure { receiptError = "Could not load the receipt photo." }
        }
    }

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(horizontal = 20.dp).padding(bottom = 32.dp).verticalScroll(rememberScrollState())) {
            Text("${category.emoji} ${category.label}", color = category.color, style = MaterialTheme.typography.bodySmall)
            Text(e.description, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
            Text("Paid by ${members.firstOrNull { it.userId == e.paidBy }?.fullName ?: "Unknown member"} · ${dateFormat.format(e.createdAt)}",
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            GroupDetailLogic.addedByText(e, members, me)?.let {
                Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("expense_added_by_text"))
            }
            Text(Money.format(e.amount, e.currency), color = XpenzesColors.text, fontSize = FontSizes.heading, fontWeight = FontWeight.SemiBold)
            shares.forEach { s ->
                Row {
                    Text(if (s.userId == me) "You" else members.firstOrNull { it.userId == s.userId }?.fullName ?: "Someone", color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text(Money.format(s.amount, e.currency), color = XpenzesColors.textMuted)
                }
            }
            if (e.receiptPath != null) {
                receipt?.let { Image(it.asImageBitmap(), contentDescription = "Receipt", modifier = Modifier.fillMaxWidth().testTag("receipt_image")) }
                    ?: LinkButton("View receipt", "view_receipt_button", { loadReceipt = true })
                receiptError?.let { MessageText(it, isError = true) }
            }
            if (canManage) Row {
                if (!e.isSettlement) LinkButton("Edit", "expense_edit_button", onEdit)
                Spacer(Modifier.weight(1f))
                TextButton(onClick = { confirmDelete = true }, modifier = Modifier.testTag("expense_delete_button")) { Text("Delete", color = XpenzesColors.danger) }
            }
        }
    }
    if (confirmDelete) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete this expense?") }, text = { Text("This can't be undone.") },
        confirmButton = { TextButton(onClick = { confirmDelete = false; onDelete() }) { Text("Delete", color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun InviteFriendsSheet(userId: String, groupId: String, vm: GroupDetailViewModel, onDismiss: () -> Unit) {
    var friends by remember { mutableStateOf<List<FriendProfile>?>(null) }
    var invited by remember { mutableStateOf(setOf<String>()) }
    LaunchedEffect(Unit) { friends = runCatching { GroupDetailApi.friendsToInvite(userId, groupId) }.getOrDefault(emptyList()) }
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
            Text("Invite friends", color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)
            when {
                friends == null -> CircularProgressIndicator(color = XpenzesColors.accent)
                friends!!.isEmpty() -> Text("All your friends are already in this group, or you haven't added any yet.", color = XpenzesColors.textMuted)
                else -> friends!!.forEach { f ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(f.displayName, color = XpenzesColors.text)
                            f.username?.let { Text("@$it", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall) }
                        }
                        if (f.id in invited) Text("Invited", color = XpenzesColors.success)
                        else TextButton(onClick = { vm.invite(f) { invited = invited + f.id } }, modifier = Modifier.testTag("invite_${f.id}")) { Text("Invite") }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun InviteLinkSheet(data: GroupDetailData, isOwner: Boolean, vm: GroupDetailViewModel, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val url = data.info.inviteCode?.let(Invite::url)
    var copied by remember(url) { mutableStateOf(false) }
    var confirmReset by remember { mutableStateOf(false) }
    val qr = remember(url) { url?.let { GroupDetailLogic.qrBitmap(it) } }
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp),
            // Scrolls, and clears the gesture bar (edge-to-edge): Reset link sat on the nav pill.
            modifier = Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding()
                .padding(horizontal = 24.dp).padding(bottom = 32.dp)) {
            if (url == null) {
                Text("This group has no invite link.", color = XpenzesColors.textMuted)
                return@Column
            }
            qr?.let { Image(it.asImageBitmap(), contentDescription = "Invite QR code", modifier = Modifier.size(220.dp).testTag("invite_qr")) }
            Text(url, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("invite_link_text"))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                TextButton(onClick = {
                    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("Invite link", url))
                    copied = true
                }, modifier = Modifier.testTag("invite_copy_button")) { Text(if (copied) "Copied ✓" else "Copy link", color = XpenzesColors.accent) }
                TextButton(onClick = {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                        .putExtra(Intent.EXTRA_TEXT, "Join \"${data.info.name}\" on Xpenzes: $url")
                    context.startActivity(Intent.createChooser(send, null))
                }) {
                    Icon(Icons.Filled.Share, contentDescription = null, tint = XpenzesColors.accent)
                    Spacer(Modifier.width(6.dp))
                    Text("Share", color = XpenzesColors.accent)
                }
            }
            if (isOwner) TextButton(onClick = { confirmReset = true }, modifier = Modifier.testTag("invite_reset_button")) {
                Text("Reset link", color = XpenzesColors.danger)
            }
        }
    }
    if (confirmReset) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { confirmReset = false },
        title = { Text("Reset invite link?") }, text = { Text("The current link and QR code will stop working.") },
        confirmButton = { TextButton(onClick = { confirmReset = false; vm.resetInvite() }) { Text("Reset", color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { confirmReset = false }) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EditGroupSheet(data: GroupDetailData, vm: GroupDetailViewModel, userId: String?, onDismiss: () -> Unit, onDeleted: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(data.info.name) }
    var description by rememberSaveable { mutableStateOf(data.info.description.orEmpty()) }
    var confirmDelete by remember { mutableStateOf(false) }
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
            Text("Edit group", color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)
            XTextField(name, { name = it }, "Group name", "group_name_field")
            XTextField(description, { description = it }, "Description", "group_description_field")
            PrimaryButton("Save", "group_save_button", { vm.update(name, description, onDismiss) })
            TextButton(onClick = { confirmDelete = true }, modifier = Modifier.padding(top = 16.dp).testTag("group_delete_button")) {
                Text("Delete group", color = XpenzesColors.danger)
            }
        }
    }
    if (confirmDelete) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { confirmDelete = false },
        title = { Text("Delete this group?") },
        text = { Text("All of its expenses and receipt photos are deleted for everyone. This can't be undone.") },
        confirmButton = { TextButton(onClick = { confirmDelete = false; vm.deleteGroup(userId, onDeleted) }) { Text("Delete group", color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Cancel") } },
    )
}
