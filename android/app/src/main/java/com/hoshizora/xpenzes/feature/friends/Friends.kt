package com.hoshizora.xpenzes.feature.friends

import com.hoshizora.xpenzes.ui.components.exposeTestTags
import androidx.compose.foundation.background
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.feature.auth.AuthApiError
import com.hoshizora.xpenzes.feature.groups.FriendProfile
import com.hoshizora.xpenzes.feature.groups.GroupsApi
import com.hoshizora.xpenzes.feature.safety.PersonMenuButton
import com.hoshizora.xpenzes.feature.safety.SafetyPerson
import com.hoshizora.xpenzes.feature.safety.rememberSafetyActions
import com.hoshizora.xpenzes.ui.components.MessageText
import com.hoshizora.xpenzes.ui.components.XTextField
import com.hoshizora.xpenzes.ui.theme.DisplayFont
import com.hoshizora.xpenzes.ui.theme.Radii
import com.hoshizora.xpenzes.ui.theme.XpenzesColors
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

object FriendsApi {
    enum class RequestResult { SENT, ALREADY_FRIENDS, ALREADY_PENDING }

    @Serializable private data class StatusRow(val status: String? = null)
    @Serializable private data class NewRow(@SerialName("user_id") val userId: String, @SerialName("friend_id") val friendId: String, val status: String)

    suspend fun friends(userId: String): List<FriendProfile> = GroupsApi.friends(userId)

    /** Characters that would change the meaning of a PostgREST `or(...)` filter. */
    fun sanitizedQuery(text: String): String = text.trim().filterNot { it in ",()*%\\:\"" }

    /** Rule 2: username or name (case-insensitive), excluding me, 10 results. */
    suspend fun search(text: String, me: String): List<FriendProfile> {
        val q = sanitizedQuery(text)
        if (q.isEmpty()) return emptyList()
        return Backend.client.from("profiles").select(Columns.list("id", "full_name", "username")) {
            filter { or { ilike("username", "%$q%"); ilike("full_name", "%$q%") }; neq("id", me) }
            limit(10)
        }.decodeList<FriendProfile>()
    }

    /** Rule 2: an existing row either way means already friends / already pending. */
    suspend fun sendRequest(other: String, me: String): RequestResult {
        val existing = Backend.client.from("friends").select(Columns.list("status")) {
            filter {
                or {
                    and { eq("user_id", me); eq("friend_id", other) }
                    and { eq("user_id", other); eq("friend_id", me) }
                }
            }
        }.decodeList<StatusRow>()
        if (existing.isNotEmpty()) {
            return if (existing.any { it.status == "accepted" }) RequestResult.ALREADY_FRIENDS else RequestResult.ALREADY_PENDING
        }
        Backend.client.from("friends").insert(NewRow(me, other, "pending"))
        return RequestResult.SENT
    }

    /** Rule 5: delete both rows. */
    suspend fun remove(friend: String, me: String) {
        // One request, so it can't stop halfway and leave one of us still a friend.
        Backend.client.from("friends").delete {
            filter {
                or {
                    and { eq("user_id", me); eq("friend_id", friend) }
                    and { eq("user_id", friend); eq("friend_id", me) }
                }
            }
        }
    }

    /** Rule 4: the hidden two-person group used for 1:1 expenses. */
    suspend fun directGroup(friend: String): String =
        Backend.client.postgrest.rpc("get_or_create_direct_group", buildJsonObject { put("p_friend", friend) }).decodeAs<String>()
}

@Composable
private fun Header(title: String, onBack: () -> Unit, action: @Composable () -> Unit = {}) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(4.dp)) {
        IconButton(onClick = onBack, modifier = Modifier.testTag("back_button")) { Icon(Icons.Filled.ArrowBack, str(R.string.back), tint = XpenzesColors.text) }
        Text(title, fontFamily = DisplayFont, fontWeight = FontWeight.SemiBold, fontSize = 26.sp, color = XpenzesColors.text, modifier = Modifier.weight(1f))
        action()
    }
}

