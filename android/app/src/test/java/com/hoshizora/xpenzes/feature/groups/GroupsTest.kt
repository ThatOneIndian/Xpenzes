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

    @Test fun build() = file.getValue("buildInviteUrl").jsonArray.map { it.jsonObject }.forEach {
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
