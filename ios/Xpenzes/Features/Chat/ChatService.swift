import Foundation
import Supabase

/// The calls the chat makes (specs/group-chat.md, Client calls). Tests inject a fake.
struct ChatService: Sendable {
    /// Newest first. `beforeID` nil = the newest page.
    var page: @Sendable (_ groupID: UUID, _ beforeID: Int?, _ limit: Int) async throws -> [ChatMessage]
    var send: @Sendable (_ groupID: UUID, _ body: String, _ mentions: [UUID]) async throws -> ChatMessage
    var edit: @Sendable (_ id: Int, _ body: String, _ mentions: [UUID]) async throws -> ChatMessage
    var delete: @Sendable (_ id: Int) async throws -> ChatMessage
    var unread: @Sendable () async throws -> [ChatUnreadRow]
    var markRead: @Sendable (_ groupID: UUID) async throws -> Void
    var setMuted: @Sendable (_ groupID: UUID, _ muted: Bool) async throws -> Bool
    var setOpen: @Sendable (_ groupID: UUID, _ open: Bool) async throws -> Void
    var profileName: @Sendable (_ userID: UUID) async throws -> String?

    static let live = ChatService(
        page: { try await ChatAPI.page(groupID: $0, beforeID: $1, limit: $2) },
        send: { try await ChatAPI.send(groupID: $0, body: $1, mentions: $2) },
        edit: { try await ChatAPI.edit(id: $0, body: $1, mentions: $2) },
        delete: { try await ChatAPI.delete(id: $0) },
        unread: { try await ChatAPI.unread() },
        markRead: { try await ChatAPI.markRead(groupID: $0) },
        setMuted: { try await ChatAPI.setMuted(groupID: $0, muted: $1) },
        setOpen: { try await ChatAPI.setOpen(groupID: $0, open: $1) },
        profileName: { try await ChatAPI.profileName(userID: $0) })
}

enum ChatAPI {
    static let select = "id, group_id, author_id, body, mentions, created_at, edited_at, deleted_at"

    static func page(groupID: UUID, beforeID: Int?, limit: Int) async throws -> [ChatMessage] {
        struct Params: Encodable, Sendable { let p_group_id: UUID; let p_before_id: Int?; let p_limit: Int }
        return try await Backend.client.rpc("get_group_messages",
            params: Params(p_group_id: groupID, p_before_id: beforeID, p_limit: limit)).execute().value
    }

    static func send(groupID: UUID, body: String, mentions: [UUID]) async throws -> ChatMessage {
        struct New: Encodable { let group_id: UUID; let body: String; let mentions: [UUID] }
        return try await Backend.client.from("group_messages")
            .insert(New(group_id: groupID, body: body, mentions: mentions)).select(select).single().execute().value
    }

    static func edit(id: Int, body: String, mentions: [UUID]) async throws -> ChatMessage {
        struct Change: Encodable { let body: String; let mentions: [UUID] }
        return try await Backend.client.from("group_messages")
            .update(Change(body: body, mentions: mentions)).eq("id", value: id).select(select).single().execute().value
    }

    static func delete(id: Int) async throws -> ChatMessage {
        try await Backend.client.rpc("delete_group_message", params: ["p_message_id": id]).single().execute().value
    }

    static func unread() async throws -> [ChatUnreadRow] {
        try await Backend.client.rpc("get_group_chat_unread").execute().value
    }

    static func markRead(groupID: UUID) async throws {
        try await Backend.client.rpc("mark_group_chat_read", params: ["p_group_id": groupID]).execute()
    }

    static func setMuted(groupID: UUID, muted: Bool) async throws -> Bool {
        struct Params: Encodable, Sendable { let p_group_id: UUID; let p_muted: Bool }
        return try await Backend.client.rpc("set_group_chat_muted",
            params: Params(p_group_id: groupID, p_muted: muted)).execute().value
    }

    static func setOpen(groupID: UUID, open: Bool) async throws {
        struct Params: Encodable, Sendable { let p_group_id: UUID; let p_open: Bool }
        try await Backend.client.rpc("set_group_chat_open", params: Params(p_group_id: groupID, p_open: open)).execute()
    }

    /// One-time lookup for a realtime row's author (realtime rows carry no name).
    static func profileName(userID: UUID) async throws -> String? {
        struct Row: Decodable { let full_name: String? }
        let rows: [Row] = try await Backend.client.from("profiles").select("full_name")
            .eq("id", value: userID).limit(1).execute().value
        return rows.first?.full_name
    }
}
