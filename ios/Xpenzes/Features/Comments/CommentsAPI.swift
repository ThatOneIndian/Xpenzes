import Foundation
import Supabase

/// The calls the model makes; the default is the live PostgREST implementation (tests inject a fake).
struct CommentsService: Sendable {
    var load: @Sendable (_ expenseID: Int) async throws -> [ExpenseComment]
    var insert: @Sendable (_ expenseID: Int, _ body: String) async throws -> ExpenseComment
    var update: @Sendable (_ id: Int, _ body: String) async throws -> ExpenseComment
    var delete: @Sendable (_ id: Int) async throws -> Void

    static let live = CommentsService(
        load: { try await CommentsAPI.load(expenseID: $0) },
        insert: { try await CommentsAPI.insert(expenseID: $0, body: $1) },
        update: { try await CommentsAPI.update(id: $0, body: $1) },
        delete: { try await CommentsAPI.delete(id: $0) })
}

enum CommentsAPI {
    /// Same select for load, insert and update (specs/expense-comments.md, Client calls).
    static let select = "id, expense_id, author_id, body, created_at, edited_at, author:profiles!expense_comments_author_id_fkey(full_name, username)"

    static func load(expenseID: Int) async throws -> [ExpenseComment] {
        try await Backend.client.from("expense_comments").select(select)
            .eq("expense_id", value: expenseID)
            .order("created_at", ascending: true).order("id", ascending: true)
            .execute().value
    }

    /// The server fills author_id, group_id and created_at; never send them.
    static func insert(expenseID: Int, body: String) async throws -> ExpenseComment {
        struct New: Encodable { let expense_id: Int; let body: String }
        return try await Backend.client.from("expense_comments")
            .insert(New(expense_id: expenseID, body: body)).select(select).single().execute().value
    }

    static func update(id: Int, body: String) async throws -> ExpenseComment {
        try await Backend.client.from("expense_comments")
            .update(["body": body]).eq("id", value: id).select(select).single().execute().value
    }

    static func delete(id: Int) async throws {
        try await Backend.client.from("expense_comments").delete().eq("id", value: id).execute()
    }
}
