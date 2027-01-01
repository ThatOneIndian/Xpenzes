package com.hoshizora.xpenzes.feature.groupdetail

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.allRows
import com.hoshizora.xpenzes.core.money.Currency
import com.hoshizora.xpenzes.core.money.ExpenseCategory
import com.hoshizora.xpenzes.core.money.Money
import com.hoshizora.xpenzes.feature.addexpense.ExpensePayer
import com.hoshizora.xpenzes.feature.addexpense.PayerRow
import com.hoshizora.xpenzes.feature.balances.BalancesApi
import com.hoshizora.xpenzes.feature.balances.PairDebt
import com.hoshizora.xpenzes.feature.comments.DELETED_USER_NAME
import com.hoshizora.xpenzes.feature.comments.memberDisplayName
import com.hoshizora.xpenzes.feature.comments.memberFirstName
import com.hoshizora.xpenzes.feature.groups.FriendProfile
import com.hoshizora.xpenzes.feature.groups.GroupNotVisibleException
import com.hoshizora.xpenzes.feature.groups.GroupsApi
import com.hoshizora.xpenzes.feature.home.HomeStats
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.storage.storage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.math.BigDecimal
import java.net.URL
import java.time.Instant
import java.time.OffsetDateTime
import kotlin.time.Duration.Companion.hours
import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.l10n.str

data class GroupInfo(
    val id: String,
    val name: String,
    val description: String?,
    val createdBy: String?,
    val isDirect: Boolean,
    val inviteCode: String?,
)

data class GroupMember(val rowId: Long, val userId: String, val fullName: String) {
    val firstName: String get() = memberFirstName(fullName).orEmpty()
    /** The whole name to show; a deleted account's is translated. */
    val displayName: String get() = memberDisplayName(fullName)
    val isDeletedUser: Boolean get() = fullName == DELETED_USER_NAME
}

data class GroupExpense(
    val id: Long,
    val paidBy: String?,
    val description: String,
    val amount: BigDecimal,
    val currency: Currency,
    val category: String?,
    val receiptPath: String?,
    val createdAt: Instant,
    val rateToUsd: BigDecimal? = null,
    /** Who added it (`expenses.created_by`); the payer for expenses saved before it existed. */
    val createdBy: String? = null,
    /** `expense_comments(count)`; 0 hides the badge. */
    val commentCount: Int = 0,
    /** specs/pending-expenses.md: the amount is a quote, left out of balances until finalized. */
    val isPending: Boolean = false,
    /** The quote, kept after finalizing ("Quoted ¥12000"); null for ordinary expenses. */
    val quotedAmount: BigDecimal? = null,
    /** specs/multiple-payers.md: two or more payers, [paidBy] being the main one; empty when [paidBy] paid it all. */
    val payers: List<ExpensePayer> = emptyList(),
    /** specs/expense-notes.md: optional free text; null when there is none. */
    val note: String? = null,
) {
    /** What each payer paid, whether one or several. */
    val paidAmounts: List<ExpensePayer> get() = payers.ifEmpty { listOfNotNull(paidBy?.let { ExpensePayer(it, amount) }) }
    fun isPayer(userId: String?): Boolean = userId != null && paidAmounts.any { it.userId == userId }

    val isSettlement: Boolean get() = HomeStats.isSettlement(category, description)
}

data class ExpenseShare(val expenseId: Long, val userId: String, val amount: BigDecimal)

data class GroupDetailData(
    val info: GroupInfo,
    val members: List<GroupMember> = emptyList(),
    val expenses: List<GroupExpense> = emptyList(),
    val shares: List<ExpenseShare> = emptyList(),
    val debts: List<PairDebt> = emptyList(),
    /** People on this group's expenses who aren't members any more (leave-group.md rule 6). */
    val formerMembers: List<GroupMember> = emptyList(),
) {
    /** Members, then former members: for names on expenses, shares and CSV. */
    val people: List<GroupMember> get() = members + formerMembers
}

/** A `friends` row involving me (either direction). */
data class FriendLink(val id: Long, val userId: String, val friendId: String, val status: String)

/** Where I stand with another group member (group-detail rule 5, friends.md). */
sealed interface MemberFriendState {
    data object NotFriends : MemberFriendState
    /** I sent a request that's still pending. */
    data object Requested : MemberFriendState
    /** They sent me one; I can accept it here. */
    data class Incoming(val requestId: Long) : MemberFriendState
    data object Friends : MemberFriendState
}

object GroupDetailApi {
    @Serializable private data class FriendLinkRow(val id: Long, @SerialName("user_id") val userId: String,
                                                   @SerialName("friend_id") val friendId: String, val status: String? = null)

