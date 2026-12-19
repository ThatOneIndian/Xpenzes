package com.hoshizora.xpenzes.feature.activity

import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.OffsetDateTime

/** One `group_activity` row (specs/activity-log.md). Money stays text until [ActivityLogic] parses it to BigDecimal. */
data class ActivityEntry(
    val id: Long,
    val action: String,
    val expenseId: Long? = null,
    val isSettlement: Boolean = false,
    val isPending: Boolean = false,
    val isRecurring: Boolean = false,
    val description: String?,
    val amount: String,
    val currency: String,
    val oldAmount: String? = null,
    val oldCurrency: String? = null,
    val oldDescription: String? = null,
    val changes: List<String> = emptyList(),
    val createdAt: Instant = Instant.EPOCH,
    val actorId: String? = null,
    val payerId: String? = null,
    val recipientId: String? = null,
    /** Embedded profiles; null when the id is null or the profile row is missing. */
    val actor: ActivityPerson? = null,
    val payer: ActivityPerson? = null,
    val recipient: ActivityPerson? = null,
)

@Serializable
data class ActivityPerson(@SerialName("full_name") val fullName: String? = null)

@Serializable
data class ActivityRow(
    val id: Long,
    val action: String,
    @SerialName("expense_id") val expenseId: Long? = null,
    @SerialName("is_settlement") val isSettlement: Boolean = false,
    @SerialName("is_pending") val isPending: Boolean = false,
    @SerialName("is_recurring") val isRecurring: Boolean = false,
    val description: String? = null,
    val amount: String,
    val currency: String,
    @SerialName("old_amount") val oldAmount: String? = null,
    @SerialName("old_currency") val oldCurrency: String? = null,
    @SerialName("old_description") val oldDescription: String? = null,
    val changes: List<String> = emptyList(),
    @SerialName("created_at") val createdAt: String,
    @SerialName("actor_id") val actorId: String? = null,
    @SerialName("payer_id") val payerId: String? = null,
    @SerialName("recipient_id") val recipientId: String? = null,
    val actor: ActivityPerson? = null,
    val payer: ActivityPerson? = null,
    val recipient: ActivityPerson? = null,
) {
    fun toEntry() = ActivityEntry(
        id, action, expenseId, isSettlement, isPending, isRecurring, description, amount, currency,
        oldAmount, oldCurrency, oldDescription, changes, OffsetDateTime.parse(createdAt).toInstant(),
        actorId, payerId, recipientId, actor, payer, recipient,
    )
}

interface ActivityApi {
    /** Newest first, [ActivityLogic.PAGE_SIZE] rows, older than [before] when given. */
    suspend fun load(groupId: String, before: Long?): List<ActivityEntry>
}

/** specs/activity-log.md "Client call". */
object SupabaseActivityApi : ActivityApi {
    const val SELECT = "id, action, expense_id, is_settlement, is_pending, is_recurring, description, amount::text, currency, " +
        "old_amount::text, old_currency, old_description, changes, created_at, actor_id, payer_id, recipient_id, " +
        "actor:profiles!group_activity_actor_id_fkey(full_name), payer:profiles!group_activity_payer_id_fkey(full_name), " +
        "recipient:profiles!group_activity_recipient_id_fkey(full_name)"

    override suspend fun load(groupId: String, before: Long?): List<ActivityEntry> =
        Backend.client.from("group_activity").select(Columns.raw(SELECT)) {
            filter {
                eq("group_id", groupId)
                if (before != null) lt("id", before)
            }
            order("id", Order.DESCENDING)
            limit(ActivityLogic.PAGE_SIZE.toLong())
        }.decodeList<ActivityRow>().map { it.toEntry() }
}
