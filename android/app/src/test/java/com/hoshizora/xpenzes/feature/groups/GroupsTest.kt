package com.hoshizora.xpenzes.feature.groups

import com.hoshizora.xpenzes.Fixtures
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Test

/** shared/fixtures/invite.json */
class InviteFixtureTest {
    private val file = Fixtures.load("invite.json")
    private fun nullable(v: JsonElement?) = v?.takeIf { it != JsonNull }?.jsonPrimitive?.content

    @Test fun build() = file.getValue("buildShareUrl").jsonArray.map { it.jsonObject }.forEach {
        assertEquals(it.getValue("expected").jsonPrimitive.content, Invite.url(it.getValue("code").jsonPrimitive.content))
    }

    @Test fun parse() = file.getValue("parseInviteCode").jsonArray.map { it.jsonObject }.forEach {
        assertEquals("${it["url"]}", nullable(it["expected"]), Invite.code(nullable(it["url"])))
    }
}

class GroupPinsTest {
    private fun g(n: Int) = GroupSummary("g$n", "G$n", false)

    @Test fun pinnedFirstKeepingListOrder() {
        val sorted = GroupPins.sorted(listOf(g(1), g(2), g(3), g(4)), listOf("g4", "g2"))
        assertEquals(listOf("G2", "G4", "G1", "G3"), sorted.map { it.name })
    }
}

/** specs/archive-group.md */
class GroupArchiveTest {
    private fun g(n: Int) = GroupSummary("g$n", "G$n", false)

    /** Rules 6, 7: archived groups leave the main list, ignore pins and keep list order. */
    @Test fun sections() {
        val s = GroupArchive.sections(listOf(g(1), g(2), g(3), g(4), g(5)), pins = listOf("g4", "g3"), archived = setOf("g4", "g2"))
        assertEquals(listOf("G3", "G1", "G5"), s.active.map { it.name })
        assertEquals(listOf("G2", "G4"), s.archived.map { it.name })
    }

    /** Rule 6: unarchiving brings a pinned group back to the top. */
    @Test fun pinSurvives() =
        assertEquals(listOf("G2", "G1"), GroupArchive.sections(listOf(g(1), g(2)), listOf("g2"), emptySet()).active.map { it.name })

    /** Nothing archived, everything archived, and a group I'm no longer in. */
    @Test fun edges() {
        val groups = listOf(g(1), g(2))
        assertEquals(emptyList<GroupSummary>(), GroupArchive.sections(groups, emptyList(), emptySet()).archived)
        assertEquals(emptyList<GroupSummary>(), GroupArchive.sections(groups, emptyList(), setOf("g1", "g2")).active)
        assertEquals(groups, GroupArchive.sections(groups, emptyList(), setOf("g9")).active)
    }
}