    /** My friendships and requests, both directions, to show each member's friend state. */
    suspend fun friendLinks(me: String): List<FriendLink> =
        Backend.client.from("friends").select(Columns.list("id", "user_id", "friend_id", "status")) {
            filter { or { eq("user_id", me); eq("friend_id", me) } }
        }.decodeList<FriendLinkRow>().map { FriendLink(it.id, it.userId, it.friendId, it.status ?: "pending") }

    @Serializable private data class InfoRow(
        val name: String? = null, val description: String? = null,
        @SerialName("created_by") val createdBy: String? = null,
        @SerialName("is_direct") val isDirect: Boolean = false,
        @SerialName("invite_code") val inviteCode: String? = null,
    )
    @Serializable private data class ProfileName(@SerialName("full_name") val fullName: String? = null)
    @Serializable private data class ProfileRow(val id: String, @SerialName("full_name") val fullName: String? = null)
    @Serializable private data class MemberRow(val id: Long, @SerialName("user_id") val userId: String, val profiles: ProfileName? = null)
    @Serializable internal data class CommentCount(val count: Long = 0)
    @Serializable private data class ExpenseRow(
        val id: Long, @SerialName("paid_by") val paidBy: String? = null, val description: String? = null,
        val amount: String? = null, val currency: String? = null, val category: String? = null,
        @SerialName("receipt_path") val receiptPath: String? = null, @SerialName("created_at") val createdAt: String,
        @SerialName("exchange_rate_to_usd") val rate: String? = null,
        @SerialName("created_by") val createdBy: String? = null,
        @SerialName("expense_comments") val comments: List<CommentCount>? = null,
        @SerialName("is_pending") val isPending: Boolean? = null,
        @SerialName("quoted_amount") val quotedAmount: String? = null,
        val payers: List<PayerRow>? = null,
        val note: String? = null,
        /** Comes with the expense, so the screen doesn't wait for a second request. */
        @SerialName("expense_splits") val splits: List<ShareRow>? = null,
    )
    @Serializable internal data class ShareRow(@SerialName("user_id") val userId: String? = null, @SerialName("amount_owed") val amountOwed: String? = null)

    internal fun shares(expenseId: Long, rows: List<ShareRow>?): List<ExpenseShare> = rows.orEmpty().mapNotNull { r ->
        val amount = Money.parse(r.amountOwed)
        if (r.userId == null || amount == null) null else ExpenseShare(expenseId, r.userId, amount)
    }

    @Serializable private data class IdRow(val id: Long)
    @Serializable private data class UserRow(@SerialName("user_id") val userId: String)
    @Serializable private data class NewMember(@SerialName("group_id") val groupId: String, @SerialName("user_id") val userId: String, val status: String)
    @Serializable private data class GroupUpdate(val name: String, val description: String?)
    @Serializable private data class GroupUpdateWithCurrency(
        val name: String, val description: String?, @SerialName("default_currency") val defaultCurrency: String,
    )

    private fun String?.nonBlank() = this?.trim()?.takeIf { it.isNotEmpty() }

