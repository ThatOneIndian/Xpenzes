import Foundation
import Supabase

/// One stored method (rules 1, 5). `handle` is the stored value: no sigil, typed case.
struct PaymentMethod: Equatable, Identifiable, Sendable {
    let kind: PayKind
    var handle: String
    var sortOrder: Int
    var id: String { kind.rawValue }
}

extension PaymentMethod {
    /// Rule 5: by `sort_order`, then `kind`.
    static func ordered(_ methods: [PaymentMethod]) -> [PaymentMethod] {
        methods.sorted { ($0.sortOrder, $0.kind.rawValue) < ($1.sortOrder, $1.kind.rawValue) }
    }
}

/// What the screens need from the backend; tests inject a fake.
protocol PaymentMethodsService: Sendable {
    /// My own rows (direct select, RLS), in order.
    func listOwn() async throws -> [PaymentMethod]
    /// Another person's methods (`get_payment_methods`).
    func methods(of target: UUID) async throws -> [PaymentMethod]
    func insert(kind: PayKind, handle: String, sortOrder: Int) async throws
    func updateHandle(kind: PayKind, handle: String) async throws
    func updateSortOrder(kind: PayKind, sortOrder: Int) async throws
    func delete(kind: PayKind) async throws
}

/// specs/pay-links.md rule 6: straight to `payment_methods` (own rows, RLS). `user_id` is never sent.
struct PaymentMethodsAPI: PaymentMethodsService {
    struct Row: Decodable, Equatable { let kind: String; let handle: String; let sort_order: Int }
    /// Exactly the three insertable columns.
    struct InsertPayload: Encodable, Equatable { let kind: String; let handle: String; let sort_order: Int }
    struct HandlePayload: Encodable, Equatable { let handle: String }
    struct OrderPayload: Encodable, Equatable { let sort_order: Int }
    struct TargetParams: Encodable, Equatable { let target: UUID }

    static func methods(from rows: [Row]) -> [PaymentMethod] {
        PaymentMethod.ordered(rows.compactMap { r in
            PayKind(rawValue: r.kind).map { PaymentMethod(kind: $0, handle: r.handle, sortOrder: r.sort_order) }
        })
    }

    func listOwn() async throws -> [PaymentMethod] {
        let rows: [Row] = try await Backend.client.from("payment_methods")
            .select("kind, handle, sort_order").order("sort_order").order("kind").execute().value
        return Self.methods(from: rows)
    }

    func methods(of target: UUID) async throws -> [PaymentMethod] {
        let rows: [Row] = try await Backend.client.rpc("get_payment_methods", params: TargetParams(target: target)).execute().value
        return Self.methods(from: rows)
    }

    func insert(kind: PayKind, handle: String, sortOrder: Int) async throws {
        try await Backend.client.from("payment_methods")
            .insert(InsertPayload(kind: kind.rawValue, handle: handle, sort_order: sortOrder)).execute()
    }

    func updateHandle(kind: PayKind, handle: String) async throws {
        try await Backend.client.from("payment_methods").update(HandlePayload(handle: handle))
            .eq("kind", value: kind.rawValue).execute()
    }

    func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {
        try await Backend.client.from("payment_methods").update(OrderPayload(sort_order: sortOrder))
            .eq("kind", value: kind.rawValue).execute()
    }

    func delete(kind: PayKind) async throws {
        try await Backend.client.from("payment_methods").delete().eq("kind", value: kind.rawValue).execute()
    }
}
