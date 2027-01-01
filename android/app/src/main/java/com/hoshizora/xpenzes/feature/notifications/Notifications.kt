package com.hoshizora.xpenzes.feature.notifications

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.viewModelScope
import com.hoshizora.xpenzes.core.AppScope
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.onJoined
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.exposeTestTags
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Count
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.RealtimeChannel
import io.github.jan.supabase.realtime.channel
import io.github.jan.supabase.realtime.postgresChangeFlow
import io.github.jan.supabase.realtime.realtime
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.launchIn
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import kotlinx.coroutines.plus
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.RelativeTime
import com.hoshizora.xpenzes.feature.safety.PersonMenuButton
import com.hoshizora.xpenzes.feature.safety.SafetyPerson
import com.hoshizora.xpenzes.feature.safety.rememberSafetyActions
import com.hoshizora.xpenzes.core.l10n.str
import kotlinx.serialization.json.JsonObject

object NotificationsApi {
    data class FriendRequest(val id: Long, val senderId: String, val name: String, val username: String?)
    data class GroupInvite(val id: Long, val groupName: String)
    data class Item(val id: Long, val type: String, val message: String, val createdAt: Instant, val isRead: Boolean,
                    val kind: String? = null, val params: JsonObject? = null) {
        /** Rules 10-11 of specs/localization.md: the localized title, by kind when known, else by type. */
        val title: String get() = NotificationRenderer.title(kind, type)
        /** The line under the title, rendered from kind + params when shown so it follows the app language; else the English message. */
        val text: String get() = NotificationRenderer.text(kind, params) ?: message
        val emoji: String get() = NotificationRenderer.emoji(kind, type)
        /** notifications.md P13: a comment row opens its expense when tapped. */
        val commentTarget: CommentTarget? get() = CommentTarget.from(kind, params)
    }
    data class Inbox(val requests: List<FriendRequest> = emptyList(), val invites: List<GroupInvite> = emptyList(), val items: List<Item> = emptyList()) {
        /** Rule 7: without the notification rows up to [id]. Requests, invites and newer rows stay. */
        fun clearing(id: Long) = copy(items = items.filter { it.id > id })

        /** Rule 7: a failed "Clear all" puts its rows back, keeping any that arrived meanwhile. */
        fun restoring(cleared: List<Item>) = copy(items = (items + cleared).distinctBy { it.id }.sortedByDescending { it.createdAt })
    }

    @Serializable private data class Profile(@SerialName("full_name") val fullName: String? = null, val username: String? = null)
    @Serializable private data class RequestRow(val id: Long, @SerialName("user_id") val userId: String, val profiles: Profile? = null)
    @Serializable private data class GroupName(val name: String? = null)
    @Serializable private data class InviteRow(val id: Long, val groups: GroupName? = null)
    @Serializable private data class ItemRow(val id: Long, val type: String, val message: String, @SerialName("created_at") val createdAt: String,
                                             @SerialName("is_read") val isRead: Boolean? = null,
                                             val kind: String? = null, val params: JsonObject? = null)
    @Serializable private data class IdRow(val id: Long)
    @Serializable private data class KindRow(val kind: String? = null, val params: JsonObject? = null)
    @Serializable private data class NewFriend(@SerialName("user_id") val userId: String, @SerialName("friend_id") val friendId: String, val status: String)

    /** Rule 1. */
    suspend fun load(me: String): Inbox = coroutineScope {
        val c = Backend.client
        val requests = async {
            c.from("friends").select(Columns.raw("id, user_id, profiles!friends_user_id_fkey(full_name, username)")) {
                filter { eq("friend_id", me); eq("status", "pending") }
            }.decodeList<RequestRow>()
        }
        val invites = async {
            c.from("group_members").select(Columns.raw("id, groups(name)")) { filter { eq("user_id", me); eq("status", "pending") } }.decodeList<InviteRow>()
        }
        val items = async {
            c.from("notifications").select(Columns.list("id", "type", "message", "created_at", "is_read", "kind", "params")) {
                filter { eq("user_id", me) }; order("created_at", Order.DESCENDING); limit(100)
            }.decodeList<ItemRow>()
        }
        Inbox(
            requests.await().map { FriendRequest(it.id, it.userId, it.profiles?.fullName?.trim()?.takeIf(String::isNotEmpty) ?: str(R.string.unknown), it.profiles?.username) },
            invites.await().map { GroupInvite(it.id, it.groups?.name?.trim()?.takeIf(String::isNotEmpty) ?: str(R.string.unknown_group)) },
            items.await().map { Item(it.id, it.type, it.message, OffsetDateTime.parse(it.createdAt).toInstant(), it.isRead ?: false, it.kind, it.params) },
        )
    }