    suspend fun load(groupId: String): GroupDetailData = coroutineScope {
        val client = Backend.client
        val info = async {
            client.from("groups").select(Columns.list("name", "description", "created_by", "is_direct", "invite_code")) {
                filter { eq("id", groupId) }
            }.decodeList<InfoRow>().firstOrNull() ?: throw GroupNotVisibleException()
        }
        val members = async {
            client.from("group_members").select(Columns.raw("id, user_id, profiles(full_name)")) {
                filter { eq("group_id", groupId); eq("status", "accepted") }
                order("id", Order.ASCENDING) // oldest first (leave-group.md rule 3.2)
            }.decodeList<MemberRow>()
        }
        val expenses = async {
            allRows { from, to -> client.from("expenses")
                .select(Columns.raw("id, paid_by, created_by, description, amount::text, currency, category, receipt_path, created_at, exchange_rate_to_usd::text, is_pending, quoted_amount::text, payers, note, expense_comments(count), expense_splits(user_id, amount_owed::text)")) {
                    filter { eq("group_id", groupId) }
                    order("created_at", Order.DESCENDING); order("id", Order.DESCENDING); range(from, to)
                }.decodeList<ExpenseRow>() }
        }
        val debts = async { BalancesApi.pairDebts(listOf(groupId)) }

        val i = info.await()
        val memberList = members.await().map { GroupMember(it.id, it.userId, it.profiles?.fullName.nonBlank() ?: str(R.string.unknown_user)) }
        val expenseRows = expenses.await()
        val expenseList = expenseRows.mapNotNull { r ->
            Money.parse(r.amount)?.let {
                GroupExpense(r.id, r.paidBy, r.description ?: "", it, Currency.of(r.currency), r.category, r.receiptPath,
                    OffsetDateTime.parse(r.createdAt).toInstant(), Money.parse(r.rate), r.createdBy, r.comments?.firstOrNull()?.count?.toInt() ?: 0,
                    isPending = r.isPending == true, quotedAmount = Money.parse(r.quotedAmount),
                    payers = PayerRow.parse(r.payers), note = r.note.nonBlank())
            }
        }
        val memberIds = memberList.map { it.userId }.toSet()

        val data = GroupDetailData(
            info = GroupInfo(groupId, i.name.nonBlank() ?: str(R.string.unnamed_group), i.description.nonBlank(), i.createdBy, i.isDirect, i.inviteCode),
            members = memberList,
            expenses = expenseList,
            shares = expenseRows.flatMap { shares(it.id, it.splits) },
            // Only debts between current members (legacy behavior).
            debts = debts.await().filter { it.debtorId in memberIds && it.creditorId in memberIds },
        )
        // leave-group.md rule 6: names of people who left (or were removed).
        val former = GroupDetailLogic.formerMemberIds(data)
        if (former.isEmpty()) data else data.copy(formerMembers =
            client.from("profiles").select(Columns.list("id", "full_name")) { filter { isIn("id", former) } }
                .decodeList<ProfileRow>().map { GroupMember(0, it.id, it.fullName.nonBlank() ?: str(R.string.unknown_user)) })
    }

    /** Rule 2: delete_expense returns the receipt path; removing the photo is best effort. */
    suspend fun deleteExpense(id: Long) {
        val result = Backend.client.postgrest.rpc("delete_expense", buildJsonObject { put("p_expense_id", id) }).decodeAs<kotlinx.serialization.json.JsonElement>()
        val path = result.takeIf { it != JsonNull }?.jsonPrimitive?.content
        if (!path.isNullOrEmpty()) runCatching { Backend.client.storage.from("receipts").delete(path) }
    }

    /** undo-delete.md rule 8. False also when I can't see it any more (no longer a member). */
    suspend fun expenseExists(id: Long): Boolean =
        Backend.client.from("expenses").select(Columns.list("id")) { filter { eq("id", id) } }.decodeList<IdRow>().isNotEmpty()

    /** leave-group.md rule 5: what `leave_group` said. */
    suspend fun leave(groupId: String): LeaveGroupLogic.Outcome =
        LeaveGroupLogic.Outcome.of(Backend.client.postgrest.rpc("leave_group", buildJsonObject { put("p_group_id", groupId) }).decodeAs<String>())

    /** Rule 3: owner only. The group and its photos are kept for a while (specs/deleted-groups.md). */
    suspend fun deleteGroup(id: String) {
        Backend.client.postgrest.rpc("delete_group", buildJsonObject { put("p_group_id", id) })
    }

    /** [defaultCurrency] null leaves it unchanged (specs/group-currency.md rule 7). */
    suspend fun update(groupId: String, name: String, description: String?, defaultCurrency: Currency? = null) {
        val groups = Backend.client.from("groups")
        if (defaultCurrency == null) groups.update(GroupUpdate(name, description)) { filter { eq("id", groupId) } }
        else groups.update(GroupUpdateWithCurrency(name, description, defaultCurrency.code)) { filter { eq("id", groupId) } }
    }

    suspend fun resetInvite(groupId: String): String =
        Backend.client.postgrest.rpc("reset_group_invite", buildJsonObject { put("p_group_id", groupId) }).decodeAs<String>()

    suspend fun removeMember(rowId: Long) {
        Backend.client.from("group_members").delete { filter { eq("id", rowId) } }
    }

    suspend fun invite(friendId: String, groupId: String) {
        Backend.client.from("group_members").insert(NewMember(groupId, friendId, "pending"))
    }

    /** Accepted friends with no membership row in this group yet. */
    suspend fun friendsToInvite(userId: String, groupId: String): List<FriendProfile> = coroutineScope {
        val friends = async { GroupsApi.friends(userId) }
        val taken = Backend.client.from("group_members").select(Columns.list("user_id")) {
            filter { eq("group_id", groupId) }
        }.decodeList<UserRow>().map { it.userId }.toSet()
        friends.await().filter { it.id !in taken }
    }

