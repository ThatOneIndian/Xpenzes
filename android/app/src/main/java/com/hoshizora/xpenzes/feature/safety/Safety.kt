package com.hoshizora.xpenzes.feature.safety

import com.hoshizora.xpenzes.R
import com.hoshizora.xpenzes.core.Backend
import com.hoshizora.xpenzes.core.l10n.str
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** What a report is about; [code] is the server's name for it (specs/chat-safety.md, Data). */
enum class ReportKind(val code: String) { Message("message"), Comment("comment"), Expense("expense"), Person("person") }

enum class ReportReason(val code: String) {
    Spam("spam"), Harassment("harassment"), Hate("hate"), Sexual("sexual"), Violence("violence"), Other("other");

    val label: String get() = when (this) {
        Spam -> str(R.string.spam_or_scam)
        Harassment -> str(R.string.harassment_or_bullying)
        Hate -> str(R.string.hate_speech)
        Sexual -> str(R.string.sexual_content)
        Violence -> str(R.string.violence_or_threats)
        Other -> str(R.string.something_else)
    }
}

data class SafetyPerson(val id: String, val name: String)

/** [person] wrote it (null when nobody can be named, e.g. a former member's expense). */
data class ReportTarget(val kind: ReportKind, val id: String, val person: SafetyPerson?) {
    companion object {
        fun person(p: SafetyPerson) = ReportTarget(ReportKind.Person, p.id, p)
    }
}

@Serializable
data class BlockedPerson(
    @SerialName("user_id") val userId: String,
    @SerialName("full_name") val fullName: String? = null,
    val username: String? = null,
)

/** The server's own error codes (supabase/migrations/20261228130000_chat_safety.sql). */
enum class SafetyError(val code: String) {
    Offensive("OC422"), NoContact("BL403"), Gone("RP404"), TooManyReports("RP429");

    val message: String get() = when (this) {
        Offensive -> str(R.string.this_cant_be_posted_because_it_may_be_offensive_please_chang)
        NoContact -> str(R.string.you_cant_contact_this_person)
        Gone -> str(R.string.this_is_no_longer_there)
        TooManyReports -> str(R.string.youve_sent_a_lot_of_reports_today_try_again_tomorrow)
    }

    companion object {
        fun from(code: String?): SafetyError? = entries.firstOrNull { it.code == code }
        fun from(e: Throwable): SafetyError? = from((e as? PostgrestRestException)?.code)
    }
}

interface SafetyApi {
    suspend fun block(userId: String)
    suspend fun unblock(userId: String)
    suspend fun blocked(): List<BlockedPerson>
    suspend fun report(target: ReportTarget, reason: ReportReason, details: String)
    /** The newest version of the terms this account accepted; null = none. */
    suspend fun acceptedTerms(userId: String): Int?
    suspend fun acceptTerms(version: Int)
}

object SupabaseSafetyApi : SafetyApi {
    @Serializable private data class TermsRow(val version: Int)

    private val rpc get() = Backend.client.postgrest

    override suspend fun block(userId: String) { rpc.rpc("block_user", buildJsonObject { put("p_user", userId) }) }
    override suspend fun unblock(userId: String) { rpc.rpc("unblock_user", buildJsonObject { put("p_user", userId) }) }
    override suspend fun blocked(): List<BlockedPerson> = rpc.rpc("get_blocked_users").decodeList()

    override suspend fun report(target: ReportTarget, reason: ReportReason, details: String) {
        rpc.rpc("report_content", buildJsonObject {
            put("p_kind", target.kind.code)
            put("p_target", target.id)
            put("p_reason", reason.code)
            put("p_details", details)
        })
    }

    override suspend fun acceptedTerms(userId: String): Int? =
        Backend.client.from("terms_acceptances").select(Columns.list("version")) { filter { eq("user_id", userId) } }
            .decodeList<TermsRow>().maxOfOrNull { it.version }

    override suspend fun acceptTerms(version: Int) { rpc.rpc("accept_terms", buildJsonObject { put("p_version", version) }) }
}

/**
 * The people I blocked. The server already leaves their messages and comments out of every answer; this
 * set only takes the ones that are on screen away at once (rule 2).
 */
class BlockStore(private val api: SafetyApi = SupabaseSafetyApi) {
    private val _ids = MutableStateFlow<Set<String>>(emptySet())
    val ids: StateFlow<Set<String>> = _ids.asStateFlow()
    private var user: String? = null

    /** The tabs opened for [userId], or closed (null). */
    suspend fun start(userId: String?) {
        user = userId
        _ids.value = emptySet()
        if (userId == null) return
        try { list() } catch (e: Throwable) { if (e is CancellationException) throw e }
    }

    suspend fun list(): List<BlockedPerson> {
        val me = user
        val people = api.blocked()
        if (user == me) _ids.value = people.mapTo(HashSet()) { it.userId }
        return people
    }

    suspend fun block(userId: String) {
        api.block(userId)
        _ids.update { it + userId }
    }

    suspend fun unblock(userId: String) {
        api.unblock(userId)
        _ids.update { it - userId }
    }

    companion object { val shared = BlockStore() }
}