    /**
     * P13: the expense a tapped comment push points at, read from my own notification row. Null when the
     * row is gone (comment or expense deleted, row dismissed) or has no usable target.
     */
    suspend fun commentTarget(notificationId: Long): CommentTarget? =
        Backend.client.from("notifications").select(Columns.list("kind", "params")) {
            filter { eq("id", notificationId) }; limit(1)
        }.decodeList<KindRow>().firstOrNull()?.let { CommentTarget.from(it.kind, it.params) }

    suspend fun markAllRead(me: String) {
        Backend.client.from("notifications").update(mapOf("is_read" to true)) { filter { eq("user_id", me); eq("is_read", false) } }
    }

    /** friends.md rule 3: accept their row, then make sure mine exists as accepted. */
    suspend fun acceptFriend(r: FriendRequest, me: String) {
        val c = Backend.client
        c.from("friends").update(mapOf("status" to "accepted")) { filter { eq("id", r.id) } }
        val mine = c.from("friends").select(Columns.list("id")) { filter { eq("user_id", me); eq("friend_id", r.senderId) } }.decodeList<IdRow>()
        if (mine.isNotEmpty()) c.from("friends").update(mapOf("status" to "accepted")) { filter { eq("id", mine.first().id) } }
        else c.from("friends").insert(NewFriend(me, r.senderId, "accepted"))
    }

    suspend fun declineFriend(r: FriendRequest) { Backend.client.from("friends").delete { filter { eq("id", r.id) } } }
    suspend fun acceptInvite(i: GroupInvite) { Backend.client.from("group_members").update(mapOf("status" to "accepted")) { filter { eq("id", i.id) } } }
    suspend fun declineInvite(i: GroupInvite) { Backend.client.from("group_members").delete { filter { eq("id", i.id) } } }
    suspend fun dismiss(item: Item) { Backend.client.from("notifications").delete { filter { eq("id", item.id) } } }

    /** Rule 7: every row of mine up to [id], also those beyond the 100 the list loads. */
    suspend fun clearAll(me: String, id: Long) {
        Backend.client.from("notifications").delete { filter { eq("user_id", me); lte("id", id) } }
    }

    suspend fun unreadCount(me: String): Long =
        Backend.client.from("notifications").select(Columns.list("id")) {
            count(Count.EXACT); head = true
            filter { eq("user_id", me); eq("is_read", false) }
        }.countOrNull() ?: 0
}

/** Unread badge, refreshed over Realtime channel notifications-<userId> (rule 5). Activity-scoped. */
class NotificationBadgeViewModel : ViewModel() {
    private val _unread = MutableStateFlow(0L)
    val unread: StateFlow<Long> = _unread.asStateFlow()
    private var userId: String? = null
    private var channel: RealtimeChannel? = null
    private var listener: Job? = null
    private var joins: Job? = null

    fun start(me: String?) {
        if (me == userId) return
        stop()
        userId = me ?: return
        refresh()
        // Unique per subscription, so restarting (sign out / in) never reuses a joined channel.
        val ch = Backend.client.channel("notifications-$me-${java.util.UUID.randomUUID()}")
        listener = ch.postgresChangeFlow<PostgresAction>(schema = "public") {
            table = "notifications"; filter("user_id", FilterOperator.EQ, me)
        }.onEach { refresh() }.launchIn(viewModelScope)
        joins = Job().also { ch.onJoined(viewModelScope + it) { refresh() } }
        channel = ch
        viewModelScope.launch { runCatching { ch.subscribe() } }
    }

    fun refresh() {
        val me = userId ?: return
        viewModelScope.launch { runCatching { NotificationsApi.unreadCount(me) }.onSuccess { if (me == userId) _unread.value = it } }
    }

    fun clear() { _unread.value = 0 }

