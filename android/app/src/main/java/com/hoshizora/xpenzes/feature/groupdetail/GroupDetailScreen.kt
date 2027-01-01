package com.hoshizora.xpenzes.feature.groupdetail

import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.imePadding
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
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.material.icons.filled.List
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberModalBottomSheetState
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import com.hoshizora.xpenzes.feature.paylinks.MemberCardSheet
import com.hoshizora.xpenzes.feature.paylinks.PayLinksLogic
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.balances.Prefs
import com.hoshizora.xpenzes.feature.groups.FriendProfile
import com.hoshizora.xpenzes.feature.groups.GroupCurrency
import com.hoshizora.xpenzes.feature.groups.GroupCurrencyPicker
import com.hoshizora.xpenzes.feature.groups.GroupGoneNotice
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
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.AppStrings
import com.hoshizora.xpenzes.core.l10n.debtSentence
import com.hoshizora.xpenzes.core.l10n.dateFormatter
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.core.l10n.strPlural
import com.hoshizora.xpenzes.feature.chat.ChatUnreadBadge
import com.hoshizora.xpenzes.feature.chat.ChatUnreadViewModel
import com.hoshizora.xpenzes.feature.comments.CommentsSection
import com.hoshizora.xpenzes.feature.safety.ReportKind
import com.hoshizora.xpenzes.feature.safety.ReportTarget
import com.hoshizora.xpenzes.feature.safety.SafetyPerson
import com.hoshizora.xpenzes.feature.safety.rememberSafetyActions
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics

// A getter so dates follow the app language (specs/localization.md).
private val dateFormat: DateTimeFormatter
    get() = dateFormatter().withZone(ZoneId.systemDefault())

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupDetailScreen(
    groupId: String, initialName: String?, userId: String?, prefs: Prefs, onBack: () -> Unit, onDeleted: () -> Unit,
    onAddExpense: (groupId: String, expenseId: Long?) -> Unit,
    onAddAgain: (groupId: String, expenseId: Long) -> Unit,
    onOpenChat: (title: String) -> Unit = {},
    /** Opened right after joining by invite: suggest adding the members as friends (rule 5). */
    justJoined: Boolean = false,
    /** Opened from a tapped chat push (notifications.md P5): open the chat once the title is known. */
    openChat: Boolean = false,
    /** Opened from a tapped comment push or row (notifications.md P13): this expense's sheet, once loaded. */
    openExpense: Long? = null,
) {
    val app = LocalContext.current.applicationContext as Application
    val vm: GroupDetailViewModel = viewModel(key = "group-$groupId") { GroupDetailViewModel(app, groupId) }
    val state by vm.state.collectAsStateWithLifecycle()
    // Chat unread badge (specs/group-chat.md rule 11): refreshed on appear and on realtime.
    val chatUnread: ChatUnreadViewModel = viewModel(key = "chat-unread-group-$groupId")
    val unreadByGroup by chatUnread.unread.collectAsStateWithLifecycle()
    // Coming back from add/edit: show the change right away (realtime also catches it).
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
        chatUnread.start(userId)
        if (vm.state.value.phase == GroupDetailUiState.Phase.Loaded) {
            vm.load()
            vm.loadFriendLinks(userId) // friendships may have changed in Notifications/Friends
        }
        onPauseOrDispose { }
    }
    val data = state.data
    val me = userId
    // specs/undo-delete.md
    FinishDeletesOnStop(vm::finishDeletes)
    val undoWindow = undoWindowMillis()
    val balancesUpdating = state.deletes.isBusy(groupId)
    var showJoinHint by rememberSaveable { mutableStateOf(justJoined) }
    LaunchedEffect(me) { vm.loadFriendLinks(me) }
    val isOwner = data?.info?.createdBy != null && data.info.createdBy == me
    val isDirect = data?.info?.isDirect == true
    val title = when {
        data == null -> initialName ?: str(R.string.group)
        isDirect -> str(R.string.you_and_n, data.members.firstOrNull { it.userId != me }?.firstName ?: str(R.string.friend))
        else -> data.info.name
    }

    // Rule 9: nothing else of the group, its sheets and dialogs included.
    state.closed?.let { reason ->
        Column(Modifier.fillMaxSize().testTag("group_detail_screen")) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp)) {
                IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) {
                    Icon(Icons.Filled.ArrowBack, contentDescription = str(R.string.back), tint = XpenzesColors.text)
                }
            }
            GroupGoneNotice(reason, "group", onDeleted)
        }
        return
    }

    var chatOpened by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(openChat, data != null) {
        if (openChat && data != null && !chatOpened) {
            chatOpened = true
            onOpenChat(title)
        }
    }

    var selected by remember { mutableStateOf<GroupExpense?>(null) }
    var finalizing by remember { mutableStateOf<GroupExpense?>(null) }
    // P13: open the expense once the list is loaded. Not in the list (deleted since): stay on the group.
    var expenseOpened by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(openExpense, data != null) {
        if (openExpense != null && data != null && !expenseOpened) {
            expenseOpened = true
            selected = data.expenses.firstOrNull { it.id == openExpense }
        }
    }
    var showInviteFriends by rememberSaveable { mutableStateOf(false) }
    var showInviteLink by rememberSaveable { mutableStateOf(false) }
    var showEdit by rememberSaveable { mutableStateOf(false) }
    var memberToRemove by remember { mutableStateOf<GroupMember?>(null) }
    var cardMember by remember { mutableStateOf<GroupMember?>(null) }
    var settling by remember { mutableStateOf<com.hoshizora.xpenzes.feature.balances.PairDebt?>(null) }
    var notInvolved by remember { mutableStateOf(false) }
    var nothingToExport by remember { mutableStateOf(false) }
    // leave-group.md: the confirmation (with rule 4's owner line) and the repeating expenses I'm in.
    var confirmLeave by remember { mutableStateOf<List<String>?>(null) }
    var recurring by remember { mutableStateOf<List<RecurringExpense>>(emptyList()) }
    var showSummary by rememberSaveable { mutableStateOf(false) }
    var showActivity by rememberSaveable { mutableStateOf(false) }

    Box(Modifier.fillMaxSize().testTag("group_detail_screen")) {
        Column(Modifier.fillMaxSize()) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 4.dp)) {
                IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) {
                    Icon(Icons.Filled.ArrowBack, contentDescription = str(R.string.back), tint = XpenzesColors.text)
                }
                Spacer(Modifier.weight(1f))
                // specs/activity-log.md
                if (data != null) IconButton(onClick = { showActivity = true }, modifier = Modifier.testTag("group_activity_button")) {
                    Icon(Icons.Filled.List, contentDescription = str(R.string.activity), tint = XpenzesColors.accent)
                }
                if (data != null) {
                    val ctx = LocalContext.current
                    TextButton(onClick = {
                        // Rule 4: nothing to export, or the CSV in the share sheet.
                        if (data.expenses.isEmpty()) nothingToExport = true
                        else runCatching { GroupCsv.share(ctx, GroupCsv.build(data.expenses, data.people, data.shares), GroupCsv.fileName(title)) }
                            .onFailure { vm.showError(str(R.string.could_not_create_the_csv_file)) }
                    }, modifier = Modifier.testTag("export_csv_button")) { Text(str(R.string.export), color = XpenzesColors.accent) }
                }
                if (data != null && !isDirect) {
                    TextButton(onClick = { showInviteLink = true }, modifier = Modifier.testTag("invite_link_button")) {
                        Text(str(R.string.invite_link), color = XpenzesColors.accent)
                    }
                    if (isOwner) TextButton(onClick = { showEdit = true }, modifier = Modifier.testTag("group_edit_button")) {
                        Text(str(R.string.edit), color = XpenzesColors.accent)
                    }
                    // Everyone else: the same sheet with only Archive and Leave.
                    else IconButton(onClick = { showEdit = true }, modifier = Modifier.testTag("group_settings_button")) {
                        Icon(Icons.Filled.Settings, contentDescription = str(R.string.group_settings), tint = XpenzesColors.accent)
                    }
                }
            }
            when (val phase = state.phase) {
                GroupDetailUiState.Phase.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = XpenzesColors.accent)
                }
                is GroupDetailUiState.Phase.Failed -> Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    MessageText(phase.message, isError = true)
                    PrimaryButton(str(R.string.try_again), "retry_button", vm::load)
                }
                GroupDetailUiState.Phase.Loaded -> if (data != null) LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 96.dp),
                    modifier = Modifier.fillMaxSize().testTag("expense_list"),
                ) {
                    item {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 30.sp, color = XpenzesColors.text,
                                modifier = Modifier.weight(1f).testTag("group_title"))
                            // specs/group-summary.md
                            TextButton(onClick = { showSummary = true }, modifier = Modifier.testTag("group_summary_button")) {
                                Text(str(R.string.stats), color = XpenzesColors.accent)
                            }
                            OutlinedButton(onClick = { onOpenChat(title) }, modifier = Modifier.testTag("group_chat_button")) {
                                Text(str(R.string.chat), color = XpenzesColors.accent)
                                ChatUnreadBadge(unreadByGroup[groupId]?.unreadCount ?: 0, "group_chat_unread_badge", Modifier.padding(start = 8.dp))
                            }
                        }
                        if (data.info.description != null && !isDirect) {
                            Text(data.info.description, color = XpenzesColors.textMuted, modifier = Modifier.padding(top = 4.dp))
                        }
                    }
                    item {
                        Members(
                            data, me, isOwner, isDirect, onInvite = { showInviteFriends = true }, onRemove = { memberToRemove = it },
                            // Nothing until my friendships have loaded, so existing friends never flash "+ Friend".
                            friendState = { if (state.friendLinksLoaded) GroupDetailLogic.friendState(me, it, state.friendLinks) else null },
                            onAddFriend = { vm.sendFriendRequest(it, me) },
                            onAcceptFriend = { id, m -> vm.acceptFriendRequest(id, m, me) },
                            showJoinHint = showJoinHint, onDismissJoinHint = { showJoinHint = false },
                            onOpenCard = { cardMember = it },
                        )
                    }
                    item {
                        // undo-delete.md: these still include the expense until its delete is done.
                        Balances(data, me, prefs, enabled = !balancesUpdating) { d ->
                            // Rule 2: only the two people in the debt.
                            if (d.debtorId == me || d.creditorId == me) settling = d else notInvolved = true
                        }
                    }
                    item { RecurringSection(groupId, data.expenses.size to data.members.map { it.userId }) { recurring = it } }
                    item { ExpenseFilters(state, vm) }
                    if (data.expenses.isEmpty()) item { Text(str(R.string.no_expenses_yet_add_the_first_one), color = XpenzesColors.textMuted) }
                    else if (state.visibleExpenses.isEmpty()) item { Text(str(R.string.no_expenses_match), color = XpenzesColors.textMuted) }
                    items(state.visibleExpenses, key = { it.id }) { e -> ExpenseRow(e, data.people, me) { selected = e } }
                }
            }
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.align(Alignment.BottomEnd).padding(20.dp)) {
            state.deletes.waiting?.takeIf { it.groupId == groupId }?.let { UndoDeleteBar(it, onUndo = vm::undoDelete) }
            ExtendedFloatingActionButton(
                onClick = { onAddExpense(groupId, null) },
                containerColor = XpenzesColors.accent, contentColor = XpenzesColors.background,
                icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                text = { Text(str(R.string.add_expense_2), fontWeight = FontWeight.SemiBold) },
                modifier = Modifier.testTag("add_expense_button"),
            )
        }
    }

    selected?.let { e ->
        ExpenseSheet(e, groupId, data, me, onDismiss = { selected = null }, onEdit = { selected = null; onAddExpense(groupId, e.id) },
            onAddAgain = { selected = null; onAddAgain(groupId, e.id) },
            onDelete = { vm.deleteExpense(e, undoWindow); selected = null }, onFinalize = { selected = null; finalizing = e })
    }
    finalizing?.let { e ->
        if (data != null) FinalizeSheet(groupId, e, data, me, prefs, onDismiss = { finalizing = null },
            onEditSplit = { finalizing = null; onAddExpense(groupId, e.id) },
            onFinalized = { finalizing = null; vm.load() })
    }
    cardMember?.let { m -> MemberCardSheet(m.userId, m.fullName, m.firstName) { cardMember = null } }
    if (showInviteFriends && userId != null) InviteFriendsSheet(userId, groupId, vm) { showInviteFriends = false }
    if (showSummary && data != null) GroupSummarySheet(data, title, me, prefs,
        onOpenExpense = { id -> showSummary = false; selected = data.expenses.firstOrNull { it.id == id } }) { showSummary = false }
    if (showInviteLink && data != null) InviteLinkSheet(data, isOwner, vm) { showInviteLink = false }
    if (showActivity && data != null) com.hoshizora.xpenzes.feature.activity.ActivitySheet(data.info.id) { showActivity = false }
    // Leaving warns about repeating expenses, and their section loads only once it scrolls into view.
    LaunchedEffect(showEdit) {
        if (showEdit) runCatching { RecurringApi.list(groupId) }.onSuccess { recurring = it }
    }
    if (showEdit && data != null) EditGroupSheet(data, vm, userId, isOwner, state.archived, state.savingArchived,
        leaving = state.leaving, balancesUpdating = balancesUpdating,
        onLeave = {
            when (val check = vm.leaveCheck(me)) {
                is LeaveGroupLogic.Check.Blocked -> vm.showLeaveBlocker(check.blocker)
                is LeaveGroupLogic.Check.Allowed -> confirmLeave = LeaveGroupLogic.confirmLines(
                    check.newOwner?.let { id -> data.members.firstOrNull { it.userId == id }?.fullName },
                    recurring.any { it.involves(me) })
                null -> {}
            }
        },
        onDismiss = { showEdit = false }, onGone = { showEdit = false; onDeleted() })
    settling?.let { d ->
        if (data != null) SettleUpSheet(d, groupId, title, data, me, prefs.rates,
            onSaved = { settling = null; vm.load() }, onDismiss = { settling = null })
    }
    if (notInvolved) AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { notInvolved = false }, title = { Text(str(R.string.permission_denied)) },
        text = { Text(str(R.string.only_the_two_people_in_this_debt_can_settle_it)) },
        confirmButton = { TextButton(onClick = { notInvolved = false }) { Text(str(R.string.ok)) } })
    memberToRemove?.let { m ->
        AlertDialog(modifier = Modifier.exposeTestTags(), 
            onDismissRequest = { memberToRemove = null },
            title = { Text(str(R.string.remove_member)) },
            text = { Text(str(R.string.remove_n_from_the_group, m.displayName)) },
            confirmButton = { TextButton(onClick = { vm.removeMember(m); memberToRemove = null }) { Text(str(R.string.remove), color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { memberToRemove = null }) { Text(str(R.string.cancel)) } },
        )
    }
    if (nothingToExport) AlertDialog(onDismissRequest = { nothingToExport = false },
        title = { Text(str(R.string.nothing_to_export)) }, text = { Text(str(R.string.this_group_has_no_expenses_yet)) },
        confirmButton = { TextButton(onClick = { nothingToExport = false }) { Text(str(R.string.ok)) } })
    state.leaveBlocker?.let { blocker ->
        AlertDialog(modifier = Modifier.exposeTestTags().testTag("leave_group_blocked_alert"), onDismissRequest = { vm.showLeaveBlocker(null) },
            title = { Text(str(R.string.you_cant_leave_yet)) }, text = { Text(blocker.message) },
            confirmButton = { TextButton(onClick = { vm.showLeaveBlocker(null) }) { Text(str(R.string.ok)) } })
    }
    confirmLeave?.let { lines ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { confirmLeave = null },
            title = { Text(str(R.string.leave_n, title)) },
            text = { Text(lines.joinToString("\n\n")) },
            confirmButton = { TextButton(onClick = { confirmLeave = null; vm.leave(userId) { showEdit = false; onDeleted() } },
                modifier = Modifier.testTag("leave_group_confirm_button")) { Text(str(R.string.leave), color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { confirmLeave = null }) { Text(str(R.string.cancel)) } })
    }
    state.actionError?.let { msg ->
        AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = vm::clearError, title = { Text(str(R.string.something_went_wrong)) }, text = { Text(msg) },
            confirmButton = { TextButton(onClick = vm::clearError) { Text(str(R.string.ok)) } })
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
    onOpenCard: (GroupMember) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (showJoinHint && !isDirect && data.members.any { friendState(it) == MemberFriendState.NotFriends }) {
            Row(
                verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxWidth().background(XpenzesColors.accent.copy(alpha = 0.1f), RoundedCornerShape(Radii.md))
                    .padding(12.dp).testTag("join_friends_hint"),
            ) {
                Text("👥", fontSize = 16.sp)
                Text(str(R.string.you_joined_this_group_tap_plus_next_to_someone_to_send_them),
                    color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                IconButton(onClick = onDismissJoinHint, modifier = Modifier.size(24.dp).testTag("join_friends_hint_dismiss")) {
                    Icon(Icons.Filled.Close, contentDescription = str(R.string.dismiss), tint = XpenzesColors.textMuted, modifier = Modifier.size(16.dp))
                }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(str(R.string.members))
            Spacer(Modifier.weight(1f))
            if (!isDirect) TextButton(onClick = onInvite, modifier = Modifier.testTag("invite_friend_button")) { Text("+ " + str(R.string.invite), color = XpenzesColors.accent) }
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
                    Text(if (m.userId == me) str(R.string.you) else m.firstName, color = XpenzesColors.text, style = MaterialTheme.typography.bodySmall)
                    if (m.userId == data.info.createdBy && !isDirect) Text("👑", fontSize = 10.sp)
                    if (removable) Icon(Icons.Filled.Close, contentDescription = str(R.string.remove), tint = XpenzesColors.textMuted, modifier = Modifier.size(14.dp))
                }
                if (!isDirect) MemberFriendControl(m, friendState(m), onAddFriend, onAcceptFriend)
                // specs/pay-links.md: how this member likes to be paid (not for me, not for "Deleted user").
                if (PayLinksLogic.showsCardButton(m.userId, m.fullName, me)) {
                    val label = str(R.string.how_n_likes_to_be_paid, m.firstName)
                    IconButton(onClick = { onOpenCard(m) }, modifier = Modifier.size(32.dp).testTag("member_card_button_${m.userId.lowercase()}")
                        .semantics { contentDescription = label }) {
                        Text("💸", fontSize = 14.sp)
                    }
                }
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
            Text(str(R.string.plus_friend), color = XpenzesColors.accent, style = MaterialTheme.typography.labelSmall)
        }
        is MemberFriendState.Incoming -> TextButton(onClick = { onAccept(state.requestId, m) },
            modifier = Modifier.testTag("member_accept_friend_button_${m.userId}")) {
            Text(str(R.string.accept), color = XpenzesColors.accent, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold)
        }
        MemberFriendState.Requested -> Text(str(R.string.requested), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall,
            modifier = Modifier.padding(horizontal = 8.dp).testTag("member_friend_status_${m.userId}"))
        MemberFriendState.Friends, null -> Unit
    }
}