    /** Rule 5: a 1-hour signed URL from the private `receipts` bucket, decoded to a bitmap. */
    suspend fun receipt(path: String): Bitmap {
        val signed = Backend.client.storage.from("receipts").createSignedUrl(path, 1.hours)
        return withContext(Dispatchers.IO) {
            URL(signed).openStream().use { BitmapFactory.decodeStream(it) } ?: error("Not an image")
        }
    }
}

/** Pure helpers for the group screen. */
object GroupDetailLogic {
    /** leave-group.md rule 6: payers, creators and people with shares who aren't members now. */
    fun formerMemberIds(data: GroupDetailData): List<String> {
        val members = data.members.map { it.userId }.toSet()
        return (data.expenses.flatMap { it.paidAmounts.map { p -> p.userId } + listOfNotNull(it.createdBy) } + data.shares.map { it.userId })
            .filter { it !in members }.distinct()
    }

    /** Rule 5: friends win; then a request they sent me (acceptable here); then one I sent. Null for me. */
    fun friendState(me: String?, other: String, links: List<FriendLink>): MemberFriendState? {
        if (me == null || other == me) return null
        val between = links.filter { (it.userId == me && it.friendId == other) || (it.userId == other && it.friendId == me) }
        if (between.any { it.status == "accepted" }) return MemberFriendState.Friends
        between.firstOrNull { it.userId == other }?.let { return MemberFriendState.Incoming(it.id) }
        if (between.any { it.userId == me }) return MemberFriendState.Requested
        return MemberFriendState.NotFriends
    }

    /** Rule 5: no friend control for a deleted account. */
    fun friendState(me: String?, member: GroupMember, links: List<FriendLink>): MemberFriendState? =
        if (member.isDeletedUser) null else friendState(me, member.userId, links)

    /** Search matches description, payer name or category label; the chip narrows by category. */
    fun filter(expenses: List<GroupExpense>, members: List<GroupMember>, query: String, category: String?): List<GroupExpense> {
        val q = query.trim().lowercase()
        return expenses.filter { e ->
            if (category != null && (e.category ?: "general") != category) return@filter false
            if (q.isEmpty()) return@filter true
            val payers = e.paidAmounts.joinToString(" ") { p -> members.firstOrNull { it.userId == p.userId }?.fullName.orEmpty() }
            "${e.description} $payers ${ExpenseCategory.of(e.category).label}".lowercase().contains(q)
        }
    }

    /** Chips: only categories this group uses, in the standard order, settlement last. */
    fun usedCategories(expenses: List<GroupExpense>): List<ExpenseCategory> {
        val used = expenses.map { it.category ?: "general" }.toSet()
        return (ExpenseCategory.ALL + ExpenseCategory.SETTLEMENT).filter { it.id in used }
    }

    /** Mixed-currency debt: "-$3.50 USD + €20.00 EUR" (legacy compileFormulaString). */
    fun formula(breakdown: Map<Currency, BigDecimal>): String = Currency.entries.mapNotNull { c ->
        val amount = breakdown[c] ?: return@mapNotNull null
        val minUnit = if (c.decimals == 0) BigDecimal.ONE else BigDecimal("0.01")
        if (amount.abs() < minUnit) null else "${Money.format(amount, c)} ${c.code}"
    }.joinToString(" + ")

    /** multiple-payers.md: "Ken", or "Ken +1" with the number of other payers. */
    fun payerLabel(expense: GroupExpense, mainPayer: String): String =
        if (expense.payers.size > 1) "$mainPayer +${expense.payers.size - 1}" else mainPayer

    /** Rule 1: the person who added it, any payer, or the group owner. */
    fun canManage(expense: GroupExpense, me: String?, owner: String?): Boolean =
        me != null && (expense.createdBy == me || expense.isPayer(me) || owner == me)

    /** Rule 1: "Added by <first name>" when someone who didn't pay added it. */
    fun addedByText(expense: GroupExpense, members: List<GroupMember>, me: String?): String? {
        val creator = expense.createdBy ?: return null
        if (expense.isPayer(creator)) return null
        if (creator == me) return str(R.string.added_by_you)
        val name = members.firstOrNull { it.userId == creator }?.firstName ?: return str(R.string.added_by_a_former_member)
        return str(R.string.added_by_n, name)
    }

    fun qrBitmap(text: String, size: Int = 512): Bitmap {
        val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size, mapOf(EncodeHintType.MARGIN to 1))
        val pixels = IntArray(size * size) { i -> if (matrix[i % size, i / size]) 0xFF0B0C1A.toInt() else 0xFFFFFFFF.toInt() }
        return Bitmap.createBitmap(pixels, size, size, Bitmap.Config.ARGB_8888)
    }
}
