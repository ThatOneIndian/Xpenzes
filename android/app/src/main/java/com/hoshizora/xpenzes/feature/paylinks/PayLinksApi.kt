package com.hoshizora.xpenzes.feature.paylinks

import com.hoshizora.xpenzes.core.Backend
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** What an insert sends (rule 6): `user_id` is never part of it (the column default is `auth.uid()`). */
@Serializable
data class NewPayMethod(val kind: String, val handle: String, @SerialName("sort_order") val sortOrder: Int)

@Serializable
data class PayMethodRow(val kind: String, val handle: String, @SerialName("sort_order") val sortOrder: Int) {
    /** Unknown kinds (a newer app version's) are skipped rather than shown wrongly. */
    fun toMethod(): PayMethod? = PayKind.of(kind)?.let { PayMethod(it, handle, sortOrder) }
}

/** specs/pay-links.md rule 6 / 8. Own rows go straight to the table (RLS); others' rows only through the RPC. */
interface PayMethodsApi {
    /** My methods, by `sort_order`, then `kind`. */
    suspend fun loadMine(): List<PayMethod>
    suspend fun insert(kind: PayKind, handle: String, sortOrder: Int)
    suspend fun updateHandle(kind: PayKind, handle: String)
    suspend fun updateSortOrder(kind: PayKind, sortOrder: Int)
    suspend fun delete(kind: PayKind)

    /** `get_payment_methods(target)`: [target]'s methods, only if we share a group (else empty). */
    suspend fun loadFor(target: String): List<PayMethod>
}

object SupabasePayMethodsApi : PayMethodsApi {
    private const val TABLE = "payment_methods"

    override suspend fun loadMine(): List<PayMethod> =
        Backend.client.from(TABLE).select(Columns.list("kind", "handle", "sort_order")) {
            order("sort_order", Order.ASCENDING); order("kind", Order.ASCENDING)
        }.decodeList<PayMethodRow>().mapNotNull { it.toMethod() }.let(PayLinksLogic::sorted)

    override suspend fun insert(kind: PayKind, handle: String, sortOrder: Int) {
        Backend.client.from(TABLE).insert(NewPayMethod(kind.code, handle, sortOrder))
    }

    override suspend fun updateHandle(kind: PayKind, handle: String) {
        Backend.client.from(TABLE).update({ set("handle", handle) }) { filter { eq("kind", kind.code) } }
    }

    override suspend fun updateSortOrder(kind: PayKind, sortOrder: Int) {
        Backend.client.from(TABLE).update({ set("sort_order", sortOrder) }) { filter { eq("kind", kind.code) } }
    }

    override suspend fun delete(kind: PayKind) {
        Backend.client.from(TABLE).delete { filter { eq("kind", kind.code) } }
    }

    override suspend fun loadFor(target: String): List<PayMethod> =
        Backend.client.postgrest.rpc("get_payment_methods", buildJsonObject { put("target", target) })
            .decodeList<PayMethodRow>().mapNotNull { it.toMethod() }.let(PayLinksLogic::sorted)
}
