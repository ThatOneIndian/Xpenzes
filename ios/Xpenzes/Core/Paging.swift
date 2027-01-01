import Foundation

enum Paging {
    /// The server returns at most this many rows per request (Supabase's default).
    static let size = 1000

    /// Every row of a query: asks for the next page until one comes back short. `page` gets the first
    /// and last row number (inclusive) and must use an order with a unique last column, or rows can
    /// repeat or go missing.
    static func all<Row: Sendable>(size: Int = Paging.size, page: @Sendable (_ from: Int, _ to: Int) async throws -> [Row]) async throws -> [Row] {
        var rows: [Row] = []
        while true {
            let next = try await page(rows.count, rows.count + size - 1)
            rows += next
            if next.count < size { return rows }
        }
    }
}
