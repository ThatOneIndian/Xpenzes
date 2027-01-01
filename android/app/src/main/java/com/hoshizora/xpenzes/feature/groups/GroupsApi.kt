package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.core.money.Currency
import android.content.Context
import androidx.core.content.edit
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.INVITE_BASE_URL
import com.hoshizora.xpenzes.feature.groupdetail.GroupDetailApi
import io.github.jan.supabase.postgrest.from
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import com.hoshizora.xpenzes.feature.comments.memberFirstName

/** Invite links (legacy utils/invite.ts, shared/fixtures/invite.json). */
object Invite {
    private val CODE = Regex("/join/([A-Za-z0-9]+)")

    /** The link people share: https, so it works without the app (specs/invite-links.md). */
    fun url(code: String) = "$INVITE_BASE_URL/join/$code"

    /** The alphanumeric segment after `/join/` in any URL: the https link or the older `hoshizora-xpenzes://join/<code>`. */
    fun code(url: String?): String? = url?.let { CODE.find(it)?.groupValues?.get(1) }
}

@Serializable
data class GroupSummary(val id: String, val name: String, val isDirect: Boolean)

@Serializable
data class FriendProfile(
    val id: String,
    @SerialName("full_name") val fullName: String? = null,
    val username: String? = null,
) {
    val displayName: String get() = fullName?.trim()?.takeIf { it.isNotEmpty() } ?: username ?: str(R.string.friend)
    val firstName: String get() = displayName.split(" ").first()
}

object GroupsApi {
    @Serializable private data class GroupRef(val id: String, val name: String? = null, @SerialName("is_direct") val isDirect: Boolean = false)
    @Serializable private data class MemberRow(@SerialName("group_id") val groupId: String, val groups: GroupRef? = null)
    @Serializable private data class ProfileName(@SerialName("full_name") val fullName: String? = null)
    @Serializable private data class OtherRow(@SerialName("group_id") val groupId: String, val profiles: ProfileName? = null)
    @Serializable private data class FriendLink(@SerialName("friend_id") val friendId: String)
    @Serializable private data class NewGroup(
        val name: String, val description: String?, @SerialName("created_by") val createdBy: String,
        @SerialName("default_currency") val defaultCurrency: String,
    )
    @Serializable private data class Created(val id: String)
    @Serializable private data class NewMember(@SerialName("group_id") val groupId: String, @SerialName("user_id") val userId: String, val status: String)

    /** Accepted groups. Direct (1:1) groups are named "You & <friend's first name>". */
    suspend fun myGroups(userId: String): List<GroupSummary> {
        val rows = Backend.client.from("group_members").select(Columns.raw("group_id, groups(id, name, is_direct)")) {
            filter { eq("user_id", userId); eq("status", "accepted") }
        }.decodeList<MemberRow>()

        val directIds = rows.filter { it.groups?.isDirect == true }.map { it.groupId }
        val directNames = if (directIds.isEmpty()) emptyMap() else
            Backend.client.from("group_members").select(Columns.raw("group_id, profiles(full_name)")) {
                filter { isIn("group_id", directIds); neq("user_id", userId) }
            }.decodeList<OtherRow>().associate { o ->
                val first = memberFirstName(o.profiles?.fullName) ?: str(R.string.friend)
                o.groupId to str(R.string.you_and_n, first)
            }

        return rows.map { r ->
            val direct = r.groups?.isDirect ?: false
            val name = if (direct) directNames[r.groupId] ?: str(R.string.direct)
            else r.groups?.name?.trim()?.takeIf { it.isNotEmpty() } ?: str(R.string.unnamed_group)
            GroupSummary(r.groupId, name, direct)
        }
    }

    suspend fun friends(userId: String): List<FriendProfile> {
        val ids = Backend.client.from("friends").select(Columns.list("friend_id")) {
            filter { eq("user_id", userId); eq("status", "accepted") }
        }.decodeList<FriendLink>().map { it.friendId }
        if (ids.isEmpty()) return emptyList()
        return Backend.client.from("profiles").select(Columns.list("id", "full_name", "username")) {
            filter { isIn("id", ids) }
        }.decodeList<FriendProfile>().sortedBy { it.displayName.lowercase() }
    }

    /** Rule 3: the group, then me as accepted and each chosen friend as pending. */
    suspend fun createGroup(name: String, description: String?, defaultCurrency: Currency, creator: String, inviting: List<String>): String {
        val group = Backend.client.from("groups").insert(NewGroup(name, description, creator, defaultCurrency.code)) {
            select(Columns.list("id"))
        }.decodeSingle<Created>()
        val members = listOf(NewMember(group.id, creator, "accepted")) + inviting.map { NewMember(group.id, it, "pending") }
        try {
            Backend.client.from("group_members").insert(members)
        } catch (e: Throwable) {
            // Don't leave a group nobody is in behind.
            withContext(NonCancellable) { runCatching { GroupDetailApi.deleteGroup(group.id) } }
            throw e
        }
        return group.id
    }

    /** Rule 4. Errors carry the server's text. */
    suspend fun join(code: String): String =
        Backend.client.postgrest.rpc("join_group_by_invite", buildJsonObject { put("p_code", code) })
            .decodeAs<String>()
}

/** Pinned groups live on the device, per user (rule 2; legacy key `@pinned_groups_<userId>`). */
class GroupPins(context: Context, private val userId: String) {
    private val prefs = context.getSharedPreferences("xpenzes_pins", Context.MODE_PRIVATE)
    private val key get() = "@pinned_groups_$userId"

    val ids: List<String> get() = prefs.getString(key, null)?.split(",")?.filter { it.isNotEmpty() } ?: emptyList()

    /** Newly pinned groups go first. */
    fun toggle(id: String) {
        val current = ids.toMutableList()
        if (!current.remove(id)) current.add(0, id)
        prefs.edit { putString(key, current.joinToString(",")) }
    }

    companion object {
        /** Pinned first, otherwise keeping the list order (stable, like legacy). */
        fun sorted(groups: List<GroupSummary>, pins: List<String>) =
            groups.filter { it.id in pins } + groups.filter { it.id !in pins }
    }
}