    fun stop() {
        listener?.cancel(); listener = null
        joins?.cancel(); joins = null
        channel?.let { ch -> com.hoshizora.xpenzes.core.AppScope.launch { runCatching { Backend.client.realtime.removeChannel(ch) } } }
        channel = null; userId = null; _unread.value = 0
    }

    override fun onCleared() = stop()
}

/** Rule 11 of specs/expense-comments.md: a comment notification rendered from params, else null (show `message`). */
object CommentNotification {
    fun render(kind: String?, params: JsonObject?): String? =
        if (kind == "comment") NotificationRenderer.text(kind, params) else null
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NotificationsScreen(userId: String?, badge: NotificationBadgeViewModel, onOpenExpense: (CommentTarget) -> Unit = {}) {
    var inbox by remember { mutableStateOf<NotificationsApi.Inbox?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var refreshing by remember { mutableStateOf(false) }
    // Newest row when "Clear all" was tapped; non-null while the confirmation shows.
    var confirmClearUpTo by remember { mutableStateOf<Long?>(null) }
    // Rows up to this id are cleared, so a load that was already running can't bring them back.
    var clearedUpTo by remember(userId) { mutableStateOf<Long?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val me = userId ?: run { inbox = NotificationsApi.Inbox(); return }
        runCatching { NotificationsApi.load(me) }
            .onSuccess { box ->
                inbox = clearedUpTo?.let(box::clearing) ?: box; error = null
                // Rule 4: viewing the list marks it read; the badge clears.
                if (box.items.any { !it.isRead }) runCatching { NotificationsApi.markAllRead(me) }
                badge.clear()
            }
            .onFailure { error = AuthApiError.from(it).userMessage }
    }
    fun run(action: suspend () -> Unit) = scope.launch {
        runCatching { action() }.onFailure { error = AuthApiError.from(it).userMessage }
        load()
    }
    val safety = rememberSafetyActions(onBlocked = { scope.launch { load() } })
    // Rule 7: optimistic; the rows come back with the error if the delete fails.
    fun clearAll(id: Long) {
        val me = userId ?: return
        val before = inbox ?: return
        val cleared = before.items.filter { it.id <= id }
        val previous = clearedUpTo
        clearedUpTo = id; inbox = before.clearing(id); error = null
        // AppScope: leaving the screen right after confirming must not cancel the delete.
        val request = AppScope.async { runCatching { NotificationsApi.clearAll(me, id) } }
        scope.launch {
            request.await()
                .onSuccess { badge.refresh() }
                .onFailure { clearedUpTo = previous; inbox = inbox?.restoring(cleared); error = AuthApiError.from(it).userMessage }
        }
    }
    LifecycleResumeEffect(userId) { val job = scope.launch { load() }; onPauseOrDispose { job.cancel() } }
    // Rule 5: a new notification while this screen is showing reloads the list (and marks it read).
    val unread by badge.unread.collectAsState()
    LaunchedEffect(unread) { if (unread > 0 && inbox != null) load() }

    confirmClearUpTo?.let { id ->
        AlertDialog(
            modifier = Modifier.exposeTestTags(),
            onDismissRequest = { confirmClearUpTo = null },
            title = { Text(str(R.string.clear_all_notifications)) },
            text = { Text(str(R.string.this_cant_be_undone_friend_requests_and_group_invites_stay)) },
            confirmButton = {
                TextButton(onClick = { confirmClearUpTo = null; clearAll(id) }, modifier = Modifier.testTag("notifications_clear_all_confirm")) {
                    Text(str(R.string.clear_all), color = XpenzesColors.danger)
                }
            },
            dismissButton = { TextButton(onClick = { confirmClearUpTo = null }) { Text(str(R.string.cancel)) } },
        )
    }

    Column(Modifier.fillMaxSize().testTag("notifications_screen")) {
        Text(str(R.string.notifications), fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 28.sp, color = XpenzesColors.text,
            modifier = Modifier.padding(start = 20.dp, top = 12.dp, bottom = 4.dp))
        error?.let { MessageText(it, isError = true, modifier = Modifier.padding(horizontal = 20.dp)) }
        val box = inbox
        if (box == null) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { if (error == null) CircularProgressIndicator(color = XpenzesColors.accent) }
            return@Column
        }
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = { scope.launch { refreshing = true; load(); refreshing = false } }) {
            LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(20.dp),
                modifier = Modifier.fillMaxSize().testTag("notifications_list")) {
                item { Section(str(R.string.friend_requests)) }
                if (box.requests.isEmpty()) item { Empty(str(R.string.no_pending_friend_requests)) }
                items(box.requests, key = { "r${it.id}" }) { r ->
                    Row_("👋", r.name, str(R.string.wants_to_be_friends)) {
                        Actions("friend_request_accept_${r.id}", "friend_request_decline_${r.id}",
                            onAccept = { run { NotificationsApi.acceptFriend(r, userId!!) } }, onDecline = { run { NotificationsApi.declineFriend(r) } })
                        PersonMenuButton(SafetyPerson(r.senderId, r.name), safety)
                    }
                }
                item { Section(str(R.string.group_invites)) }
                if (box.invites.isEmpty()) item { Empty(str(R.string.no_pending_group_invites)) }
                items(box.invites, key = { "i${it.id}" }) { i ->
                    Row_("👥", i.groupName, str(R.string.invited_you_to_join)) {
                        Actions("group_invite_accept_${i.id}", "group_invite_decline_${i.id}",
                            onAccept = { run { NotificationsApi.acceptInvite(i) } }, onDecline = { run { NotificationsApi.declineInvite(i) } })
                    }
                }
                item {
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                        Section(str(R.string.recent_activity), Modifier.weight(1f))
                        box.items.maxOfOrNull { it.id }?.let { newest ->
                            TextButton(onClick = { confirmClearUpTo = newest }, modifier = Modifier.testTag("notifications_clear_all_button")) {
                                Text(str(R.string.clear_all), color = XpenzesColors.accent)
                            }
                        }
                    }
                }
                if (box.items.isEmpty()) item { Empty(str(R.string.no_recent_activity)) }
                items(box.items, key = { "n${it.id}" }) { n ->
                    // P13: a comment row opens its expense; other rows do nothing on tap.
                    val target = n.commentTarget
                    Row_(n.emoji, n.title, n.text, RelativeTime.format(n.createdAt), unread = !n.isRead, tag = "notification_row_${n.id}",
                        onClick = target?.let { t -> { onOpenExpense(t) } }) {
                        IconButton(onClick = {
                            inbox = box.copy(items = box.items.filterNot { it.id == n.id }) // optimistic, like legacy
                            scope.launch { runCatching { NotificationsApi.dismiss(n) } }
                        }, modifier = Modifier.testTag("notification_dismiss_${n.id}")) { Icon(Icons.Filled.Close, str(R.string.dismiss), tint = XpenzesColors.textMuted) }
                    }
                }
            }
        }
    }
}