@Composable
private fun Balances(data: GroupDetailData, me: String?, prefs: Prefs, enabled: Boolean, onTap: (com.hoshizora.xpenzes.feature.balances.PairDebt) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.alpha(if (enabled) 1f else 0.4f)) {
        SectionTitle(str(R.string.balances))
        if (data.debts.isEmpty() && data.expenses.none { it.isPending }) Text(str(R.string.everyone_is_square_no_open_debts), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
        data.debts.forEach { d ->
            fun name(id: String) = if (id == me) str(R.string.you) else data.members.firstOrNull { it.userId == id }?.firstName ?: str(R.string.someone)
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
                    .clickable(enabled = enabled) { onTap(d) }
                    .padding(14.dp)
                    .testTag("debt_row_${d.debtorId}_${d.creditorId}"),
            ) {
                Column(Modifier.weight(1f)) {
                    Text(debtSentence(name(d.debtorId), name(d.creditorId), d.debtorId == me, d.creditorId == me), color = XpenzesColors.text, fontWeight = FontWeight.Medium)
                    detail?.let { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall) }
                }
                Text(Money.format(d.amount, d.amountCurrency), color = color, fontWeight = FontWeight.SemiBold)
            }
            PendingLogic.pairNote(d.debtorId, d.creditorId, data.expenses, data.shares)?.let { PendingNote(it, Modifier.padding(horizontal = 4.dp)) }
        }
        // pending-expenses.md rule 7: a pair with only pending expenses between them (no Settle Up).
        PendingLogic.pendingOnlyPairs(data.expenses, data.shares, data.debts, data.members.map { it.userId }.toSet()).forEach { p ->
            fun name(id: String) = if (id == me) str(R.string.you) else data.members.firstOrNull { it.userId == id }?.firstName ?: str(R.string.someone)
            PendingLogic.pairNote(p.a, p.b, data.expenses, data.shares)?.let { note ->
                Column(Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(14.dp)
                    .testTag("pending_pair_${p.a}_${p.b}")) {
                    Text("${name(p.a)} & ${name(p.b)}", color = XpenzesColors.text, fontWeight = FontWeight.Medium)
                    PendingNote(note)
                }
            }
        }
    }
}

