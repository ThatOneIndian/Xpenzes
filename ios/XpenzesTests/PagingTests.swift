import Foundation
import Testing
@testable import Xpenzes

@Suite("Paging")
struct PagingTests {
    @Test(arguments: [0, 9, 10, 25]) func everyRowOnceInOrder(count: Int) async throws {
        let server = Array(0..<count)
        let rows = try await Paging.all(size: 10) { from, to in server.filter { (from...to).contains($0) } }
        #expect(rows == server)
    }
}
