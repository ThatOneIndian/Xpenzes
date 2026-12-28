package com.hoshizora.xpenzes.feature.groupdetail

import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.feature.addexpense.ExpensePayer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant

class GroupDetailLogicTest {
    private val alex = GroupMember(1, "alex", "Alex Kim")
    private val sam = GroupMember(2, "sam", "Sam Lee")
    private fun e(id: Long, d: String, paidBy: String?, category: String?) =
        GroupExpense(id, paidBy, d, BigDecimal.TEN, Currency.USD, category, null, Instant.EPOCH)
    private val expenses = listOf(e(1, "Ramen night", "alex", "food"), e(2, "Taxi", "sam", "transport"), e(3, "Snacks", "sam", null))

    @Test fun search() {
        fun f(q: String) = GroupDetailLogic.filter(expenses, listOf(alex, sam), q, null).map { it.id }
        assertEquals(listOf(1L), f("ramen"))
        assertEquals(listOf(2L, 3L), f("SAM"))
        assertEquals(listOf(2L), f("transport"))
        assertEquals(listOf(1L, 2L, 3L), f("  "))
    }

    /** specs/multiple-payers.md rules 5, 8 and 10. */
    @Test fun severalPayers() {
        val x = e(1, "Dinner", "alex", "food").copy(createdBy = "sam",
            payers = listOf(ExpensePayer("alex", BigDecimal(6)), ExpensePayer("sam", BigDecimal(4))))
        assertEquals(listOf(1L), GroupDetailLogic.filter(listOf(x), listOf(alex, sam), "sam", null).map { it.id })
        assertTrue(GroupDetailLogic.canManage(x, "sam", "kai"))
        assertFalse(GroupDetailLogic.canManage(x, "jo", "kai"))
        assertNull(GroupDetailLogic.addedByText(x, listOf(alex, sam), "alex"))
        assertEquals("Alex +1", GroupDetailLogic.payerLabel(x, "Alex"))
        assertEquals("Alex", GroupDetailLogic.payerLabel(expenses[0], "Alex"))
        assertEquals(listOf(ExpensePayer("alex", BigDecimal.TEN)), expenses[0].paidAmounts)
        val data = GroupDetailData(GroupInfo("g", "Trip", null, "alex", false, null), members = listOf(alex), expenses = listOf(x))
        assertEquals(listOf("sam"), GroupDetailLogic.formerMemberIds(data))
    }

    @Test fun categoryChip() {
        assertEquals(listOf(1L), GroupDetailLogic.filter(expenses, emptyList(), "", "food").map { it.id })
        assertEquals(listOf(3L), GroupDetailLogic.filter(expenses, emptyList(), "", "general").map { it.id })
    }

    @Test fun usedCategories() {
        val all = expenses + e(4, "💸 Settled", null, "settlement")
        assertEquals(listOf("general", "food", "transport", "settlement"), GroupDetailLogic.usedCategories(all).map { it.id })
    }

    @Test fun formula() = assertEquals("-$3.50 USD + €20.00 EUR",
        GroupDetailLogic.formula(mapOf(Currency.EUR to BigDecimal(20), Currency.USD to BigDecimal("-3.5"), Currency.JPY to BigDecimal("0.4"))))

    @Test fun permissions() {
        val x = e(1, "x", "alex", null)
        assertTrue(GroupDetailLogic.canManage(x, "alex", "sam"))
        assertTrue(GroupDetailLogic.canManage(x, "sam", "sam"))
        assertFalse(GroupDetailLogic.canManage(x, "kai", "sam"))
        assertFalse(GroupDetailLogic.canManage(x, null, "sam"))
    }

    @Test fun memberFriendStates() {
        fun l(id: Long, from: String, to: String, s: String) = FriendLink(id, from, to, s)
        fun st(links: List<FriendLink>) = GroupDetailLogic.friendState("me", "other", links)
        assertEquals(MemberFriendState.NotFriends, st(emptyList()))
        assertEquals(MemberFriendState.Requested, st(listOf(l(1, "me", "other", "pending"))))
        assertEquals(MemberFriendState.Incoming(2), st(listOf(l(2, "other", "me", "pending"))))
        assertEquals(MemberFriendState.Friends, st(listOf(l(3, "me", "other", "accepted"), l(4, "other", "me", "accepted"))))
        // Both sent requests: accepting theirs is the useful action.
        assertEquals(MemberFriendState.Incoming(6), st(listOf(l(5, "me", "other", "pending"), l(6, "other", "me", "pending"))))
        assertEquals(MemberFriendState.NotFriends, st(listOf(l(7, "me", "third", "accepted"))))
        assertNull(GroupDetailLogic.friendState("me", "me", emptyList()))
        assertNull(GroupDetailLogic.friendState(null, "other", emptyList()))
    }

    @Test fun deletedAccountKeepsItsNameAndHasNoFriendControl() {
        val deleted = GroupMember(8, "other", "Deleted user")
        assertEquals("Deleted user", deleted.firstName)
        assertEquals("Sam", GroupMember(9, "other", "Sam Lee").firstName)
        assertNull(GroupDetailLogic.friendState("me", deleted, emptyList()))
        assertNull(GroupDetailLogic.friendState("me", deleted, listOf(FriendLink(1, "me", "other", "pending"))))
        assertEquals(MemberFriendState.NotFriends, GroupDetailLogic.friendState("me", GroupMember(9, "other", "Sam Lee"), emptyList()))
    }

    @Test fun creatorAlsoManagesAndIsShown() {
        val jo = GroupMember(3, "jo", "Jo Park")
        val x = e(1, "x", "alex", null).copy(createdBy = "jo")
        // Rule 1: the creator manages it even though they didn't pay and don't own the group.
        assertTrue(GroupDetailLogic.canManage(x, "jo", "sam"))
        assertTrue(GroupDetailLogic.canManage(x, "alex", "sam"))
        assertFalse(GroupDetailLogic.canManage(x, "kai", "sam"))
        assertEquals("Added by Jo", GroupDetailLogic.addedByText(x, listOf(alex, sam, jo), "alex"))
        assertEquals("Added by you", GroupDetailLogic.addedByText(x, listOf(alex, sam, jo), "jo"))
        assertEquals("Added by a former member", GroupDetailLogic.addedByText(x, listOf(alex, sam), "alex"))
        assertNull(GroupDetailLogic.addedByText(x.copy(createdBy = "alex"), listOf(alex, sam, jo), "sam"))
    }
}
