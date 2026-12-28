package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str
import io.github.jan.supabase.postgrest.postgrest
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** A group any of its members can still bring back (specs/deleted-groups.md). */
data class DeletedGroup(val id: String, val name: String, val deletedBy: String?, val daysLeft: Int)

@Serializable
internal data class DeletedGroupDto(
    @SerialName("group_id") val groupId: String,
    val name: String? = null,
    @SerialName("deleted_by_name") val deletedByName: String? = null,
    @SerialName("days_left") val daysLeft: Int,
) {
    fun toGroup() = DeletedGroup(
        groupId,
        name?.trim()?.takeIf { it.isNotEmpty() } ?: str(R.string.unnamed_group),
        // Someone who deleted their account since is not worth naming (rule 3).
        deletedByName?.trim()?.takeIf { it.isNotEmpty() && it != "Deleted user" },
        daysLeft,
    )
}

object DeletedGroupsApi {
    /** Latest first. */
    suspend fun list(): List<DeletedGroup> =
        Backend.client.postgrest.rpc("get_deleted_groups").decodeList<DeletedGroupDto>().map { it.toGroup() }

    /** False when it is too late, or it isn't mine to restore. */
    suspend fun restore(groupId: String): Boolean =
        Backend.client.postgrest.rpc("restore_group", buildJsonObject { put("p_group_id", groupId) }).decodeAs<String>() == "restored"
}
