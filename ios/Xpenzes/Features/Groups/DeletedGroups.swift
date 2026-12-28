import Foundation
import Supabase

/// A group any of its members can still bring back (specs/deleted-groups.md).
struct DeletedGroup: Identifiable, Equatable, Sendable, Decodable {
    let id: UUID
    let name: String
    let deletedBy: String?
    let daysLeft: Int

    /// A row's identity, different from the group's rows in the lists above it (see `archivedRowID`).
    var rowID: String { "deleted-\(id.uuidString)" }

    private enum CodingKeys: String, CodingKey { case group_id, name, deleted_by_name, days_left }

    init(id: UUID, name: String, deletedBy: String?, daysLeft: Int) {
        (self.id, self.name, self.deletedBy, self.daysLeft) = (id, name, deletedBy, daysLeft)
    }

    init(from decoder: Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(UUID.self, forKey: .group_id)
        name = try row.decodeIfPresent(String.self, forKey: .name)?.nilIfBlank ?? String(localized: "Unnamed Group", bundle: .ui)
        // Someone who deleted their account since is not worth naming (rule 3).
        let deleter = try row.decodeIfPresent(String.self, forKey: .deleted_by_name)?.nilIfBlank
        deletedBy = deleter == "Deleted user" ? nil : deleter
        daysLeft = try row.decode(Int.self, forKey: .days_left)
    }
}

enum DeletedGroupsAPI {
    /// Latest first.
    static func list() async throws -> [DeletedGroup] {
        try await Backend.client.rpc("get_deleted_groups").execute().value
    }

    /// False when it is too late, or it isn't mine to restore.
    static func restore(groupID: UUID) async throws -> Bool {
        let result: String = try await Backend.client.rpc("restore_group", params: ["p_group_id": groupID]).execute().value
        return result == "restored"
    }
}
