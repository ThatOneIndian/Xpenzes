import Foundation
import Observation
import Supabase

/// What a report is about; the raw value is the server's name for it (specs/chat-safety.md, Data).
enum ReportKind: String, CaseIterable, Sendable { case message, comment, expense, person }

enum ReportReason: String, CaseIterable, Identifiable, Sendable {
    case spam, harassment, hate, sexual, violence, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .spam: String(localized: "Spam or scam", bundle: .ui)
        case .harassment: String(localized: "Harassment or bullying", bundle: .ui)
        case .hate: String(localized: "Hate speech", bundle: .ui)
        case .sexual: String(localized: "Sexual content", bundle: .ui)
        case .violence: String(localized: "Violence or threats", bundle: .ui)
        case .other: String(localized: "Something else", bundle: .ui)
        }
    }
}

struct SafetyPerson: Equatable, Sendable {
    let id: UUID
    let name: String
}

struct ReportTarget: Equatable, Sendable {
    let kind: ReportKind
    /// The row's id as text: a number for messages, comments and expenses, a UUID for people.
    let id: String
    /// Who wrote it; nil when nobody can be named (a former member's expense).
    let person: SafetyPerson?

    static func message(_ id: Int, by person: SafetyPerson) -> ReportTarget { ReportTarget(kind: .message, id: "\(id)", person: person) }
    static func comment(_ id: Int, by person: SafetyPerson) -> ReportTarget { ReportTarget(kind: .comment, id: "\(id)", person: person) }
    static func expense(_ id: Int, by person: SafetyPerson?) -> ReportTarget { ReportTarget(kind: .expense, id: "\(id)", person: person) }
    static func person(_ person: SafetyPerson) -> ReportTarget {
        ReportTarget(kind: .person, id: person.id.uuidString.lowercased(), person: person)
    }
}

struct BlockedPerson: Identifiable, Equatable, Sendable, Decodable {
    let id: UUID
    let fullName: String?
    let username: String?

    enum CodingKeys: String, CodingKey { case id = "user_id", fullName = "full_name", username }

    var displayName: String { fullName?.nilIfBlank ?? String(localized: "Unknown", bundle: .ui) }
}

/// The server's own error codes (supabase/migrations/20261228130000_chat_safety.sql).
enum SafetyError: String, Sendable {
    case offensive = "OC422", noContact = "BL403", gone = "RP404", tooManyReports = "RP429"

    init?(_ error: Error) {
        guard let code = (error as? PostgrestError)?.code else { return nil }
        self.init(rawValue: code)
    }

    var message: String {
        switch self {
        case .offensive: String(localized: "This can't be posted because it may be offensive. Please change it.", bundle: .ui)
        case .noContact: String(localized: "You can't contact this person.", bundle: .ui)
        case .gone: String(localized: "This is no longer there.", bundle: .ui)
        case .tooManyReports: String(localized: "You've sent a lot of reports today. Try again tomorrow.", bundle: .ui)
        }
    }
}

/// The server calls. Tests inject a fake.
struct SafetyService: Sendable {
    var block: @Sendable (_ userID: UUID) async throws -> Void
    var unblock: @Sendable (_ userID: UUID) async throws -> Void
    var blocked: @Sendable () async throws -> [BlockedPerson]
    var report: @Sendable (_ target: ReportTarget, _ reason: ReportReason, _ details: String) async throws -> Void
    /// The newest version of the terms this account accepted; nil = none.
    var acceptedTerms: @Sendable (_ userID: UUID) async throws -> Int?
    var acceptTerms: @Sendable (_ version: Int) async throws -> Void

    static let live = SafetyService(
        block: { try await Backend.client.rpc("block_user", params: ["p_user": $0]).execute() },
        unblock: { try await Backend.client.rpc("unblock_user", params: ["p_user": $0]).execute() },
        blocked: { try await Backend.client.rpc("get_blocked_users").execute().value },
        report: { target, reason, details in
            try await Backend.client.rpc("report_content", params: [
                "p_kind": target.kind.rawValue, "p_target": target.id, "p_reason": reason.rawValue, "p_details": details,
            ]).execute()
        },
        acceptedTerms: { userID in
            struct Row: Decodable { let version: Int }
            let rows: [Row] = try await Backend.client.from("terms_acceptances").select("version")
                .eq("user_id", value: userID).execute().value
            return rows.map(\.version).max()
        },
        acceptTerms: { try await Backend.client.rpc("accept_terms", params: ["p_version": $0]).execute() })
}

/// The people I blocked. The server already leaves their messages and comments out of every answer;
/// this set only takes the ones that are on screen away at once (rule 2).
@Observable @MainActor
final class BlockStore {
    static let shared = BlockStore()

    private(set) var ids: Set<UUID> = []
    @ObservationIgnored private var userID: UUID?
    private let service: SafetyService

    init(service: SafetyService = .live) { self.service = service }

    /// The tabs opened for this account, or closed (nil).
    func start(userID: UUID?) async {
        self.userID = userID
        ids = []
        if userID != nil { _ = try? await list() }
    }

    func list() async throws -> [BlockedPerson] {
        let asked = userID
        let people = try await service.blocked()
        if userID == asked { ids = Set(people.map(\.id)) }
        return people
    }

    func block(_ id: UUID) async throws {
        try await service.block(id)
        ids.insert(id)
    }

    func unblock(_ id: UUID) async throws {
        try await service.unblock(id)
        ids.remove(id)
    }
}
