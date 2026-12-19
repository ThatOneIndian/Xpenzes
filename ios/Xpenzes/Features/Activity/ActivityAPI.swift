import Foundation
import Supabase

/// The call the model makes; the default is the live PostgREST implementation (tests inject a fake).
struct ActivityService: Sendable {
    /// Newest first, `ActivityLogic.pageSize` rows, older than `before` when given.
    var load: @Sendable (_ groupID: UUID, _ before: Int?) async throws -> [ActivityEntry]

    static let live = ActivityService(load: { try await ActivityAPI.load(groupID: $0, before: $1) })
}

enum ActivityAPI {
    /// specs/activity-log.md, Client call.
    static let select = "id, action, expense_id, is_settlement, is_pending, is_recurring, description, amount::text, currency, old_amount::text, old_currency, old_description, changes, created_at, actor_id, payer_id, recipient_id, actor:profiles!group_activity_actor_id_fkey(full_name), payer:profiles!group_activity_payer_id_fkey(full_name), recipient:profiles!group_activity_recipient_id_fkey(full_name)"

    static func load(groupID: UUID, before: Int?) async throws -> [ActivityEntry] {
        var query = Backend.client.from("group_activity").select(select)
            .eq("group_id", value: groupID.uuidString.lowercased())
        if let before { query = query.lt("id", value: before) }
        return try await query.order("id", ascending: false).limit(ActivityLogic.pageSize).execute().value
    }
}
