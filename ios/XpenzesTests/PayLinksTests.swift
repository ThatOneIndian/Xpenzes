import Foundation
import Testing
@testable import Xpenzes

/// In-memory stand-in for the backend: the model code under test is the real one.
actor FakePayService: PaymentMethodsService {
    var rows: [PaymentMethod]
    var failNext = false
    private(set) var calls: [String] = []
    var others: [UUID: [PaymentMethod]] = [:]
    var failOthers = false

    init(_ rows: [PaymentMethod] = []) { self.rows = rows }

    func setFail(_ v: Bool) { failNext = v }
    func setOthers(_ id: UUID, _ m: [PaymentMethod]) { others[id] = m }
    func setFailOthers(_ v: Bool) { failOthers = v }

    private func check() throws {
        if failNext { failNext = false; throw URLError(.notConnectedToInternet) }
    }
    func listOwn() async throws -> [PaymentMethod] { PaymentMethod.ordered(rows) }
    func methods(of target: UUID) async throws -> [PaymentMethod] {
        if failOthers { throw URLError(.notConnectedToInternet) }
        return PaymentMethod.ordered(others[target] ?? [])
    }
    func insert(kind: PayKind, handle: String, sortOrder: Int) async throws {
        try check(); calls.append("insert \(kind.rawValue) \(handle) \(sortOrder)")
        rows.append(.init(kind: kind, handle: handle, sortOrder: sortOrder))
    }
    func updateHandle(kind: PayKind, handle: String) async throws {
        try check(); calls.append("handle \(kind.rawValue) \(handle)")
        if let i = rows.firstIndex(where: { $0.kind == kind }) { rows[i].handle = handle }
    }
    func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {
        try check(); calls.append("order \(kind.rawValue) \(sortOrder)")
        if let i = rows.firstIndex(where: { $0.kind == kind }) { rows[i].sortOrder = sortOrder }
    }
    func delete(kind: PayKind) async throws {
        try check(); calls.append("delete \(kind.rawValue)")
        rows.removeAll { $0.kind == kind }
    }
}

private func three() -> [PaymentMethod] {
    [.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0), .init(kind: .cashapp, handle: "AliceCash", sortOrder: 1),
     .init(kind: .paypal, handle: "AlicePP", sortOrder: 2)]
}

@Suite("Pay methods screen model")
@MainActor
struct PayMethodsModelTests {
    @Test func addAppendsWithSortOrderEqualToCountAndHidesAddWhenFull() async {
        let service = FakePayService()
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(model.methods.isEmpty && model.canAdd && model.availableKinds == [.venmo, .cashapp, .paypal])
        #expect(await model.add(kind: .venmo, input: "@Alice-V1") == .saved)
        #expect(await model.add(kind: .cashapp, input: "$AliceCash") == .saved)
        #expect(model.availableKinds == [.paypal], "editor kind list excludes used kinds")
        #expect(await model.add(kind: .paypal, input: "AlicePP") == .saved)
        #expect(!model.canAdd)
        #expect(model.methods.map(\.kind) == [.venmo, .cashapp, .paypal])
        #expect(await service.calls == ["insert venmo Alice-V1 0", "insert cashapp AliceCash 1", "insert paypal AlicePP 2"])
    }

    @Test func invalidHandleSavesNothing() async {
        let service = FakePayService()
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(await model.add(kind: .venmo, input: "abcd") == .invalid(.too_short))
        #expect(await model.add(kind: .cashapp, input: "12345") == .invalid(.needs_letter))
        #expect(await model.add(kind: .paypal, input: "alice-pp") == .invalid(.invalid_characters))
        #expect(await model.add(kind: .venmo, input: "  ") == .invalid(.empty))
        #expect(await service.calls.isEmpty)
    }

