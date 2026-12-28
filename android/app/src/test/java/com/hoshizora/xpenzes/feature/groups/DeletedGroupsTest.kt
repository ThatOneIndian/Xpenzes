package com.hoshizora.xpenzes.feature.groups

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Test

/** specs/deleted-groups.md rule 3: what `get_deleted_groups` returns, as the row shows it. */
class DeletedGroupsTest {
    private fun group(name: String?, by: String?) = Json { ignoreUnknownKeys = true }.decodeFromString<DeletedGroupDto>(
        """{"group_id":"g1","name":${name?.let { "\"$it\"" }},"deleted_at":"2026-12-28T03:00:00+00:00","deleted_by_name":${by?.let { "\"$it\"" }},"days_left":31}""",
    ).toGroup()

    @Test fun row() = assertEquals(DeletedGroup("g1", "Trip", "Ana Lee", 31), group("Trip", "Ana Lee"))
    @Test fun noName() = assertEquals("Unnamed Group", group(" ", null).name)
    @Test fun deleterWithoutAnAccount() = assertEquals(null, group("Trip", "Deleted user").deletedBy)
    @Test fun unknownDeleter() = assertEquals(null, group("Trip", null).deletedBy)
}
