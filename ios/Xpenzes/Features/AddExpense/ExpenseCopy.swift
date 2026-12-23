import Foundation

/// "Add again": who paid and how it's split in a copy of an expense, given the group's members now
/// (specs/duplicate-expense.md rules 3-4, shared/fixtures/duplicateExpense.json).
enum ExpenseCopy {
    struct Form: Equatable {
        let payer: String?
        /// In member order.
        let involved: [String]
        /// Minor units per involved member; nil means an equal split.
        let customUnits: [String: Int]?
    }

    /// Rule 3: several payers are kept only while all of them are still members.
    static func keepsPayers(_ payers: [String], members: [String]) -> Bool {
        payers.count > 1 && payers.allSatisfy(members.contains)
    }

    static func form(payer: String?, shares: [(id: String, units: Int)], members: [String], me: String?) -> Form {
        let copiedPayer = payer.flatMap { members.contains($0) ? $0 : nil } ?? me ?? members.first
        let owed = shares.filter { $0.units > 0 }
        let units = Dictionary(owed.map { ($0.id, $0.units) }, uniquingKeysWith: +)
        let involved = members.filter { units[$0] != nil }
        guard !involved.isEmpty else { return Form(payer: copiedPayer, involved: members, customUnits: nil) }
        // Judged on everyone's shares, people who left included: 50 / 25 / 25 stays custom without the 50.
        if ExpenseMath.looksEqual(owed.map(\.units)) { return Form(payer: copiedPayer, involved: involved, customUnits: nil) }
        return Form(payer: copiedPayer, involved: involved, customUnits: units.filter { members.contains($0.key) })
    }
}