    @Test func editUpdatesTheHandleOnly() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(await model.edit(kind: .cashapp, input: "$NewTag1") == .saved)
        #expect(model.methods.first { $0.kind == .cashapp }?.handle == "NewTag1")
        #expect(await service.calls == ["handle cashapp NewTag1"])
    }

    @Test func removeDeletesAndReloads() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        await model.remove(kind: .cashapp)
        #expect(model.methods.map(\.kind) == [.venmo, .paypal])
        #expect(model.canAdd)
    }

    @Test func moveSwapsAndWritesOnlyChangedRows() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        #expect(!model.canMove(.venmo, by: -1) && !model.canMove(.paypal, by: 1) && model.canMove(.paypal, by: -1))
        await model.move(.paypal, by: -1)
        #expect(model.methods.map(\.kind) == [.venmo, .paypal, .cashapp])
        #expect(await service.calls == ["order paypal 1", "order cashapp 2"], "venmo is unchanged so not written")
        #expect(await service.rows.sorted { $0.sortOrder < $1.sortOrder }.map(\.kind) == [.venmo, .paypal, .cashapp])
    }

    @Test func failedMoveRevertsAndShowsTheGenericError() async {
        let service = FakePayService(three())
        let model = PayMethodsModel(service: service)
        await model.load()
        await service.setFail(true)
        await model.move(.paypal, by: -1)
        #expect(model.methods.map(\.kind) == [.venmo, .cashapp, .paypal], "reverted")
        #expect(model.actionFailed)
        #expect(await service.rows.map(\.sortOrder).sorted() == [0, 1, 2])
    }

    @Test func failedSaveShowsTheGenericErrorAndReloads() async {
        let service = FakePayService([.init(kind: .venmo, handle: "Alice-V1", sortOrder: 0)])
        let model = PayMethodsModel(service: service)
        await model.load()
        await service.setFail(true)
        #expect(await model.add(kind: .paypal, input: "AlicePP") == .failed)
        #expect(model.actionFailed)
        #expect(model.methods.map(\.kind) == [.venmo])
    }

    @Test func firstLoadFailureIsAnErrorState() async {
        struct Broken: PaymentMethodsService {
            func listOwn() async throws -> [PaymentMethod] { throw URLError(.timedOut) }
            func methods(of target: UUID) async throws -> [PaymentMethod] { [] }
            func insert(kind: PayKind, handle: String, sortOrder: Int) async throws {}
            func updateHandle(kind: PayKind, handle: String) async throws {}
            func updateSortOrder(kind: PayKind, sortOrder: Int) async throws {}
            func delete(kind: PayKind) async throws {}
        }
        let model = PayMethodsModel(service: Broken())
        await model.load()
        #expect(model.phase == .failed)
    }
}

@Suite("Pay options (Settle Up and card)")
@MainActor
struct PayOptionsModelTests {
    @Test func settleAmountUsesTheFieldWhenValidElseTheFullDebt() {
        #expect(PayOptionsModel.settleAmount(fieldText: "12.5", debt: 30, currency: .usd) == Decimal(string: "12.5")!)
        #expect(PayOptionsModel.settleAmount(fieldText: "40", debt: 30, currency: .usd) == 30, "over the debt")
        #expect(PayOptionsModel.settleAmount(fieldText: "30.01", debt: 30, currency: .usd) == 30, "one-cent slack is not 'no larger than the debt'")
        #expect(PayOptionsModel.settleAmount(fieldText: "0", debt: 30, currency: .usd) == 30)
        #expect(PayOptionsModel.settleAmount(fieldText: "abc", debt: 30, currency: .usd) == 30)
        #expect(PayOptionsModel.settleAmount(fieldText: "", debt: 30, currency: .usd) == 30)
        #expect(PayOptionsModel.settleAmount(fieldText: "500", debt: 1200, currency: .jpy) == 500)
        #expect(PayOptionsModel.settleAmount(fieldText: "12.345", debt: 30, currency: .usd) == Decimal(string: "12.35")!)
    }

    @Test func amountFollowsIntoTheLink() {
        let typed = PayOptionsModel.settleAmount(fieldText: "12.5", debt: 30, currency: .usd)
        let venmo = PayLinks.buildPayLink(kind: .venmo, handle: "Alice-V1", amount: typed, currency: .usd, groupName: "Tokyo Trip", context: .settle)
        #expect(venmo.url == "https://venmo.com/Alice-V1?txn=pay&amount=12.50&note=Xpenzes%3A%20Tokyo%20Trip")
        let over = PayOptionsModel.settleAmount(fieldText: "40", debt: 30, currency: .usd)
        let paypal = PayLinks.buildPayLink(kind: .paypal, handle: "AlicePP", amount: over, currency: .usd, groupName: "Tokyo Trip", context: .settle)
        #expect(paypal.url == "https://paypal.me/AlicePP/30.00USD")
    }