@Composable private fun Section(t: String, modifier: Modifier = Modifier) = Text(t, color = XpenzesColors.text, fontWeight = FontWeight.SemiBold, modifier = modifier.padding(top = 8.dp))
@Composable private fun Empty(t: String) = Text(t, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)

@Composable
private fun Row_(emoji: String, title: String, subtitle: String, date: String? = null, unread: Boolean = false, tag: String? = null,
                 onClick: (() -> Unit)? = null, trailing: @Composable () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(Radii.md))
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            .background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(12.dp)
            .then(if (tag != null) Modifier.testTag(tag) else Modifier)) {
        Text(emoji, fontSize = 20.sp)
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, color = XpenzesColors.text, fontWeight = FontWeight.SemiBold)
                if (unread) Box(Modifier.size(7.dp).background(XpenzesColors.accent, CircleShape))
            }
            Text(subtitle, color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall)
            date?.let { Text(it, color = XpenzesColors.textMuted, style = MaterialTheme.typography.labelSmall) }
        }
        trailing()
    }
}

@Composable
private fun Actions(acceptTag: String, declineTag: String, onAccept: () -> Unit, onDecline: () -> Unit) {
    Row {
        IconButton(onClick = onAccept, modifier = Modifier.testTag(acceptTag)) { Icon(Icons.Filled.Check, str(R.string.accept), tint = XpenzesColors.success) }
        IconButton(onClick = onDecline, modifier = Modifier.testTag(declineTag)) { Icon(Icons.Filled.Close, str(R.string.decline), tint = XpenzesColors.danger) }
    }
}