@Composable
private fun ExpenseFilters(state: GroupDetailUiState, vm: GroupDetailViewModel) {
    val data = state.data ?: return
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SectionTitle(str(R.string.expenses))
        if (data.expenses.isNotEmpty()) {
            XTextField(state.query, vm::onQuery, str(R.string.search_expenses), "expense_search_field")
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
    val payer = if (e.paidBy == me) str(R.string.you) else members.firstOrNull { it.userId == e.paidBy }?.firstName ?: str(R.string.someone)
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
            Text(str(R.string.n_paid_n2, GroupDetailLogic.payerLabel(e, payer), dateFormat.format(e.createdAt)), color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
            if (e.isPending) Text(str(R.string.not_in_balances_yet), color = XpenzesColors.warning, style = MaterialTheme.typography.labelSmall)
        }
        if (e.receiptPath != null) Text("📎", fontSize = 12.sp)
        if (e.commentCount > 0) {
            val label = strPlural(R.plurals.n_comments, e.commentCount)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp),
                modifier = Modifier.testTag("expense_comment_count_${e.id}").semantics(mergeDescendants = true) { contentDescription = label }) {
                Text("💬", fontSize = 12.sp)
                Text("${e.commentCount}", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall)
            }
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(PendingLogic.amountText(e.amount, e.currency, e.isPending), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
            if (e.isPending) PendingChip("pending_chip_${e.id}")
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ExpenseSheet(e: GroupExpense, groupId: String, data: GroupDetailData?, me: String?, onDismiss: () -> Unit, onEdit: () -> Unit, onAddAgain: () -> Unit, onDelete: () -> Unit,
                         onFinalize: () -> Unit) {
    val members = data?.people.orEmpty()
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
                .onSuccess { receipt = it }.onFailure { receiptError = str(R.string.could_not_load_the_receipt_photo) }
        }
    }
    val sheetState = rememberModalBottomSheetState()

    ModalBottomSheet(modifier = Modifier.exposeTestTags(), sheetState = sheetState, onDismissRequest = onDismiss, containerColor = XpenzesColors.surface) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.imePadding().padding(horizontal = 20.dp).padding(bottom = 32.dp).verticalScroll(rememberScrollState())) {
            Text("${category.emoji} ${category.label}", color = category.color, style = MaterialTheme.typography.bodySmall)
            Text(e.description, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text)
            Text(str(R.string.paid_by_n_n2, GroupDetailLogic.payerLabel(e, members.firstOrNull { it.userId == e.paidBy }?.displayName ?: str(R.string.unknown_member)), dateFormat.format(e.createdAt)),
                color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            GroupDetailLogic.addedByText(e, members, me)?.let {
                Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("expense_added_by_text"))
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(PendingLogic.amountText(e.amount, e.currency, e.isPending), color = XpenzesColors.text, fontSize = FontSizes.heading, fontWeight = FontWeight.SemiBold)
                if (e.isPending) PendingChip("expense_detail_pending_chip")
            }
            // pending-expenses.md: not counted yet / what the quote was.
            if (e.isPending) Text(str(R.string.not_in_balances_yet_its_added_once_its_finalized), color = XpenzesColors.warning, style = MaterialTheme.typography.bodySmall)
            else e.quotedAmount?.let {
                Text(str(R.string.quoted_n, Money.format(it, e.currency)), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("expense_quoted_text"))
            }
            if (e.isPending && canManage) PrimaryButton(str(R.string.finalize), "finalize_button_${e.id}", onFinalize)
            // multiple-payers.md: who paid what, then the shares under their own title.
            if (e.payers.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.testTag("expense_payers_list")) {
                    Text(str(R.string.paid_by), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
                    e.payers.forEach { p ->
                        Row(Modifier.testTag("expense_payer_${p.userId}")) {
                            Text(if (p.userId == me) str(R.string.you) else members.firstOrNull { it.userId == p.userId }?.displayName ?: str(R.string.someone), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                            Text(Money.format(p.amount, e.currency), color = XpenzesColors.textMuted)
                        }
                    }
                }
                Text(str(R.string.split), color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
            }
            shares.forEach { s ->
                Row {
                    Text(if (s.userId == me) str(R.string.you) else members.firstOrNull { it.userId == s.userId }?.displayName ?: str(R.string.someone), color = XpenzesColors.text, modifier = Modifier.weight(1f))
                    Text(PendingLogic.amountText(s.amount, e.currency, e.isPending), color = XpenzesColors.textMuted)
                }
            }
            // specs/expense-notes.md rule 4.
            e.note?.let { note ->
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(str(R.string.note), color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
                    SelectionContainer { Text(note, color = XpenzesColors.text, modifier = Modifier.testTag("expense_note_text")) }
                }
            }
            CommentsSection(e.id, me, groupId, expandSheet = { if (sheetState.targetValue != SheetValue.Expanded) sheetState.expand() })
            if (e.receiptPath != null) {
                receipt?.let { Image(it.asImageBitmap(), contentDescription = str(R.string.receipt), modifier = Modifier.fillMaxWidth().testTag("receipt_image")) }
                    ?: LinkButton(str(R.string.view_receipt), "view_receipt_button", { loadReceipt = true })
                receiptError?.let { MessageText(it, isError = true) }
            }
            if (canManage || !e.isSettlement) Row {
                if (canManage && !e.isSettlement) LinkButton(str(R.string.edit), "expense_edit_button", onEdit)
                // specs/duplicate-expense.md rule 1: for every member, not only who may edit.
                if (!e.isSettlement) LinkButton(str(R.string.add_again), "expense_add_again_button", onAddAgain)
                Spacer(Modifier.weight(1f))
                if (canManage) TextButton(onClick = { confirmDelete = true }, modifier = Modifier.testTag("expense_delete_button")) { Text(str(R.string.delete), color = XpenzesColors.danger) }
            }
            // specs/chat-safety.md: someone else's expense can be reported.
            val author = e.createdBy ?: e.paidBy
            if (me != null && author != me && !e.isSettlement) {
                val safety = rememberSafetyActions()
                val person = author?.let { id -> members.firstOrNull { it.userId == id } }?.let { SafetyPerson(it.userId, it.fullName) }
                TextButton(onClick = { safety.report(ReportTarget(ReportKind.Expense, "${e.id}", person)) }, modifier = Modifier.testTag("expense_report_button")) {
                    Text(str(R.string.report), color = XpenzesColors.textMuted)
                }
            }
        }
    }
    if (confirmDelete) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { confirmDelete = false },
        title = { Text(str(R.string.delete_this_expense)) }, text = { Text(str(R.string.youll_have_a_few_seconds_to_undo)) },
        confirmButton = { TextButton(onClick = { confirmDelete = false; onDelete() }) { Text(str(R.string.delete), color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text(str(R.string.cancel)) } },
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
            Text(str(R.string.invite_friends), color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)
            when {
                friends == null -> CircularProgressIndicator(color = XpenzesColors.accent)
                friends!!.isEmpty() -> Text(str(R.string.all_your_friends_are_already_in_this_group_or_you_havent_add), color = XpenzesColors.textMuted)
                else -> friends!!.forEach { f ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(f.displayName, color = XpenzesColors.text)
                            f.username?.let { Text("@$it", color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall) }
                        }
                        if (f.id in invited) Text(str(R.string.invited), color = XpenzesColors.success)
                        else TextButton(onClick = { vm.invite(f) { invited = invited + f.id } }, modifier = Modifier.testTag("invite_${f.id}")) { Text(str(R.string.invite)) }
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
                Text(str(R.string.this_group_has_no_invite_link), color = XpenzesColors.textMuted)
                return@Column
            }
            qr?.let { Image(it.asImageBitmap(), contentDescription = str(R.string.invite_qr_code), modifier = Modifier.size(220.dp).testTag("invite_qr")) }
            Text(url, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("invite_link_text"))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                TextButton(onClick = {
                    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(str(R.string.invite_link), url))
                    copied = true
                }, modifier = Modifier.testTag("invite_copy_button")) { Text(if (copied) str(R.string.copied) + " ✓" else str(R.string.copy_link), color = XpenzesColors.accent) }
                TextButton(onClick = {
                    val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                        .putExtra(Intent.EXTRA_TEXT, str(R.string.join_n_on_xpenzes_n2, data.info.name, url))
                    context.startActivity(Intent.createChooser(send, null))
                }) {
                    Icon(Icons.Filled.Share, contentDescription = null, tint = XpenzesColors.accent)
                    Spacer(Modifier.width(6.dp))
                    Text(str(R.string.share), color = XpenzesColors.accent)
                }
            }
            if (isOwner) TextButton(onClick = { confirmReset = true }, modifier = Modifier.testTag("invite_reset_button")) {
                Text(str(R.string.reset_link), color = XpenzesColors.danger)
            }
        }
    }
    if (confirmReset) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { confirmReset = false },
        title = { Text(str(R.string.reset_invite_link)) }, text = { Text(str(R.string.the_current_link_and_qr_code_will_stop_working)) },
        confirmButton = { TextButton(onClick = { confirmReset = false; vm.resetInvite() }) { Text(str(R.string.reset), color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { confirmReset = false }) { Text(str(R.string.cancel)) } },
    )
}

