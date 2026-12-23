import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// specs/activity-log.md rules 4-6, paging, and the PostgREST shape.
@Suite("Activity log")
struct ActivityTests {
    let a = UUID(), b = UUID()
    let ana = ActivityEntry.Person(fullName: "Ana Lopez")
    let ben = ActivityEntry.Person(fullName: "Ben Ito")

    private func en() -> Bundle { Bundle.strings(for: .en) ?? .main }

    private func entry(_ action: String, desc: String? = "Dinner", amount: String = "60.00", currency: String = "USD",
                       settlement: Bool = false, pending: Bool = false, recurring: Bool = false,
                       old: String? = nil, oldCurrency: String? = nil, oldDesc: String? = nil, changes: [String] = [],
                       actorID: UUID?? = .none, actor: ActivityEntry.Person?? = .none) -> ActivityEntry {
        ActivityEntry(id: 1, action: action, expenseID: 7, isSettlement: settlement, isPending: pending, isRecurring: recurring,
                      description: desc, amount: amount, currency: currency, oldAmount: old, oldCurrency: oldCurrency,
                      oldDescription: oldDesc, changes: changes,
                      actorID: actorID ?? a, payerID: a, recipientID: settlement ? b : nil,
                      actor: actor ?? ana, payer: ana, recipient: settlement ? ben : nil)
    }

    private func sentence(_ e: ActivityEntry) -> String { ActivityLogic.sentence(e, bundle: en()) }

    // MARK: Sentences (rule 4)

    @Test func expenseSentences() {
        #expect(sentence(entry("added")) == "Ana added \"Dinner\" ($60.00)")
        #expect(sentence(entry("added", amount: "12000", currency: "JPY", pending: true))
                == "Ana added \"Dinner\" (pending, about ¥12000)")
        #expect(sentence(entry("added", amount: "30", recurring: true, actorID: .some(nil), actor: .some(nil)))
                == "Repeating expense \"Dinner\" was added ($30.00)")
        #expect(sentence(entry("edited", desc: "Team dinner")) == "Ana edited \"Team dinner\"")
        #expect(sentence(entry("deleted", amount: "80")) == "Ana deleted \"Dinner\" ($80.00)")
    }

    @Test func finalizedShowsTheQuoteOnlyWhenDifferent() {
        #expect(sentence(entry("finalized", desc: "Car rental", amount: "13201", currency: "JPY", old: "12000", oldCurrency: "JPY"))
                == "Ana finalized \"Car rental\" at ¥13201 (quoted ¥12000)")
        #expect(sentence(entry("finalized", desc: "Car rental", amount: "12000", currency: "JPY", old: "12000.0", oldCurrency: "JPY"))
                == "Ana finalized \"Car rental\" at ¥12000")
        #expect(sentence(entry("finalized", desc: "Car rental", amount: "12000", currency: "JPY", old: nil))
                == "Ana finalized \"Car rental\" at ¥12000")
    }

    @Test func settlementSentences() {
        #expect(sentence(entry("added", amount: "40", settlement: true)) == "Ana paid Ben $40.00")
        let byOther = entry("added", amount: "40", settlement: true, actorID: .some(b), actor: .some(ben))
        #expect(sentence(byOther) == "Ben recorded that Ana paid Ben $40.00")
        #expect(sentence(entry("edited", amount: "40", settlement: true, actorID: .some(b), actor: .some(ben)))
                == "Ben edited a payment: Ana paid Ben $40.00")
        #expect(sentence(entry("deleted", amount: "40", settlement: true)) == "Ana deleted a payment: Ana paid Ben $40.00")
    }

    @Test func names() {
        #expect(ActivityLogic.name(.init(fullName: "  Ana  Lopez "), id: a, bundle: en()) == "Ana")
        #expect(ActivityLogic.name(.init(fullName: "Deleted user"), id: a, bundle: en()) == "Deleted user")
        #expect(ActivityLogic.name(nil, id: a, bundle: en()) == "Deleted user")
        #expect(ActivityLogic.name(.init(fullName: "  "), id: a, bundle: en()) == "Unknown member")
        #expect(ActivityLogic.name(.init(fullName: nil), id: a, bundle: en()) == "Unknown member")
        #expect(ActivityLogic.name(nil, id: nil, bundle: en()) == "Someone")
    }

    @Test func unsupportedCurrencyShowsTheCode() {
        #expect(ActivityLogic.money("12.5", "CHF") == "12.5 CHF")
        #expect(ActivityLogic.money("12.5", "usd") == "$12.50")
        #expect(ActivityLogic.money(nil, "USD") == nil)
        #expect(sentence(entry("added", amount: "9", currency: "CHF")) == "Ana added \"Dinner\" (9 CHF)")
    }

    // MARK: Edit details (rule 5)

    @Test func editDetailsInOrder() {
        let e = entry("edited", desc: "Team dinner", amount: "80", old: "60", oldCurrency: "USD", oldDesc: "Dinner",
                      changes: ["receipt", "split", "description", "amount", "payer", "category", "note"])
        #expect(ActivityLogic.details(e, bundle: en()) == [
            "Amount: $60.00 → $80.00", "Renamed from \"Dinner\"", "Payer changed", "Split changed",
            "Category changed", "Receipt changed", "Note changed",
        ])
        #expect(ActivityLogic.details(entry("edited", amount: "10", currency: "EUR", old: "10", oldCurrency: "USD",
                                            changes: ["amount"]), bundle: en()) == ["Amount: $10.00 → €10.00"])
        #expect(ActivityLogic.details(entry("edited", changes: ["split"]), bundle: en()) == ["Split changed"])
        #expect(ActivityLogic.details(entry("added", changes: ["split"]), bundle: en()).isEmpty)
    }

    // MARK: Icons (rule 6)

    @Test func icons() {
        #expect(ActivityLogic.systemImage(entry("added")) == "plus.circle")
        #expect(ActivityLogic.systemImage(entry("edited")) == "pencil")
        #expect(ActivityLogic.systemImage(entry("deleted")) == "trash")
        #expect(ActivityLogic.systemImage(entry("finalized")) == "checkmark.seal")
        #expect(ActivityLogic.systemImage(entry("deleted", settlement: true)) == "banknote")
    }

    // MARK: Japanese

    @Test func rendersInJapanese() throws {
        let ja = try #require(Bundle.strings(for: .ja))
        #expect(ActivityLogic.sentence(entry("added"), bundle: ja) == "Anaさんが「Dinner」を追加しました（$60.00）")
        #expect(ActivityLogic.details(entry("edited", changes: ["split"]), bundle: ja) == ["割り勘を変更"])
    }

    // MARK: PostgREST shape

    @Test func decodesRows() throws {
        let json = """
        [{"id": 12, "action": "edited", "expense_id": 7, "is_settlement": false, "is_pending": false,
          "is_recurring": false, "description": "Team dinner", "amount": "80.00", "currency": "USD",
          "old_amount": "60", "old_currency": "USD", "old_description": "Dinner",
          "changes": ["amount", "description"], "created_at": "2026-12-15T10:00:00.123456+00:00",
          "actor_id": "\(a.uuidString.lowercased())", "payer_id": "\(a.uuidString.lowercased())", "recipient_id": null,
          "actor": {"full_name": "Ana Lopez"}, "payer": {"full_name": "Ana Lopez"}, "recipient": null},
         {"id": 3, "action": "added", "expense_id": null, "is_settlement": false, "is_pending": false,
          "is_recurring": true, "description": "Internet", "amount": "30", "currency": "USD",
          "old_amount": null, "old_currency": null, "old_description": null, "changes": [],
          "created_at": "2026-12-01T00:00:00+00:00", "actor_id": null, "payer_id": null, "recipient_id": null,
          "actor": null, "payer": null, "recipient": null}]
        """
        let rows = try PostgrestClient.Configuration.jsonDecoder.decode([ActivityEntry].self, from: Data(json.utf8))
        #expect(rows.count == 2)
        #expect(rows[0].changes == ["amount", "description"] && rows[0].actorID == a && rows[0].actor?.fullName == "Ana Lopez")
        #expect(ActivityLogic.details(rows[0], bundle: en()) == ["Amount: $60.00 → $80.00", "Renamed from \"Dinner\""])
        #expect(rows[1].actor == nil && rows[1].isRecurring && rows[1].expenseID == nil)
    }
}

