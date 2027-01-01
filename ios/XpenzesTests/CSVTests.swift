import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/csv.json
@Suite("CSV fixture")
struct CSVFixtureTests {
    struct File: Decodable {
        struct Cell: Decodable { let input: String?; let expected: String }
        let csvCell: [Cell]
    }

    @Test func cells() throws {
        for c in try Fixtures.decode(File.self, from: "csv.json").csvCell {
            #expect(CSV.cell(c.input) == c.expected, "\(c.input ?? "nil")")
        }
    }

    @Test func rows() throws {
        // toCsv case: [["a", 1], ["b", null]] -> "a,1\r\nb,"
        #expect(CSV.make([["a", "1"], ["b", nil]]) == "a,1\r\nb,")
        #expect(CSV.cell("+5") == "+5")          // numbers keep their sign, like JS Number()
        #expect(CSV.cell("+cmd") == "'+cmd")
    }

    @Test func groupExport() {
        let alex = GroupMember(id: 1, userID: UUID(), fullName: "Alex Kim")
        let sam = GroupMember(id: 2, userID: UUID(), fullName: "Sam, Lee")
        let date = ISO8601DateFormatter().date(from: "2026-11-17T23:30:00Z")!
        let e = GroupExpense(id: 7, paidBy: alex.userID, description: "=SUM(A1)", amount: 1000, currency: .jpy, category: "food",
                             receiptPath: nil, createdAt: date, rateToUSD: Decimal(string: "0.0066"))
        let csv = GroupCSV.build(expenses: [e], members: [alex, sam],
                                 shares: [ExpenseShare(expenseID: 7, userID: sam.userID, amount: 500)])
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines[0] == "Date,Description,Category,Paid by,Amount,Currency,Rate to USD,Amount (USD),Status,Alex Kim owes,\"Sam, Lee owes\"")
        #expect(lines[1] == "2026-11-17,'=SUM(A1),Food & Drink,Alex Kim,1000,JPY,0.0066,6.60,,,500")
        // specs/multiple-payers.md rule 8; someone who left keeps their amount.
        var shared = e
        shared.payers = [ExpensePayer(userID: alex.userID, amount: 600), ExpensePayer(userID: UUID(), amount: 400)]
        #expect(GroupCSV.build(expenses: [shared], members: [alex, sam], shares: []).contains(",Alex Kim 600 + Former member 400,1000,JPY,"))
        #expect(GroupCSV.fileName(group: "Tokyo Trip!", date: date).hasPrefix("xpenzes-tokyo-trip--"))
        #expect(GroupCSV.fileName(group: "京都旅行 2026", date: date).hasPrefix("xpenzes-京都旅行-2026-"))
        // The phone's date, not UTC's: 23:30 UTC is the next morning in Tokyo.
        #expect(GroupCSV.fileName(group: "Trip", date: date, timeZone: TimeZone(identifier: "Asia/Tokyo")!) == "xpenzes-trip-2026-11-18.csv")
    }
}