/**
 * Sub-slice 7: the owner renames / edits description / deletes the group; every member archives it
 * for themselves or leaves. Not used for direct groups.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun EditGroupSheet(
    data: GroupDetailData, vm: GroupDetailViewModel, userId: String?, isOwner: Boolean,
    /** null until it has been read; the button stays hidden (archive-group.md rule 9). */
    archived: Boolean?, savingArchived: Boolean, leaving: Boolean, balancesUpdating: Boolean,
    onLeave: () -> Unit, onDismiss: () -> Unit,
    /** Archived or deleted: the group's screen closes too. */
    onGone: () -> Unit,
) {
    var name by rememberSaveable { mutableStateOf(data.info.name) }
    var description by rememberSaveable { mutableStateOf(data.info.description.orEmpty()) }
    var confirmDelete by remember { mutableStateOf(false) }
    // specs/group-currency.md rule 3; null (row hidden) until loaded, or if it can't be (rule 7).
    var currency by remember { mutableStateOf<Currency?>(null) }
    LaunchedEffect(data.info.id, isOwner) { if (isOwner && currency == null) currency = GroupCurrency.load(data.info.id) }
    ModalBottomSheet(modifier = Modifier.exposeTestTags(), onDismissRequest = onDismiss, containerColor = XpenzesColors.surface,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 32.dp)) {
            Text(if (isOwner) str(R.string.edit_group) else str(R.string.group_settings),
                color = XpenzesColors.text, fontSize = FontSizes.title, fontWeight = FontWeight.SemiBold)
            if (isOwner) {
                XTextField(name, { name = it }, str(R.string.group_name), "group_name_field")
                XTextField(description, { description = it }, str(R.string.description), "group_description_field")
                currency?.let { current -> GroupCurrencyPicker(current) { currency = it } }
                PrimaryButton(str(R.string.save), "group_save_button", { vm.update(name, description, currency, onDismiss) })
            }
            Column(Modifier.padding(top = if (isOwner) 12.dp else 0.dp)) {
                // specs/archive-group.md: archiving goes back to the Groups list; unarchiving stays here.
                if (archived != null) GroupActionButton(
                    if (archived) str(R.string.unarchive_group) else str(R.string.archive_group), XpenzesColors.accent,
                    if (archived) "unarchive_group_button" else "archive_group_button",
                    enabled = !savingArchived, busy = savingArchived,
                ) { vm.setArchived(!archived) { if (!archived) onGone() } }
                // specs/leave-group.md
                GroupActionButton(str(R.string.leave_group), XpenzesColors.danger, "leave_group_button",
                    enabled = !leaving && !balancesUpdating, busy = leaving, onClick = onLeave)
                if (isOwner) GroupActionButton(str(R.string.delete_group), XpenzesColors.danger, "group_delete_button") { confirmDelete = true }
            }
        }
    }
    if (confirmDelete) AlertDialog(modifier = Modifier.exposeTestTags(), 
        onDismissRequest = { confirmDelete = false },
        title = { Text(str(R.string.delete_this_group)) },
        text = { Text(str(R.string.it_disappears_for_everyone_with_its_expenses_chat_and_photos)) },
        confirmButton = { TextButton(onClick = { confirmDelete = false; vm.deleteGroup(onGone) }) { Text(str(R.string.delete_group), color = XpenzesColors.danger) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text(str(R.string.cancel)) } },
    )
}

/** A full-width text button in the edit sheet, with progress while [busy]. */
@Composable
private fun GroupActionButton(text: String, color: Color, tag: String, enabled: Boolean = true, busy: Boolean = false, onClick: () -> Unit) {
    TextButton(onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag(tag)) {
        if (busy) CircularProgressIndicator(color = color, strokeWidth = 2.dp, modifier = Modifier.size(18.dp).padding(end = 4.dp))
        Text(text, color = color, fontWeight = FontWeight.SemiBold)
    }
}
