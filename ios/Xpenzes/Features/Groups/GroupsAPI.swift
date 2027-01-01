import Foundation
import Supabase

/// Invite links (legacy utils/invite.ts, shared/fixtures/invite.json).
enum Invite {
    /// The link people share: https, so it works without the app (specs/invite-links.md).
    static func url(code: String) -> String { "\(AppConfig.inviteBaseURL)/join/\(code)" }

    /// The alphanumeric segment after `/join/` in any URL: the https link or the older
    /// `hoshizora-xpenzes://join/<code>`.
    static func code(from url: String?) -> String? {
        guard let url, let match = url.firstMatch(of: /\/join\/([A-Za-z0-9]+)/) else { return nil }
        return String(match.1)
    }
}

struct GroupSummary: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let name: String
    let isDirect: Bool
}

struct FriendProfile: Identifiable, Equatable, Hashable, Sendable, Decodable {
    let id: UUID
    let full_name: String?
    let username: String?

    var displayName: String { full_name?.nilIfBlank ?? username ?? String(localized: "Friend", bundle: .ui) }
    var firstName: String { displayName.split(separator: " ").first.map(String.init) ?? String(localized: "Friend", bundle: .ui) }
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Everything the Groups list loads, and what is saved for the next start (specs/saved-data.md).
struct GroupsData: Equatable, Codable, Sendable {
    var groups: [GroupSummary] = []
    var debts: [PairDebt] = []
    /// archive-group.md. nil: couldn't be read (rule 9).
    var archivedIDs: Set<UUID>?
    /// deleted-groups.md rule 8. nil: couldn't be read. Not saved: the days left would be old.
    var deleted: [DeletedGroup]?

    private enum CodingKeys: String, CodingKey { case groups, debts, archivedIDs }
}

enum GroupsAPI {
    static func load(userID: UUID) async throws -> GroupsData {
        try await Backend.requireSession()
        async let groups = myGroups(userID: userID)
        async let debts = BalancesAPI.pairDebts()
        // Best effort (archive-group.md rule 9, deleted-groups.md rule 8).
        async let archived = try? GroupArchiveAPI.archivedIDs()
        async let deleted = try? DeletedGroupsAPI.list()
        return GroupsData(groups: try await groups, debts: try await debts, archivedIDs: await archived, deleted: await deleted)
    }

    /// Accepted groups. Direct (1:1) groups are named "You & <friend's first name>".
    static func myGroups(userID: UUID) async throws -> [GroupSummary] {
        struct MemberRow: Decodable {
            struct Group: Decodable { let id: UUID; let name: String?; let is_direct: Bool }
            let group_id: UUID
            let groups: Group?
        }
        let rows: [MemberRow] = try await Backend.client.from("group_members")
            .select("group_id, groups(id, name, is_direct)")
            .eq("user_id", value: userID).eq("status", value: "accepted")
            .execute().value

        let directIDs = rows.filter { $0.groups?.is_direct == true }.map(\.group_id)
        var directNames: [UUID: String] = [:]
        if !directIDs.isEmpty {
            struct OtherRow: Decodable {
                struct Profile: Decodable { let full_name: String? }
                let group_id: UUID
                let profiles: Profile?
            }
            let others: [OtherRow] = try await Backend.client.from("group_members")
                .select("group_id, profiles(full_name)")
                .in("group_id", values: directIDs).neq("user_id", value: userID)
                .execute().value
            for other in others {
                let first = MemberName.first(other.profiles?.full_name) ?? String(localized: "Friend", bundle: .ui)
                directNames[other.group_id] = String(localized: "You & \(first)", bundle: .ui)
            }
        }

        return rows.map { row in
            let isDirect = row.groups?.is_direct ?? false
            let name = isDirect ? (directNames[row.group_id] ?? String(localized: "Direct", bundle: .ui)) : (row.groups?.name?.nilIfBlank ?? String(localized: "Unnamed Group", bundle: .ui))
            return GroupSummary(id: row.group_id, name: name, isDirect: isDirect)
        }
    }

    /// Accepted friends' profiles.
    static func friends(userID: UUID) async throws -> [FriendProfile] {
        struct Link: Decodable { let friend_id: UUID }
        let links: [Link] = try await Backend.client.from("friends")
            .select("friend_id").eq("user_id", value: userID).eq("status", value: "accepted")
            .execute().value
        guard !links.isEmpty else { return [] }
        let profiles: [FriendProfile] = try await Backend.client.from("profiles")
            .select("id, full_name, username").in("id", values: links.map(\.friend_id))
            .execute().value
        return profiles.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// Rule 3: the group, then me as accepted and each chosen friend as pending.
    static func createGroup(name: String, description: String?, defaultCurrency: Currency, creator: UUID,
                            inviting friendIDs: [UUID]) async throws -> UUID {
        struct NewGroup: Encodable { let name: String; let description: String?; let created_by: UUID; let default_currency: String }
        struct Created: Decodable { let id: UUID }
        let group: Created = try await Backend.client.from("groups")
            .insert(NewGroup(name: name, description: description, created_by: creator, default_currency: defaultCurrency.code))
            .select("id").single()
            .execute().value

        struct Member: Encodable { let group_id: UUID; let user_id: UUID; let status: String }
        let members = [Member(group_id: group.id, user_id: creator, status: "accepted")]
            + friendIDs.map { Member(group_id: group.id, user_id: $0, status: "pending") }
        do {
            try await Backend.client.from("group_members").insert(members).execute()
        } catch {
            // Don't leave a group nobody is in behind.
            try? await GroupDetailAPI.deleteGroup(id: group.id)
            throw error
        }
        return group.id
    }

    /// Rule 4. Errors carry the server's text ("This invite link is invalid or has been reset").
    static func join(code: String) async throws -> UUID {
        try await Backend.client.rpc("join_group_by_invite", params: ["p_code": code]).execute().value
    }
}

/// Pinned groups live on the device, per user (rule 2; legacy key `@pinned_groups_<userId>`).
struct GroupPins {
    let userID: UUID
    var defaults: UserDefaults = .standard

    private var key: String { "@pinned_groups_\(userID.uuidString.lowercased())" }

    var ids: [UUID] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }

    /// Newly pinned groups go first.
    func toggle(_ id: UUID) {
        var current = ids
        if let index = current.firstIndex(of: id) { current.remove(at: index) } else { current.insert(id, at: 0) }
        defaults.set(current.map { $0.uuidString.lowercased() }, forKey: key)
    }

    /// Pinned first, otherwise keeping the list order (a stable sort, like legacy).
    static func sorted(_ groups: [GroupSummary], pins: [UUID]) -> [GroupSummary] {
        groups.filter { pins.contains($0.id) } + groups.filter { !pins.contains($0.id) }
    }
}
