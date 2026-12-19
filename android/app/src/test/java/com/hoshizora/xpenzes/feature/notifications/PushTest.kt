package com.hoshizora.xpenzes.feature.notifications

import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Test

/** specs/notifications.md P1, P2, P3, P5. */
class PushTest {
    private val calls = mutableListOf<String>()
    private var fail = false
    private var osToken: String? = null

    @Before fun setUp() {
        PushRegistry.reset()
        PushRegistry.save = { if (fail) error("offline"); calls += "save:$it" }
        PushRegistry.remove = { calls += "remove:$it" }
        PushRegistry.fetchToken = { osToken }
        PushRouter.take()
    }

    @After fun tearDown() = PushRegistry.reset()

    @Test fun chatPushOpensThatChat() {
        val id = "0f22a31e-2bee-459c-abc2-f62645ead1e4"
        assertEquals(PushRoute.Chat(id), PushRoute.from(mapOf("type" to "chat_message", "group_id" to id)))
        assertEquals(PushRoute.Chat(id), PushRoute.from(mapOf("type" to "chat_message", "group_id" to id.uppercase())))
    }

    @Test fun everythingElseOpensNotifications() {
        val id = "0f22a31e-2bee-459c-abc2-f62645ead1e4"
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "expense", "group_id" to id)))
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "chat_message", "group_id" to "nope")))
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "chat_message", "group_id" to "1-1-1-1-1")))
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "chat_message")))
        assertEquals(PushRoute.Notifications, PushRoute.from(emptyMap()))
    }

    @Test fun permissionAskedOnceOnAndroid13Plus() {
        assertEquals(PushPermission.Action.Register, PushPermission.decide(32, granted = false, askedBefore = false))
        assertEquals(PushPermission.Action.Ask, PushPermission.decide(33, granted = false, askedBefore = false))
        assertEquals(PushPermission.Action.Skip, PushPermission.decide(33, granted = false, askedBefore = true))
        assertEquals(PushPermission.Action.Register, PushPermission.decide(36, granted = true, askedBefore = true))
    }

    @Test fun signedInFetchesTokenAndSavesOnce() = runTest {
        osToken = "fcm:token_1"
        PushRegistry.signedIn("u1")
        PushRegistry.signedIn("u1")
        PushRegistry.onNewToken("fcm:token_1")
        assertEquals(listOf("save:fcm:token_1"), calls)
    }

    @Test fun tokenBeforeSignInWaits() = runTest {
        PushRegistry.onNewToken("fcm:early")
        assertEquals(emptyList<String>(), calls)
        PushRegistry.signedIn("u1")
        assertEquals(listOf("save:fcm:early"), calls)
    }

    @Test fun newTokenOrNewUserSavesAgain() = runTest {
        osToken = "a"
        PushRegistry.signedIn("u1")
        PushRegistry.onNewToken("b")
        PushRegistry.signedOut()
        PushRegistry.signedIn("u2")
        assertEquals(listOf("save:a", "save:b", "save:b"), calls)
    }

    @Test fun failedSaveIsRetried() = runTest {
        osToken = "t"
        fail = true
        PushRegistry.signedIn("u1")
        fail = false
        PushRegistry.onNewToken("t")
        assertEquals(listOf("save:t"), calls)
    }

    @Test fun noFirebaseMeansNoSave() = runTest {
        osToken = null
        PushRegistry.signedIn("u1")
        assertEquals(emptyList<String>(), calls)
    }

    @Test fun unregisterRemovesThisDevicesToken() = runTest {
        PushRegistry.unregister()
        assertEquals(emptyList<String>(), calls)
        osToken = "t"
        PushRegistry.signedIn("u1")
        PushRegistry.unregister()
        assertEquals(listOf("save:t", "remove:t"), calls)
    }

    @Test fun tappedRouteIsTakenOnce() {
        PushRouter.received(PushRoute.Notifications)
        assertEquals(PushRoute.Notifications, PushRouter.take())
        assertNull(PushRouter.take())
    }

    // Comment push -> expense (notifications.md P13)

    @Test fun commentPushNeedsANotificationIdAndGroup() {
        val id = "0f22a31e-2bee-459c-abc2-f62645ead1e4"
        assertEquals(PushRoute.Comment(42, id), PushRoute.from(mapOf("type" to "comment", "notification_id" to "42", "group_id" to id)))
        assertEquals(PushRoute.Comment(42, id), PushRoute.from(mapOf("type" to "comment", "notification_id" to "42", "group_id" to id.uppercase())))
        for (bad in listOf(null, "", "4x", "-1", "1.5", "9".repeat(19))) {
            assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "comment", "notification_id" to bad, "group_id" to id)))
        }
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "comment", "notification_id" to "42", "group_id" to "nope")))
        assertEquals(PushRoute.Notifications, PushRoute.from(mapOf("type" to "comment", "notification_id" to "42")))
    }

    @Test fun commentPushResolvesToTheExpenseOrNotifications() = runTest {
        val gid = "0f22a31e-2bee-459c-abc2-f62645ead1e4"
        val push = PushRoute.Comment(42, gid)
        val asked = mutableListOf<Long>()
        assertEquals(PushRoute.Expense(gid, 7), PushRoute.resolve(push) { asked += it; CommentTarget(gid, 7) })
        assertEquals(listOf(42L), asked)
        assertEquals(PushRoute.Notifications, PushRoute.resolve(push) { null }) // row gone
        assertEquals(PushRoute.Notifications, PushRoute.resolve(push) { error("offline") })
        assertEquals(PushRoute.Chat(gid), PushRoute.resolve(PushRoute.Chat(gid)) { error("no lookup") })
    }

    @Test fun commentTargetComesFromCommentRowsOnly() {
        val gid = "0f22a31e-2bee-459c-abc2-f62645ead1e4"
        fun params(json: String) = Json.parseToJsonElement(json).jsonObject
        val good = params("""{"sender":"Ana","expense_id":7,"comment_id":3,"group_id":"$gid","description":"Dinner","preview":"hi"}""")
        assertEquals(CommentTarget(gid, 7), CommentTarget.from("comment", good))
        assertEquals(CommentTarget(gid, 7), CommentTarget.from("comment", params("""{"expense_id":7,"group_id":"${gid.uppercase()}"}""")))
        // A mention in a comment (reactions-mentions M6/M8) opens the expense too.
        assertEquals(CommentTarget(gid, 7), CommentTarget.from("comment_mention", good))
        assertNull(CommentTarget.from("chat_mention", good))
        assertNull(CommentTarget.from("expense_added", good))
        assertNull(CommentTarget.from(null, good))
        assertNull(CommentTarget.from("comment", null))
        assertNull(CommentTarget.from("comment", params("""{"expense_id":7}""")))
        assertNull(CommentTarget.from("comment", params("""{"expense_id":7,"group_id":"nope"}""")))
        assertNull(CommentTarget.from("comment", params("""{"expense_id":"7","group_id":"$gid"}""")))
        assertNull(CommentTarget.from("comment", params("""{"expense_id":7.5,"group_id":"$gid"}""")))
        assertNull(CommentTarget.from("comment", params("""{"expense_id":null,"group_id":"$gid"}""")))
        assertNull(CommentTarget.from("comment", params("""{"group_id":"$gid"}""")))
    }
}