/// Paging and error states of the sheet's model.
@Suite("Activity model")
@MainActor
struct ActivityModelTests {
    actor Calls {
        var befores: [Int?] = []
        var fail = false
        func record(_ before: Int?) throws { befores.append(before); if fail { throw URLError(.notConnectedToInternet) } }
        func setFail(_ value: Bool) { fail = value }
    }

    nonisolated static func rows(_ ids: ClosedRange<Int>) -> [ActivityEntry] {
        ids.reversed().map { ActivityEntry(id: $0, action: "added", description: "E\($0)", amount: "1", currency: "USD") }
    }

    @Test func pagesUntilAShortPage() async {
        let calls = Calls()
        let service = ActivityService(load: { _, before in
            try await calls.record(before)
            guard let before else { return Self.rows(31...80) }       // 50: full page
            return Self.rows(1...(before - 1)).filter { $0.id > 0 }    // 30: last page
        })
        let model = ActivityModel(groupID: UUID(), service: service)
        await model.load()
        #expect(model.phase == .loaded && model.entries.count == 50 && model.hasMore)
        await model.loadMore()
        #expect(model.entries.count == 80 && !model.hasMore)
        #expect(model.entries.map(\.id) == Array((1...80).reversed()))
        #expect(await calls.befores == [nil, 31])
    }

    @Test func failures() async {
        let calls = Calls()
        await calls.setFail(true)
        let model = ActivityModel(groupID: UUID(), service: ActivityService(load: { _, before in
            try await calls.record(before)
            return Self.rows(1...50)
        }))
        await model.load()
        #expect(model.phase == .failed)
        await calls.setFail(false)
        await model.load()
        #expect(model.phase == .loaded && model.hasMore)
        await calls.setFail(true)
        await model.loadMore()
        #expect(model.moreFailed && model.entries.count == 50)
        await model.load() // refresh failing keeps the list
        #expect(model.phase == .loaded && model.entries.count == 50)
    }

    @Test func emptyGroup() async {
        let model = ActivityModel(groupID: UUID(), service: ActivityService(load: { _, _ in [] }))
        await model.load()
        #expect(model.phase == .loaded && model.entries.isEmpty && !model.hasMore)
    }

    @Test func mergeSkipsDuplicates() {
        let merged = ActivityLogic.merge(Self.rows(5...6), Self.rows(4...5))
        #expect(merged.map(\.id) == [6, 5, 4])
    }
}
