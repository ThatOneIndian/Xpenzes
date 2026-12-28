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
    // Photos (specs/chat-photos.md); fakes that don't send any keep these defaults.
    var uploadPhoto: @Sendable (_ path: String, _ jpeg: Data) async throws -> Void = { _, _ in }
    var sendPhoto: @Sendable (_ groupID: UUID, _ body: String, _ mentions: [UUID], _ photo: ChatPhotoRef) async throws -> ChatMessage
        = { _, _, _, _ in throw CancellationError() }
    var cleanUpPhotos: @Sendable () async -> Void = {}
    /// Rule 20: the group is one I could restore (specs/deleted-groups.md).
    var wasGroupDeleted: @Sendable (_ groupID: UUID) async throws -> Bool = { _ in false }
    /// The id of my `group_members` row (rule 20).
    var membershipID: @Sendable (_ groupID: UUID, _ userID: UUID) async throws -> Int? = { _, _ in nil }

    static let live = ChatService(
        page: { try await ChatAPI.page(groupID: $0, beforeID: $1, limit: $2) },
        send: { try await ChatAPI.send(groupID: $0, body: $1, mentions: $2) },
        edit: { try await ChatAPI.edit(id: $0, body: $1, mentions: $2) },
        delete: { try await ChatAPI.delete(id: $0) },
        unread: { try await ChatAPI.unread() },
        markRead: { try await ChatAPI.markRead(groupID: $0) },
        setMuted: { try await ChatAPI.setMuted(groupID: $0, muted: $1) },
        setOpen: { try await ChatAPI.setOpen(groupID: $0, open: $1) },
        profileName: { try await ChatAPI.profileName(userID: $0) },
        uploadPhoto: { try await ChatAPI.uploadPhoto(path: $0, jpeg: $1) },
        sendPhoto: { try await ChatAPI.sendPhoto(groupID: $0, body: $1, mentions: $2, photo: $3) },
        cleanUpPhotos: { await ChatAPI.cleanUpPhotos() },
        wasGroupDeleted: { id in try await DeletedGroupsAPI.list().contains { $0.id == id } },
        membershipID: { try await ChatAPI.membershipID(groupID: $0, userID: $1) })
}

enum ChatAPI {
    static let select = "id, group_id, author_id, body, mentions, created_at, edited_at, deleted_at, photo_path, photo_width, photo_height"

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

    static func uploadPhoto(path: String, jpeg: Data) async throws {
        try await Backend.client.storage.from(ChatPhoto.bucket)
            .upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg"))
    }

    static func downloadPhoto(path: String) async throws -> Data {
        try await Backend.client.storage.from(ChatPhoto.bucket).download(path: path)
    }

    static func sendPhoto(groupID: UUID, body: String, mentions: [UUID], photo: ChatPhotoRef) async throws -> ChatMessage {
        struct New: Encodable {
            let group_id: UUID, body: String, mentions: [UUID], photo_path: String, photo_width: Int, photo_height: Int
        }
        let row = New(group_id: groupID, body: body, mentions: mentions,
                      photo_path: photo.path, photo_width: photo.width, photo_height: photo.height)
        do {
            return try await Backend.client.from("group_messages").insert(row).select(select).single().execute().value
        } catch let error as PostgrestError where error.code == "23505" {
            // An earlier try did arrive (its answer got lost): that message is this one.
            return try await Backend.client.from("group_messages").select(select)
                .eq("photo_path", value: photo.path).single().execute().value
        }
    }

    static func membershipID(groupID: UUID, userID: UUID) async throws -> Int? {
        struct Row: Decodable { let id: Int }
        let rows: [Row] = try await Backend.client.from("group_members").select("id")
            .eq("group_id", value: groupID).eq("user_id", value: userID).execute().value
        return rows.first?.id
    }

    /// Rule 9: removes the files of messages I deleted, then their notes. Best effort;
    /// what fails is noted on the server and tried again the next time.
    static func cleanUpPhotos() async {
        struct Row: Decodable { let path: String }
        do {
            let rows: [Row] = try await Backend.client.from("chat_photo_deletions").select("path").limit(200).execute().value
            let paths = rows.map(\.path)
            guard !paths.isEmpty else { return }
            _ = try await Backend.client.storage.from(ChatPhoto.bucket).remove(paths: paths)
            try await Backend.client.from("chat_photo_deletions").delete().in("path", values: paths).execute()
        } catch {}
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