@Composable
fun FriendsScreen(userId: String?, onBack: () -> Unit, onAddFriend: () -> Unit, onDirectExpense: (groupId: String) -> Unit) {
    var friends by remember { mutableStateOf<List<FriendProfile>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var toRemove by remember { mutableStateOf<FriendProfile?>(null) }
    var opening by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    suspend fun load() {
        val me = userId ?: run { friends = emptyList(); return }
        runCatching { FriendsApi.friends(me) }.onSuccess { friends = it; error = null }.onFailure { error = AuthApiError.from(it).userMessage }
    }
    LaunchedEffect(userId) { load() }
    val safety = rememberSafetyActions(onBlocked = { scope.launch { load() } })

    Column(Modifier.fillMaxSize().testTag("friends_screen")) {
        Header(str(R.string.friends), onBack) {
            IconButton(onClick = onAddFriend, modifier = Modifier.testTag("add_friend_button")) { Icon(Icons.Filled.Add, str(R.string.add_friend), tint = XpenzesColors.accent) }
        }
        error?.let { MessageText(it, isError = true, modifier = Modifier.padding(20.dp)) }
        when {
            friends == null && error == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = XpenzesColors.accent) }
            // The list (friends_list) is shown even when empty, with the empty text as its only row, as on iOS.
            else -> LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(20.dp), modifier = Modifier.testTag("friends_list")) {
                if (friends?.isEmpty() == true) item {
                    Text(str(R.string.no_friends_yet_add_someone_by_their_username), color = XpenzesColors.textMuted)
                }
                items(friends.orEmpty(), key = { it.id }) { f ->
                    Row(verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(start = 14.dp).testTag("friend_row_${f.id}")) {
                        Column(Modifier.weight(1f).padding(vertical = 12.dp)) {
                            Text(f.displayName, color = XpenzesColors.text, fontWeight = FontWeight.Medium)
                            f.username?.let { Text("@$it", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
                        }
                        if (opening == f.id) CircularProgressIndicator(Modifier.size(20.dp), color = XpenzesColors.accent)
                        else IconButton(onClick = {
                            opening = f.id
                            scope.launch {
                                runCatching { FriendsApi.directGroup(f.id) }
                                    .onSuccess(onDirectExpense).onFailure { error = AuthApiError.from(it).userMessage }
                                opening = null
                            }
                        }, modifier = Modifier.testTag("friend_add_expense_button_${f.id}")) { Icon(Icons.Filled.Add, str(R.string.add_expense_with_n, f.displayName), tint = XpenzesColors.accent) }
                        IconButton(onClick = { toRemove = f }, modifier = Modifier.testTag("friend_remove_button_${f.id}")) {
                            Icon(Icons.Filled.Delete, str(R.string.remove_n, f.displayName), tint = XpenzesColors.textMuted)
                        }
                        PersonMenuButton(SafetyPerson(f.id, f.displayName), safety)
                    }
                }
            }
        }
    }
    toRemove?.let { f ->
        AlertDialog(modifier = Modifier.exposeTestTags(), 
            onDismissRequest = { toRemove = null },
            title = { Text(str(R.string.remove_friend)) },
            text = { Text(str(R.string.your_shared_expenses_stay_you_just_wont_be_friends_with_n_an, f.displayName)) },
            confirmButton = { TextButton(onClick = {
                toRemove = null
                scope.launch {
                    runCatching { FriendsApi.remove(f.id, userId ?: return@launch) }.onFailure { error = AuthApiError.from(it).userMessage }
                    load()
                }
            }) { Text(str(R.string.remove), color = XpenzesColors.danger) } },
            dismissButton = { TextButton(onClick = { toRemove = null }) { Text(str(R.string.cancel)) } },
        )
    }
}

@Composable
fun AddFriendScreen(userId: String?, onBack: () -> Unit) {
    var query by remember { mutableStateOf("") }
    var results by remember { mutableStateOf<List<FriendProfile>>(emptyList()) }
    var searching by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf<Pair<String, String>?>(null) }
    val scope = rememberCoroutineScope()
    val safety = rememberSafetyActions()
    fun search() {
        val me = userId ?: return
        searching = true
        scope.launch {
            runCatching { FriendsApi.search(query, me) }.onSuccess { results = it }.onFailure { notice = str(R.string.error) to AuthApiError.from(it).userMessage }
            searching = false
        }
    }

    Column(Modifier.fillMaxSize().testTag("add_friend_screen")) {
        Header(str(R.string.add_friend), onBack)
        Column(verticalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(20.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                XTextField(query, { query = it }, str(R.string.search_by_username_or_name), "friend_search_field", modifier = Modifier.weight(1f))
                IconButton(onClick = ::search, modifier = Modifier.testTag("friend_search_button")) { Icon(Icons.Filled.Search, str(R.string.search), tint = XpenzesColors.accent) }
            }
            if (searching) CircularProgressIndicator(color = XpenzesColors.accent)
            results.forEach { p ->
                Row(verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().background(XpenzesColors.surface, RoundedCornerShape(Radii.md)).padding(14.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(p.displayName, color = XpenzesColors.text)
                        p.username?.let { Text("@$it", color = XpenzesColors.textMuted, style = MaterialTheme.typography.bodySmall) }
                    }
                    TextButton(onClick = {
                        val me = userId ?: return@TextButton
                        scope.launch {
                            notice = runCatching { FriendsApi.sendRequest(p.id, me) }.fold(
                                onSuccess = {
                                    when (it) {
                                        FriendsApi.RequestResult.SENT -> str(R.string.success) to str(R.string.friend_request_sent)
                                        FriendsApi.RequestResult.ALREADY_FRIENDS -> str(R.string.notice) to str(R.string.you_are_already_friends_with_this_user)
                                        FriendsApi.RequestResult.ALREADY_PENDING -> str(R.string.notice) to str(R.string.a_friend_request_is_already_pending)
                                    }
                                },
                                onFailure = { str(R.string.error) to AuthApiError.from(it).userMessage },
                            )
                        }
                    }, modifier = Modifier.testTag("send_friend_request_button")) { Text(str(R.string.add), color = XpenzesColors.accent) }
                    PersonMenuButton(SafetyPerson(p.id, p.displayName), safety)
                }
            }
        }
    }
    notice?.let { (t, m) -> AlertDialog(modifier = Modifier.exposeTestTags(), onDismissRequest = { notice = null }, title = { Text(t) }, text = { Text(m) },
        confirmButton = { TextButton(onClick = { notice = null }) { Text(str(R.string.ok)) } }) }
}
