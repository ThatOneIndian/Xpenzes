import Foundation
import Supabase

/// Groups I hid from my own list (specs/archive-group.md).
enum GroupArchive {
    struct Sections: Equatable {
        /// The main list: pinned first, archived left out.
        let active: [GroupSummary]
        /// The "Archived" section, in list order (rules 6 and 7: pins are ignored).
        let archived: [GroupSummary]
    }

    static func sections(_ groups: [GroupSummary], pins: [UUID], archived: Set<UUID>) -> Sections {
        Sections(active: GroupPins.sorted(groups.filter { !archived.contains($0.id) }, pins: pins),
                 archived: groups.filter { archived.contains($0.id) })
    }
}

extension GroupSummary {
    /// A row's identity in the Archived section, different from its identity in the main list. Both
    /// lists share one LazyVStack, which otherwise reuses the old row (with its old pin button) when
    /// a group moves between them.
    var archivedRowID: String { "archived-\(id.uuidString)" }
}

enum GroupArchiveAPI {
    /// RLS returns only my rows.
    static func archivedIDs() async throws -> Set<UUID> {
        struct Row: Decodable { let group_id: UUID }
        let rows: [Row] = try await Backend.client.from("group_archives").select("group_id").execute().value
        return Set(rows.map(\.group_id))
    }

    /// Rule 9: already archived (on another device) counts as success.
    static func archive(groupID: UUID) async throws {
        struct NewRow: Encodable { let group_id: UUID }
        try await Backend.client.from("group_archives")
            .upsert(NewRow(group_id: groupID), onConflict: "group_id,user_id", returning: .minimal, ignoreDuplicates: true)
            .execute()
    }

    static func unarchive(groupID: UUID) async throws {
        try await Backend.client.from("group_archives").delete().eq("group_id", value: groupID).execute()
    }
}
