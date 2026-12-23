package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** Groups I hid from my own list (specs/archive-group.md). */
object GroupArchive {
    /**
     * [active] is the main list (pinned first, archived left out); [archived] is the "Archived"
     * section, in list order (rules 6 and 7: pins are ignored).
     */
    data class Sections(val active: List<GroupSummary>, val archived: List<GroupSummary>)

    fun sections(groups: List<GroupSummary>, pins: List<String>, archived: Set<String>): Sections {
        val (hidden, shown) = groups.partition { it.id in archived }
        return Sections(GroupPins.sorted(shown, pins), hidden)
    }
}

object GroupArchiveApi {
    @Serializable private data class Row(@SerialName("group_id") val groupId: String)

    /** RLS returns only my rows. */
    suspend fun archivedIds(): Set<String> =
        Backend.client.from("group_archives").select(Columns.list("group_id")).decodeList<Row>().map { it.groupId }.toSet()

    /** Rule 9: already archived (on another device) counts as success. */
    suspend fun archive(groupId: String) {
        Backend.client.from("group_archives").upsert(Row(groupId)) {
            onConflict = "group_id,user_id"
            ignoreDuplicates = true
        }
    }

    suspend fun unarchive(groupId: String) {
        Backend.client.from("group_archives").delete { filter { eq("group_id", groupId) } }
    }
}