    @Test func whyNotLinesUseTheAmountUsed() {
        #expect(PayLinks.amountNoteText(.usd_only, amount: 1200, currency: .jpy) == "Venmo only takes USD: enter ¥1200 yourself")
        #expect(PayLinks.amountNoteText(.not_supported, amount: 30, currency: .usd) == "Cash App can't take an amount from a link: enter $30.00 yourself")
    }

    @Test func sectionIsForTheDebtorOnly() {
        let a = UUID(), b = UUID()
        #expect(PayOptionsModel.showsSettleSection(debtorID: b, me: b))
        #expect(!PayOptionsModel.showsSettleSection(debtorID: b, me: a), "creditor or bystander")
        #expect(!PayOptionsModel.showsSettleSection(debtorID: b, me: nil))
    }

    @Test func loadsThroughTheServiceAndShowsEmptyAndError() async {
        let target = UUID()
        let service = FakePayService()
        await service.setOthers(target, three().reversed())
        let model = PayOptionsModel(service: service)
        #expect(model.phase == .loading)
        await model.load(target: target)
        #expect(model.phase == .loaded(three()))
        await model.load(target: UUID())
        #expect(model.phase == .loaded([]))
        await service.setFailOthers(true)
        await model.load(target: target)
        #expect(model.phase == .failed)
    }

    @Test func paidPromptAppearsAfterALinkIsOpened() {
        let model = PayOptionsModel(service: FakePayService())
        #expect(!model.linkOpened)
        model.didOpenLink()
        #expect(model.linkOpened)
    }

    @Test func cardButtonRules() {
        let me = UUID()
        func member(_ id: UUID, _ name: String) -> GroupMember { GroupMember(id: 1, userID: id, fullName: name) }
        #expect(!member(me, "Me Myself").hasPayCard(me: me))
        #expect(!member(UUID(), "Deleted user").hasPayCard(me: me))
        #expect(member(UUID(), "Alice Kim").hasPayCard(me: me))
    }
}

@Suite("Pay methods requests")
struct PaymentMethodsAPITests {
    private func keys<T: Encodable>(_ value: T) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
        return Set(object.keys)
    }

    @Test func insertSendsExactlyKindHandleAndSortOrder() throws {
        let payload = PaymentMethodsAPI.InsertPayload(kind: PayKind.venmo.rawValue, handle: "Alice-V1", sort_order: 2)
        #expect(try keys(payload) == ["kind", "handle", "sort_order"], "user_id must never be sent")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as! [String: Any]
        #expect(object["kind"] as? String == "venmo" && object["handle"] as? String == "Alice-V1" && object["sort_order"] as? Int == 2)
    }

    @Test func updatesAndRpcCarryOnlyTheirOwnKeys() throws {
        #expect(try keys(PaymentMethodsAPI.HandlePayload(handle: "x")) == ["handle"])
        #expect(try keys(PaymentMethodsAPI.OrderPayload(sort_order: 1)) == ["sort_order"])
        #expect(try keys(PaymentMethodsAPI.TargetParams(target: UUID())) == ["target"])
    }

    @Test func rowsDecodeFromTheRpcShapeInOrderAndUnknownKindsAreDropped() throws {
        let json = #"[{"kind":"paypal","handle":"AlicePP","sort_order":1},{"kind":"venmo","handle":"Alice-V1","sort_order":0},{"kind":"zelle","handle":"x","sort_order":0}]"#
        let rows = try JSONDecoder().decode([PaymentMethodsAPI.Row].self, from: Data(json.utf8))
        let methods = PaymentMethodsAPI.methods(from: rows)
        #expect(methods.map(\.kind) == [.venmo, .paypal])
        #expect(methods.map(\.handle) == ["Alice-V1", "AlicePP"])
    }

    @Test func orderTiesBreakByKind() {
        let m = PaymentMethod.ordered([.init(kind: .venmo, handle: "a", sortOrder: 0), .init(kind: .cashapp, handle: "b", sortOrder: 0)])
        #expect(m.map(\.kind) == [.cashapp, .venmo])
    }
}
